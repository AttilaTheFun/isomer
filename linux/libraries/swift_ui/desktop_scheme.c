// The desktop's light or dark setting. See desktop_scheme.h.

#include "desktop_scheme.h"

#include <gio/gio.h>
#include <string.h>

#define PORTAL "org.freedesktop.portal.Desktop"
#define PORTAL_PATH "/org/freedesktop/portal/desktop"
#define PORTAL_SETTINGS "org.freedesktop.portal.Settings"
#define APPEARANCE "org.freedesktop.appearance"
#define COLOR_SCHEME "color-scheme"
#define FIRST_ANSWER_MS 200

// The answers come in here and nowhere else: GTK's main loop (an embedded
// browser's) runs the default context, and only while there is a browser.
static GMainContext *context;
static int dark;
static int waiting;  // for the first answer

// The portal's value: 0 no preference, 1 dark, 2 light. `Read` wraps it in a
// second variant.
static void take(GVariant *value) {
  GVariant *inner = g_variant_ref(value);
  while (g_variant_is_of_type(inner, G_VARIANT_TYPE_VARIANT)) {
    GVariant *next = g_variant_get_variant(inner);
    g_variant_unref(inner);
    inner = next;
  }
  if (g_variant_is_of_type(inner, G_VARIANT_TYPE_UINT32)) dark = g_variant_get_uint32(inner) == 1;
  g_variant_unref(inner);
}

static void changed(GDBusConnection *bus, const char *sender, const char *path, const char *interface,
                    const char *signal, GVariant *parameters, gpointer data) {
  if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(ssv)"))) return;
  const char *key;
  GVariant *value;
  g_variant_get(parameters, "(&s&sv)", NULL, &key, &value);
  if (strcmp(key, COLOR_SCHEME) == 0) take(value);
  g_variant_unref(value);
}

static void answered(GObject *bus, GAsyncResult *result, gpointer data) {
  GVariant *reply = g_dbus_connection_call_finish(G_DBUS_CONNECTION(bus), result, NULL);
  if (reply) {
    GVariant *value;
    g_variant_get(reply, "(v)", &value);
    take(value);
    g_variant_unref(value);
    g_variant_unref(reply);
  }
  waiting = 0;
}

static void connected(GObject *source, GAsyncResult *result, gpointer data) {
  // Kept for good: the signals come over it.
  GDBusConnection *bus = g_bus_get_finish(result, NULL);
  if (!bus) {
    waiting = 0;
    return;
  }
  // By default GIO ends the process with the session bus.
  g_dbus_connection_set_exit_on_close(bus, FALSE);
  // The signal first, so that no change falls between the two.
  g_dbus_connection_signal_subscribe(bus, PORTAL, PORTAL_SETTINGS, "SettingChanged", PORTAL_PATH, APPEARANCE,
                                     G_DBUS_SIGNAL_FLAGS_NONE, changed, NULL, NULL);
  g_dbus_connection_call(bus, PORTAL, PORTAL_PATH, PORTAL_SETTINGS, "Read",
                         g_variant_new("(ss)", APPEARANCE, COLOR_SCHEME), G_VARIANT_TYPE("(v)"),
                         G_DBUS_CALL_FLAGS_NONE, -1, NULL, answered, NULL);
}

// Only a session bus that is there: GIO would start one of its own.
static int hasSessionBus(void) {
  if (g_getenv("DBUS_SESSION_BUS_ADDRESS")) return 1;
  const char *directory = g_getenv("XDG_RUNTIME_DIR");
  if (!directory) return 0;
  char *path = g_build_filename(directory, "bus", NULL);
  int found = g_file_test(path, G_FILE_TEST_EXISTS);
  g_free(path);
  return found;
}

static gboolean gaveUp(gpointer data) {
  waiting = 0;
  return G_SOURCE_REMOVE;
}

static void ask(void) {
  waiting = 1;
  g_bus_get(G_BUS_TYPE_SESSION, NULL, connected, NULL);
  GSource *limit = g_timeout_source_new(FIRST_ANSWER_MS);
  g_source_set_callback(limit, gaveUp, NULL, NULL);
  g_source_attach(limit, context);
  while (waiting) g_main_context_iteration(context, TRUE);
  g_source_destroy(limit);
  g_source_unref(limit);
}

int iso_desktop_dark(void) {
  static int asked, forced = -1;
  if (!asked) {
    asked = 1;
    const char *setting = g_getenv("ISO_DARK");
    if (setting) forced = strcmp(setting, "0") != 0;
    else if (hasSessionBus()) context = g_main_context_new();
    if (context) {
      g_main_context_push_thread_default(context);
      ask();
      g_main_context_pop_thread_default(context);
    }
  }
  if (forced >= 0) return forced;
  if (context) {
    // What a callback asks for in turn answers in this context too.
    g_main_context_push_thread_default(context);
    while (g_main_context_iteration(context, FALSE)) {}
    g_main_context_pop_thread_default(context);
  }
  return dark;
}
