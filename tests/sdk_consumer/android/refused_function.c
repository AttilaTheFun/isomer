// A library Android 6 can't load: it calls a function Android's C library has
// from Android 9 (getrandom, declared here as the NDK hides it below that).
// sdk_smoke run-old-android's own test: it must see Android 6 refuse it.

#include <sys/types.h>

ssize_t getrandom(void *buffer, size_t count, unsigned int flags);

ssize_t refused_function(void) {
  char byte;
  return getrandom(&byte, 1, 0);
}
