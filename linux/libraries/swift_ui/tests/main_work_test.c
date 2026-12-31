// Work for the main thread ends its wait for a window's event (main_work.h).

#include "linux/libraries/swift_ui/main_work.h"

#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/eventfd.h>
#include <unistd.h>

static int fd;

static void check(int ok, const char *what) {
  if (ok) return;
  fprintf(stderr, "FAILED: %s\n", what);
  exit(1);
}

static void queue(void) {
  uint64_t one = 1;
  check(write(fd, &one, sizeof one) == sizeof one, "write");
}

static void work(void) {
  uint64_t count;
  check(read(fd, &count, sizeof count) == sizeof count, "read");
}

static void *later(void *arg) {
  usleep(50 * 1000);
  if (arg) queue();
  else iso_main_work_wake();
  return NULL;
}

// How long a wait of up to ten seconds takes.
static uint64_t waited(void) {
  SDL_Event e;
  uint64_t start = SDL_GetTicks64();
  iso_main_work_wait_event(&e, 10000);
  while (SDL_PollEvent(&e)) {}
  return SDL_GetTicks64() - start;
}

int main(void) {
  setenv("SDL_VIDEODRIVER", "dummy", 1);
  check(SDL_Init(SDL_INIT_VIDEO) == 0, "SDL_Init");
  SDL_Event e;
  while (SDL_PollEvent(&e)) {}

  check(!iso_main_work_waits(0), "nothing is watched yet");
  fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
  iso_main_work_watch(fd);
  check(!iso_main_work_waits(0), "no work yet");

  // Work that waits already, and is not lost by looking.
  queue();
  check(iso_main_work_waits(0) && iso_main_work_waits(0), "work waits");
  check(waited() < 5000, "a wait with work there");
  work();

  // Work that comes during the wait, again and again.
  for (int i = 0; i < 5; i++) {
    pthread_t thread;
    pthread_create(&thread, NULL, later, &fd);
    uint64_t ms = waited();
    check(ms >= 20 && ms < 5000, "a wait that work ends");
    check(iso_main_work_waits(0), "its work");
    work();
    pthread_join(thread, NULL);
  }

  // A wake without work (a download that came in).
  pthread_t thread;
  pthread_create(&thread, NULL, later, NULL);
  check(waited() < 5000, "a wait that a wake ends");
  pthread_join(thread, NULL);
  check(!iso_main_work_waits(0), "no work left");

  // Nothing comes: the timeout, and no turns without a reason.
  uint64_t start = SDL_GetTicks64();
  int turns = 0;
  while (SDL_GetTicks64() - start < 320) {
    iso_main_work_wait_event(&e, 32);
    turns++;
  }
  check(turns <= 12, "an idle loop sleeps");
  puts("main_work_test: passed");
  return 0;
}
