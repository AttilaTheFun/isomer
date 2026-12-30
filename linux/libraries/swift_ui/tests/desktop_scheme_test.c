// The desktop's light or dark setting (desktop_scheme.c), asked of a settings
// portal of the test's own on a session bus of its own. Each case is a process
// of its own, since the setting is asked for once.

#include "linux/libraries/swift_ui/desktop_scheme.h"

#include <gio/gio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(condition)                                                    \
  do {                                                                      \
    if (!(condition)) g_error("%s:%d: %s", __FILE__, __LINE__, #condition); \
  } while (0)

static const char *const portalXML =
    "<node><interface name='org.freedesktop.portal.Settings'>"
    "<method name='Read'><arg type='s' direction='in'/><arg type='s' direction='in'/>"
    "<arg type='v' direction='out'/></method>"
    "<signal name='SettingChanged'><arg type='s'/><arg type='s'/><arg type='v'/></signal>"
    "</interface></node>";

// The portal: a thread with its own connection, answering `portalValue` after
// `portalDelay`.
static GDBusConnection *portalBus;
static guint portalValue;
static gulong portalDelay;
static GMutex lock;
static GCond isUp;

static void called(GDBusConnection *bus, const char *sender, const char *path, const char *interface,
                   const char *method, GVariant *parameters, GDBusMethodInvocation *invocation, gpointer data) {
  const char *group, *key;
  g_variant_get(parameters, "(&s&s)", &group, &key);
  CHECK(!strcmp(group, "org.freedesktop.appearance") && !strcmp(key, "color-scheme"));
  g_usleep(portalDelay);
  // The portal's `Read` has a variant in its variant.
  GVariant *value = g_variant_new_variant(g_variant_new_uint32(portalValue));
  g_dbus_method_invocation_return_value(invocation, g_variant_new("(v)", value));
}

static gpointer portal(gpointer data) {
  GMainContext *context = g_main_context_new();
  g_main_context_push_thread_default(context);
  GDBusConnection *bus = g_dbus_connection_new_for_address_sync(
      g_getenv("DBUS_SESSION_BUS_ADDRESS"),
      G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION, NULL, NULL, NULL);
  CHECK(bus);
  static const GDBusInterfaceVTable table = {called};
  GDBusNodeInfo *node = g_dbus_node_info_new_for_xml(portalXML, NULL);
  CHECK(g_dbus_connection_register_object(bus, "/org/freedesktop/portal/desktop", node->interfaces[0], &table, NULL,
                                          NULL, NULL));
  GVariant *owned = g_dbus_connection_call_sync(
      bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName",
      g_variant_new("(su)", "org.freedesktop.portal.Desktop", 0), NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL, NULL);
  CHECK(owned);
  g_mutex_lock(&lock);
  portalBus = bus;
  g_cond_signal(&isUp);
  g_mutex_unlock(&lock);
  for (;;) g_main_context_iteration(context, TRUE);
}

static void startPortal(guint value, gulong delay) {
  portalValue = value;
  portalDelay = delay;
  g_thread_new("portal", portal, NULL);
  g_mutex_lock(&lock);
  while (!portalBus) g_cond_wait(&isUp, &lock);
  g_mutex_unlock(&lock);
}

static void say(const char *group, const char *key, GVariant *value) {
  CHECK(g_dbus_connection_emit_signal(portalBus, NULL, "/org/freedesktop/portal/desktop",
                                      "org.freedesktop.portal.Settings", "SettingChanged",
                                      g_variant_new("(ssv)", group, key, value), NULL));
}

static void sayScheme(guint value) {
  say("org.freedesktop.appearance", "color-scheme", g_variant_new_uint32(value));
}

// As the app's loop does: asks until the answer is `dark`, for five seconds.
static int becomes(int dark) {
  for (int i = 0; i < 500; i++) {
    if (iso_desktop_dark() == dark) return 1;
    g_usleep(10000);
  }
  return 0;
}

static int stays(int dark) {
  for (int i = 0; i < 20; i++) {
    if (iso_desktop_dark() != dark) return 0;
    g_usleep(10000);
  }
  return 1;
}

// The first answer, and how many milliseconds it took.
static double firstAnswer(int *dark) {
  gint64 start = g_get_monotonic_time();
  *dark = iso_desktop_dark();
  return (g_get_monotonic_time() - start) / 1000.0;
}

static void followsTheDesktop(void) {
  startPortal(1, 0);
  // Dark from the first answer, so that no light frame is drawn; unless a
  // busy machine took longer than the app waits.
  int dark;
  CHECK(firstAnswer(&dark) >= 200 || dark);
  CHECK(becomes(1));
  sayScheme(2);
  CHECK(becomes(0));
  sayScheme(1);
  CHECK(becomes(1));
  // Other settings, and one of another group with the same name.
  say("org.freedesktop.appearance", "contrast", g_variant_new_uint32(0));
  say("org.example.other", "color-scheme", g_variant_new_uint32(2));
  say("org.freedesktop.appearance", "color-scheme", g_variant_new_string("light"));
  CHECK(stays(1));
  // No preference is light.
  sayScheme(0);
  CHECK(becomes(0));
}

static void noPreferenceIsLight(void) {
  startPortal(0, 0);
  CHECK(stays(0));
  sayScheme(1);
  CHECK(becomes(1));
}

static void slowPortal(void) {
  startPortal(1, 1000000);
  // The window doesn't wait for it, and turns dark when it answers.
  int dark;
  CHECK(firstAnswer(&dark) < 1000 && !dark);
  CHECK(becomes(1));
}

static void noPortal(void) {
  CHECK(stays(0));
  // One that comes later is heard.
  startPortal(1, 0);
  sayScheme(1);
  CHECK(becomes(1));
}

static void noBus(void) {
  g_unsetenv("DBUS_SESSION_BUS_ADDRESS");
  g_setenv("XDG_RUNTIME_DIR", "/nonexistent", TRUE);
  CHECK(stays(0));
  // Nor was one started.
  CHECK(!g_getenv("DBUS_SESSION_BUS_ADDRESS"));
}

static void busEnds(void) {
  startPortal(1, 0);
  CHECK(becomes(1));
  CHECK(g_dbus_connection_close_sync(portalBus, NULL, NULL));
  // The app goes on as it was.
  CHECK(stays(1));
}

static void forcedDark(void) {
  startPortal(2, 0);
  g_setenv("ISO_DARK", "1", TRUE);
  CHECK(stays(1));
  sayScheme(2);
  CHECK(stays(1));
}

static void forcedLight(void) {
  startPortal(1, 0);
  g_setenv("ISO_DARK", "0", TRUE);
  CHECK(stays(0));
  sayScheme(1);
  CHECK(stays(0));
}

static const struct {
  const char *name;
  void (*run)(void);
} cases[] = {
    {"follows the desktop", followsTheDesktop},
    {"no preference is light", noPreferenceIsLight},
    {"a slow portal", slowPortal},
    {"no portal", noPortal},
    {"no bus", noBus},
    {"the portal goes", busEnds},
    {"ISO_DARK=1", forcedDark},
    {"ISO_DARK=0", forcedLight},
};

int main(int argc, char **argv) {
  if (argc > 1) {
    cases[atoi(argv[1])].run();
    return 0;
  }
  g_unsetenv("ISO_DARK");
  int failures = 0;
  for (guint i = 0; i < G_N_ELEMENTS(cases); i++) {
    GTestDBus *bus = g_test_dbus_new(G_TEST_DBUS_NONE);
    g_test_dbus_up(bus);
    char number[8];
    g_snprintf(number, sizeof number, "%u", i);
    char *arguments[] = {argv[0], number, NULL};
    int status = -1;
    GError *error = NULL;
    int passed = g_spawn_sync(NULL, arguments, NULL, G_SPAWN_CHILD_INHERITS_STDIN, NULL, NULL, NULL, NULL, &status,
                              &error) &&
                 g_spawn_check_wait_status(status, &error);
    g_print("%s: %s\n", cases[i].name, passed ? "passed" : error->message);
    failures += !passed;
    g_test_dbus_down(bus);
    g_object_unref(bus);
  }
  return failures != 0;
}
