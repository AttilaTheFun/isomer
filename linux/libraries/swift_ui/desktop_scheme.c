// The desktop's light or dark setting, and its motion. See desktop_scheme.h.

#include "desktop_scheme.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "late_library.h"

// What is used of GIO, GObject and GLib, as their headers have it.
typedef void GVariant;
typedef void GMainContext;
typedef void GSource;
typedef void GDBusConnection;
typedef void GAsyncResult;
typedef void (*Answered)(void *source, GAsyncResult *result, void *data);
typedef void (*Changed)(GDBusConnection *bus, const char *sender, const char *path, const char *interface,
                        const char *signal, GVariant *parameters, void *data);
enum { G_BUS_TYPE_SESSION = 2 };

// A GVariantType is its text ("v", "u", "(ssv)").
#define GIO(F)                                                                                        \
  F(GVariant *, g_variant_ref, GVariant *)                                                            \
  F(void, g_variant_unref, GVariant *)                                                                \
  F(int, g_variant_is_of_type, GVariant *, const char *)                                              \
  F(GVariant *, g_variant_get_variant, GVariant *)                                                    \
  F(unsigned, g_variant_get_uint32, GVariant *)                                                       \
  F(void, g_variant_get, GVariant *, const char *, ...)                                               \
  F(GVariant *, g_variant_new, const char *, ...)                                                     \
  F(void, g_bus_get, int, void *, Answered, void *)                                                   \
  F(GDBusConnection *, g_bus_get_finish, GAsyncResult *, void *)                                      \
  F(void, g_dbus_connection_set_exit_on_close, GDBusConnection *, int)                                \
  F(unsigned, g_dbus_connection_signal_subscribe, GDBusConnection *, const char *, const char *,      \
    const char *, const char *, const char *, int, Changed, void *, void (*)(void *))                 \
  F(void, g_dbus_connection_call, GDBusConnection *, const char *, const char *, const char *,        \
    const char *, GVariant *, const char *, int, int, void *, Answered, void *)                       \
  F(GVariant *, g_dbus_connection_call_finish, GDBusConnection *, GAsyncResult *, void *)             \
  F(GMainContext *, g_main_context_new, void)                                                         \
  F(void, g_main_context_push_thread_default, GMainContext *)                                         \
  F(void, g_main_context_pop_thread_default, GMainContext *)                                          \
  F(int, g_main_context_iteration, GMainContext *, int)                                               \
  F(GSource *, g_timeout_source_new, unsigned)                                                        \
  F(void, g_source_set_callback, GSource *, int (*)(void *), void *, void (*)(void *))                \
  F(unsigned, g_source_attach, GSource *, GMainContext *)                                             \
  F(void, g_source_destroy, GSource *)                                                                \
  F(void, g_source_unref, GSource *)                                                                  \
  F(void, g_object_unref, void *)                                                                     \
  F(void *, g_settings_schema_source_get_default, void)                                               \
  F(void *, g_settings_schema_source_lookup, void *, const char *, int)                               \
  F(int, g_settings_schema_has_key, void *, const char *)                                             \
  F(void, g_settings_schema_unref, void *)                                                            \
  F(void *, g_settings_new_full, void *, void *, const char *)                                        \
  F(int, g_settings_get_boolean, void *, const char *)
GIO(LATE_FUNCTION)
LATE_LIBRARY(gio, "libgio-2.0.so.0", GIO)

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
  while (g_variant_is_of_type(inner, "v")) {
    GVariant *next = g_variant_get_variant(inner);
    g_variant_unref(inner);
    inner = next;
  }
  if (g_variant_is_of_type(inner, "u")) dark = g_variant_get_uint32(inner) == 1;
  g_variant_unref(inner);
}

static void changed(GDBusConnection *bus, const char *sender, const char *path, const char *interface,
                    const char *signal, GVariant *parameters, void *data) {
  if (!g_variant_is_of_type(parameters, "(ssv)")) return;
  const char *key;
  GVariant *value;
  g_variant_get(parameters, "(&s&sv)", NULL, &key, &value);
  if (strcmp(key, COLOR_SCHEME) == 0) take(value);
  g_variant_unref(value);
}

static void answered(void *bus, GAsyncResult *result, void *data) {
  GVariant *reply = g_dbus_connection_call_finish(bus, result, NULL);
  if (reply) {
    GVariant *value;
    g_variant_get(reply, "(v)", &value);
    take(value);
    g_variant_unref(value);
    g_variant_unref(reply);
  }
  waiting = 0;
}

static void connected(void *source, GAsyncResult *result, void *data) {
  // Kept for good: the signals come over it.
  GDBusConnection *bus = g_bus_get_finish(result, NULL);
  if (!bus) {
    waiting = 0;
    return;
  }
  // By default GIO ends the process with the session bus.
  g_dbus_connection_set_exit_on_close(bus, 0);
  // The signal first, so that no change falls between the two.
  g_dbus_connection_signal_subscribe(bus, PORTAL, PORTAL_SETTINGS, "SettingChanged", PORTAL_PATH, APPEARANCE,
                                     0, changed, NULL, NULL);
  g_dbus_connection_call(bus, PORTAL, PORTAL_PATH, PORTAL_SETTINGS, "Read",
                         g_variant_new("(ss)", APPEARANCE, COLOR_SCHEME), "(v)",
                         0, -1, NULL, answered, NULL);
}

// Only a session bus that is there: GIO would start one of its own.
static int hasSessionBus(void) {
  if (getenv("DBUS_SESSION_BUS_ADDRESS")) return 1;
  const char *directory = getenv("XDG_RUNTIME_DIR");
  char path[4096];
  return directory && snprintf(path, sizeof path, "%s/bus", directory) < (int)sizeof path && access(path, F_OK) == 0;
}

static int gaveUp(void *data) {
  waiting = 0;
  return 0;  // once
}

static void ask(void) {
  waiting = 1;
  g_bus_get(G_BUS_TYPE_SESSION, NULL, connected, NULL);
  GSource *limit = g_timeout_source_new(FIRST_ANSWER_MS);
  g_source_set_callback(limit, gaveUp, NULL, NULL);
  g_source_attach(limit, context);
  while (waiting) g_main_context_iteration(context, 1);
  g_source_destroy(limit);
  g_source_unref(limit);
}

int iso_desktop_dark(void) {
  static int asked, forced = -1;
  if (!asked) {
    asked = 1;
    const char *setting = getenv("ISO_DARK");
    if (setting) forced = strcmp(setting, "0") != 0;
    else if (hasSessionBus() && gio()) context = g_main_context_new();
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
    while (g_main_context_iteration(context, 0)) {}
    g_main_context_pop_thread_default(context);
  }
  return dark;
}

int iso_desktop_reduce_motion(void) {
  if (!gio()) return 0;
  // Looked up first: g_settings_new ends the process over a missing schema.
  void *source = g_settings_schema_source_get_default();
  void *schema = source ? g_settings_schema_source_lookup(source, "org.gnome.desktop.interface", 1) : NULL;
  if (!schema) return 0;
  int off = 0;
  if (g_settings_schema_has_key(schema, "enable-animations")) {
    void *settings = g_settings_new_full(schema, NULL, NULL);
    off = !g_settings_get_boolean(settings, "enable-animations");
    g_object_unref(settings);
  }
  g_settings_schema_unref(schema);
  return off;
}
