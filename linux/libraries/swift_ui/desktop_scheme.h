// Whether the desktop is set to dark, and hearing of it when that changes:
// the freedesktop settings portal's `color-scheme`, which GNOME, KDE and the
// other desktops answer alike. And whether it asks for less motion.
//
// GIO is opened when first asked (late_library.h); without it a desktop asks
// for nothing.

#ifndef ISOMER_DESKTOP_SCHEME_H
#define ISOMER_DESKTOP_SCHEME_H

#ifdef __cplusplus
extern "C" {
#endif

// 1 where the desktop asks for dark; 0 where it asks for light, has no
// preference, or there is no desktop to ask. The first call asks, and waits
// at most a fifth of a second for the answer, so that a window doesn't open
// light and turn dark; a later answer is taken when it comes. Each call after
// it takes what has come in since, without waiting. One thread's only.
//
// ISO_DARK decides instead of the desktop where it is set: 0 for light,
// anything else for dark.
int iso_desktop_dark(void);

// 1 where GNOME's settings (which the other GTK desktops share) turn
// animations off, else 0. Read from GSettings, without starting GTK.
int iso_desktop_reduce_motion(void);

#ifdef __cplusplus
}
#endif

#endif  // ISOMER_DESKTOP_SCHEME_H
