// libcutils' shared memory over an ordinary memory file. Android 6's runtime
// makes its heaps in /dev/ashmem, a device today's Linux kernels don't have;
// preloaded (LD_PRELOAD), these take libcutils' place, so that runtime starts
// in a container (tools/ci/sdk_smoke run-old-android).

#define _GNU_SOURCE
#include <stddef.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

int ashmem_create_region(const char *name, size_t size) {
  int file = (int)syscall(__NR_memfd_create, name ? name : "ashmem", 1 /* MFD_CLOEXEC */);
  if (file >= 0 && ftruncate(file, (off_t)size) != 0) {
    close(file);
    return -1;
  }
  return file;
}

int ashmem_set_prot_region(int file, int protection) { return 0; }
int ashmem_pin_region(int file, size_t offset, size_t length) { return 0; }
int ashmem_unpin_region(int file, size_t offset, size_t length) { return 0; }

int ashmem_get_size_region(int file) {
  struct stat status;
  return fstat(file, &status) != 0 ? -1 : (int)status.st_size;
}
