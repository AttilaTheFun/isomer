// A system library an app opens when it first uses it, instead of linking it:
// the app starts without it, sooner, and runs where it isn't installed, and
// the build needs none of its headers.
//
//   #define FUNCTIONS(F) \
//     F(int, g_file_test, const char *, int) \
//     ...
//   FUNCTIONS(LATE_FUNCTION)
//   LATE_LIBRARY(gio, "libgio-2.0.so.0", FUNCTIONS)
//
// declares them, each called by its own name once `gio()` has said 1: the
// library and every one of them are there (a library's own dependencies' too).

#ifndef ISOMER_LATE_LIBRARY_H
#define ISOMER_LATE_LIBRARY_H

#include <dlfcn.h>
#include <stdio.h>

#define LATE_FUNCTION(result, name, ...) static result (*name)(__VA_ARGS__);

#define LATE_LOOKUP(result, name, ...)                      \
  if (!(name = (result(*)(__VA_ARGS__))dlsym(library, #name))) \
    missing = #name;

#define LATE_LIBRARY(opened, file, FUNCTIONS)                              \
  static int opened(void) {                                                \
    static int state = -1;                                                 \
    if (state >= 0) return state;                                          \
    const char *missing = NULL;                                            \
    void *library = dlopen(file, RTLD_LAZY | RTLD_LOCAL);                  \
    if (library) {                                                         \
      FUNCTIONS(LATE_LOOKUP)                                               \
      if (missing) fprintf(stderr, "[iso] %s has no %s\n", file, missing); \
    }                                                                      \
    return state = library && !missing;                                    \
  }

#endif  // ISOMER_LATE_LIBRARY_H
