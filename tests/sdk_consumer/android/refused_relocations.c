// A library Android 6 can't load: its pointers are relocated by RELR alone,
// which Android 9's loader is the first to read (BUILD.bazel links it so).
// Android 6's ignores them, and the constructor follows a pointer that was
// never relocated. sdk_smoke run-old-android's own test: it must see that.

static volatile int value = 42;
static volatile int *volatile pointers[] = {&value, &value};

__attribute__((constructor)) static void follow(void) { *pointers[0] = *pointers[1] + 1; }
