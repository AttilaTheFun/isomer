// Flat C API for the native Linux host + renderer.
//
// The Swift host bridge (`LinuxHost.swift`) calls these functions; the
// implementation (`renderer.c`) is an OpenGL renderer hosted in an SDL2 window
// (SDL2_ttf for text, stb_image for image decode, libcurl for async HTTP). This
// mirrors how the wasm host calls into a JavaScript/WebGPU renderer, the Android
// host calls into a Kotlin/GLES one, and the Windows host calls into a
// Direct2D/Win32 one — here both the window/event loop and the renderer are
// native and exposed as plain C so Swift can drive them directly.
//
// All geometry is in logical points; the renderer applies the display scale.

#ifndef ISOMER_LINUX_RENDERER_H
#define ISOMER_LINUX_RENDERER_H

#ifdef __cplusplus
extern "C" {
#endif

// --- Window + event loop ------------------------------------------------

// Input callbacks the host registers so SDL events reach the runtime.
typedef void (*iso_pointer_callback)(int kind, double x, double y);
typedef void (*iso_wheel_callback)(double x, double y, double dx, double dy);
typedef void (*iso_resize_callback)(double width, double height);

void iso_set_pointer_callback(iso_pointer_callback cb);
void iso_set_wheel_callback(iso_wheel_callback cb);
void iso_set_resize_callback(iso_resize_callback cb);

// Create the top-level window and the OpenGL context. `title` is UTF-8.
// `width`/`height` are the desired client size in logical points. Returns
// nonzero on success, 0 if the window/context/GL could not be created.
int iso_window_create(double width, double height, const char* title);

// Current drawable size in logical points.
void iso_window_size(double* out_width, double* out_height);

// Device-pixel drawable size and DPI scale (device px per logical point) —
// MetalRenderer surface's inputs (viewport sizing + scissor rects).
void iso_window_size_px(double* out_width, double* out_height);
double iso_window_scale(void);

// The main queue's descriptor, readable while work waits there: such work ends
// the two waits below. And whether some waits now.
void iso_watch_main_queue(int fd);
int iso_main_queue_waits(void);

// Process pending SDL events, blocking up to `timeout_ms` for the first one
// (0 = poll without blocking) so the render loop can idle without spinning.
// Returns 0 once the window is closed, nonzero to keep running.
int iso_pump_events(int timeout_ms);

// Block briefly to pace the render loop without pegging the CPU (vsync also
// throttles, but this caps the loop if vsync is unavailable). Returns 1 before
// the time is over when the main queue has work: do it and call again.
int iso_frame_wait(void);

// --- Frame lifecycle ----------------------------------------------------
// The runtime draws through MetalRenderer (Metal over OpenGL ES 3.1, its frame
// copied into the window as the tree is drawn); the host presents. iso_end_frame evicts stale text textures and swaps buffers.

void iso_end_frame(void);

// --- MetalRenderer rasterization ----------------------------------------------
// The services half of the MetalRenderer: rasterize a spec (JSON —
// {kind: "text"|"gradient"|"shadow"|"image", …}; see HostBridge.rasterize)
// into [w u32 LE][h u32 LE][PREMULTIPLIED RGBA8…] at the window's DPI scale.
// Returns a pointer valid until the next call (main thread only), or NULL
// when unavailable (e.g. an image still loading). Text renders via SDL2_ttf
// (wrapping matches iso_measure_text), gradients/shadows on the CPU, images
// from the retained stb decodes — no GL calls.
const unsigned char* iso_rasterize(const char* spec, int spec_len, int* out_len);

// --- Draw primitives (host-view widgets only) -----------------------------
// The runtime no longer calls these; they remain as the drawing vocabulary
// of the native-control cards and popups this host draws itself (see
// iso_control_sync / iso_host_sync_end in renderer.c).

void iso_fill_rect(double x, double y, double w, double h, double corner_radius,
                   double r, double g, double b, double a);
void iso_stroke_rect(double x, double y, double w, double h, double corner_radius,
                     double line_width, double r, double g, double b, double a);
void iso_fill_gradient(double x, double y, double w, double h, double corner_radius,
                       const char* json, int json_len);
void iso_draw_shadow(double x, double y, double w, double h, double corner_radius,
                     double blur, double dx, double dy,
                     double r, double g, double b, double a);
void iso_draw_text(const char* text, int text_len, double x, double y, double w, double h,
                   double font_size, int weight, double r, double g, double b, double a);
void iso_measure_text(const char* text, int text_len, double font_size, int weight, int monospaced,
                      double wrap_width, double* out_width, double* out_height);

// Whether a text is too long to be one picture (iso_text_lines).
int iso_long_text(const char* text, int text_len, double font_size, int weight, int monospaced, double wrap_width);

// The lines of a text at a font's size, wrapped as iso_measure_text wraps, but
// found without drawing it: for texts too long to be one picture. Returns
// their number and sets `*out_lines` to their bytes (a start and an end each,
// good until the next call), the widest one's width, the height of one line
// alone, and the distance from one line to the next.
int iso_text_lines(const char* text, int text_len, double font_size, int weight, int monospaced,
                   double wrap_width,
                   const int** out_lines, double* out_width, double* out_height, double* out_advance);
void iso_push_clip(double x, double y, double w, double h, double corner_radius);
void iso_pop_clip(void);
void iso_push_transform(double a, double b, double c, double d, double e, double f);
void iso_pop_transform(void);

// Image support. `iso_image_info` returns 0 = loading, 1 = ready, 2 = failed.
int iso_image_info(const char* source, int source_len, int is_remote,
                   double* out_width, double* out_height);

// --- Text input ---------------------------------------------------------

// The host enables SDL text input between begin/end and passes on what is
// typed and the keys pressed; the runtime keeps the text and edits it
// (Runtime.insertText and fieldKey).
typedef void (*iso_text_input_callback)(const char* utf8);
// "left", "right", "up", "down", "home", "end", "pageup", "pagedown",
// "backspace", "delete", "return", "tab", "escape", or a letter with Control.
typedef void (*iso_text_key_callback)(const char* name, int shift, int control);
void iso_set_text_input_callback(iso_text_input_callback cb);
void iso_set_text_key_callback(iso_text_key_callback cb);
// Each key first, before the two above hear of it: `KeyPress(hostValue:)`'s
// report. Nonzero when the app took it, so that the field never gets it.
typedef int (*iso_key_press_callback)(const char* utf8);
void iso_set_key_press_callback(iso_key_press_callback cb);

void iso_begin_text_input(void);
void iso_end_text_input(void);

// --- Networking (async HTTP GET) ----------------------------------------

// Invoked on the main thread (from iso_drain_fetches) when a request finishes.
typedef void (*iso_fetch_callback)(int request_id, int ok, const char* body, int len);
void iso_set_fetch_callback(iso_fetch_callback cb);

void iso_fetch(int request_id, const char* url, int url_len);
// Both return the number of items processed (so the loop can request a render
// when async work — a downloaded image — has updated the scene).
int iso_drain_fetches(void);   // deliver completed fetches (main thread)
int iso_drain_images(void);    // decode any downloaded remote images (main thread)

// A picture an app decoded through ImageIO (`Image(cgImage)`): its encoded
// bytes, handed over at its first draw, decoded under its source key; and
// forgotten when the app's last reference goes (main thread, both).
void iso_register_image(const char* source, int source_len, const unsigned char* bytes, int len);
void iso_forget_image(const char* source, int source_len);
// A thumbnail decoded now, on the thread that asks: no larger than `most` on
// its longest side, turned upright from EXIF orientation `turn`. Drawn by its
// source key, and forgotten as above. 0 where the bytes don't decode.
int iso_decode_thumbnail(const char* source, int source_len, const unsigned char* bytes, int len,
                         int most, int turn, int* out_width, int* out_height);

// --- Native host views (form controls) ----------------------------------

// Reconciled each frame between begin/end. The Linux renderer draws Picker /
// Menu / DatePicker into the GL frame (composited over the runtime's
// placeholder) and hit-tests them so a tap advances the selection; WebView is
// drawn as a labeled placeholder. Geometry is in logical points.
void iso_host_sync_begin(void);
void iso_host_sync_end(void);

// Nonzero (and clears) when a host widget changed what's drawn (a popup opened /
// closed, a slider dragged) — these don't route through the runtime, so the loop
// schedules a frame in response.
int iso_take_render_request(void);

// Whether WebViews are real browsers here; the first call opens WebKitGTK.
int iso_webviews_embedded(void);
void iso_webview_sync(const char* id, int id_len, const char* url, int url_len,
                      double x, double y, double w, double h);
// The page of a WebView that is gone from the app ends.
void iso_webview_end(const char* id, int id_len);

typedef void (*iso_control_changed_callback)(const char* id, int id_len,
                                             const char* value, int value_len);
void iso_set_control_changed_callback(iso_control_changed_callback cb);

// `kind` is "picker", "menu", or "datepicker". `value` is the selection index
// (picker/menu) or ISO yyyy-MM-dd (datepicker); `options` is the newline-joined
// option labels (combo kinds; empty otherwise).
void iso_control_sync(const char* id, int id_len, const char* kind, int kind_len,
                      const char* value, int value_len,
                      const char* options, int options_len,
                      double x, double y, double w, double h);

// --- IsomerBridge (logging / clock / openURL) ------------------------

void iso_bridge_log(const char* message, int len);
double iso_bridge_epoch_millis(void);
void iso_bridge_open_url(const char* url, int len);

// 1 where the desktop is set to show no animations, else 0.
int iso_bridge_reduce_motion(void);

// 1 where the desktop is set to dark, else 0 (desktop_scheme.h): asked on
// each turn of the loop, since it may change while the app runs.
int iso_bridge_dark(void);

// The system clipboard's text, UTF-8. A read answers null where it holds no
// text; its bytes last until the next read.
void iso_clipboard_set(const char* text, int len);
const char* iso_clipboard_text(int* len);

#ifdef __cplusplus
}  // extern "C"
#endif

#endif  // ISOMER_LINUX_RENDERER_H
