// Embedded WebView for the Linux host (WebKitGTK in an X11 child window).
// See webview_linux.h for the model and caveats.

#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "late_library.h"
#include "webview_linux.h"

// What is used of WebKitGTK, GTK 3, GDK and Xlib, as their headers have it.
typedef void GtkWidget;
typedef void WebKitWebView;
typedef unsigned long Window;
typedef void Display;
enum { GTK_WINDOW_POPUP = 1 };

#define WEBKIT(F)                                                         \
  F(int, gtk_init_check, int *, char ***)                                 \
  F(int, gtk_events_pending, void)                                        \
  F(int, gtk_main_iteration_do, int)                                      \
  F(GtkWidget *, gtk_window_new, int)                                     \
  F(void, gtk_window_set_resizable, GtkWidget *, int)                     \
  F(void, gtk_window_resize, GtkWidget *, int, int)                       \
  F(void, gtk_container_add, GtkWidget *, GtkWidget *)                    \
  F(void, gtk_widget_realize, GtkWidget *)                                \
  F(void *, gtk_widget_get_window, GtkWidget *)                           \
  F(void, gtk_widget_show_all, GtkWidget *)                               \
  F(void, gtk_widget_show, GtkWidget *)                                   \
  F(void, gtk_widget_hide, GtkWidget *)                                   \
  F(void, gtk_widget_destroy, GtkWidget *)                                \
  F(void *, gdk_display_get_default, void)                                \
  F(size_t, gdk_x11_display_get_type, void)                               \
  F(int, g_type_check_instance_is_a, void *, size_t)                      \
  F(Display *, gdk_x11_display_get_xdisplay, void *)                      \
  F(Window, gdk_x11_window_get_xid, void *)                               \
  F(WebKitWebView *, webkit_web_view_new, void)                           \
  F(void, webkit_web_view_load_uri, WebKitWebView *, const char *)        \
  F(int, XReparentWindow, Display *, Window, Window, int, int)            \
  F(int, XMapWindow, Display *, Window)                                   \
  F(int, XUnmapWindow, Display *, Window)                                 \
  F(int, XMoveResizeWindow, Display *, Window, int, int, unsigned, unsigned) \
  F(int, XFlush, Display *)
WEBKIT(LATE_FUNCTION)
LATE_LIBRARY(webKit, "libwebkit2gtk-4.1.so.0", WEBKIT)

typedef struct {
  char *id;
  char *url;
  GtkWidget *win;        // undecorated GtkWindow hosting the WebView
  WebKitWebView *web;
  Window xid;            // the GtkWindow's X11 window (reparented under SDL's)
  int x, y, w, h;        // last applied geometry (device px)
  int shown;             // synced this frame?
  int mapped;            // currently visible (mapped)?
} WebView;

static WebView *g_wv;
static int g_count, g_capacity;
static int g_ready;
static Window g_parent;     // SDL window's X11 id
static Display *g_dpy;      // GDK's X11 display connection

void iso_wv_init(unsigned long sdl_x11_window) { g_parent = (Window)sdl_x11_window; }

static int start(void) {
  // X11 only — XEmbed-style reparenting has no Wayland equivalent.
  if (!g_parent || getenv("WAYLAND_DISPLAY")) return 0;
  if (!webKit() || !gtk_init_check(NULL, NULL)) return 0;
  void *gd = gdk_display_get_default();
  if (!gd || !g_type_check_instance_is_a(gd, gdk_x11_display_get_type())) return 0;
  g_dpy = gdk_x11_display_get_xdisplay(gd);
  fprintf(stderr, "[iso] embedded WebView: WebKitGTK (X11)\n");
  return 1;
}

int iso_wv_available(void) {
  static int asked;
  if (!asked) {
    asked = 1;
    g_ready = start();
  }
  return g_ready;
}

static WebView *find(const char *id) {
  for (int i = 0; i < g_count; i++)
    if (strcmp(g_wv[i].id, id) == 0) return &g_wv[i];
  return NULL;
}

static WebView *create(const char *id, const char *url) {
  if (g_count == g_capacity) {
    g_capacity = g_capacity ? 2 * g_capacity : 4;
    g_wv = realloc(g_wv, g_capacity * sizeof(WebView));
  }
  WebView *v = &g_wv[g_count++];
  memset(v, 0, sizeof(*v));
  v->id = strdup(id);
  v->url = strdup(url);
  v->win = gtk_window_new(GTK_WINDOW_POPUP);  // undecorated, no WM frame
  gtk_window_set_resizable(v->win, 1);
  v->web = webkit_web_view_new();
  gtk_container_add(v->win, v->web);
  gtk_widget_realize(v->win);
  v->xid = gdk_x11_window_get_xid(gtk_widget_get_window(v->win));
  // Reparent the browser window as a child of the SDL window (XIDs are
  // server-global, so the GDK connection can reparent into SDL's window).
  XReparentWindow(g_dpy, v->xid, g_parent, 0, 0);
  gtk_widget_show_all(v->win);
  v->mapped = 1;
  webkit_web_view_load_uri(v->web, url);
  return v;
}

void iso_wv_begin_frame(void) {
  for (int i = 0; i < g_count; i++) g_wv[i].shown = 0;
}

void iso_wv_sync(const char *id, const char *url, int x, int y, int w, int h) {
  if (!g_ready) return;
  WebView *v = find(id);
  if (!v) v = create(id, url);
  v->shown = 1;
  if (v->url && url && strcmp(v->url, url) != 0) {
    free(v->url);
    v->url = strdup(url);
    webkit_web_view_load_uri(v->web, url);
  }
  if (!v->mapped) {
    XMapWindow(g_dpy, v->xid);
    gtk_widget_show(v->win);
    v->mapped = 1;
  }
  if (w < 1) w = 1;
  if (h < 1) h = 1;
  if (v->x != x || v->y != y || v->w != w || v->h != h) {
    v->x = x; v->y = y; v->w = w; v->h = h;
    XMoveResizeWindow(g_dpy, v->xid, x, y, w, h);
    gtk_window_resize(v->win, w, h);
  }
  XFlush(g_dpy);
}

// Hide (unmap) any browser not synced this frame rather than destroying it, so
// it's reused (and reloads aren't needed) when it reappears. Returns the number
// currently visible (so the loop keeps pumping GTK while any are shown).
int iso_wv_end_frame(void) {
  int active = 0;
  for (int i = 0; i < g_count; i++) {
    WebView *v = &g_wv[i];
    if (!v->shown && v->mapped) {
      gtk_widget_hide(v->win);
      XUnmapWindow(g_dpy, v->xid);
      v->mapped = 0;
    }
    if (v->mapped) active++;
  }
  if (g_count) XFlush(g_dpy);
  return active;
}

void iso_wv_end(const char *id) {
  WebView *v = find(id);
  if (!v) return;
  XUnmapWindow(g_dpy, v->xid);
  gtk_widget_destroy(v->win);  // its web view and its page with it
  XFlush(g_dpy);
  free(v->id);
  free(v->url);
  *v = g_wv[--g_count];
  iso_wv_pump();
}

void iso_wv_pump(void) {
  if (!g_ready) return;
  int n = 0;
  while (gtk_events_pending() && n++ < 256) gtk_main_iteration_do(0);
}
