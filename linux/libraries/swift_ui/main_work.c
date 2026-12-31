#include "main_work.h"

#include <errno.h>
#include <poll.h>
#include <pthread.h>
#include <semaphore.h>
#include <stdatomic.h>

static int g_fd = -1;
static sem_t g_ask;             // the main thread is about to sleep
static atomic_int g_watching;  // the watcher has been asked and not answered

static int readable(int fd, int timeout_ms) {
  struct pollfd p = {.fd = fd, .events = POLLIN};
  return poll(&p, 1, timeout_ms) > 0 && (p.revents & POLLIN) != 0;
}

void iso_main_work_wake(void) {
  SDL_Event e;
  SDL_zero(e);
  e.type = SDL_USEREVENT;
  SDL_PushEvent(&e);
}

// Looks at the descriptor only when asked: it stays readable until the main
// thread has done the work, and the watcher would spin meanwhile.
static void *watch(void *arg) {
  (void)arg;
  for (;;) {
    while (sem_wait(&g_ask) != 0 && errno == EINTR) {}
    while (!readable(g_fd, -1)) {}
    atomic_store(&g_watching, 0);
    iso_main_work_wake();
  }
  return NULL;
}

void iso_main_work_watch(int fd) {
  if (g_fd >= 0 || fd < 0) return;
  pthread_t thread;
  g_fd = fd;
  if (sem_init(&g_ask, 0, 0) != 0 || pthread_create(&thread, NULL, watch, NULL) != 0) {
    g_fd = -1;  // as without a watcher: the wait's own timeout ends it
    return;
  }
  pthread_detach(thread);
}

int iso_main_work_waits(int timeout_ms) {
  if (g_fd < 0) return 0;
  return readable(g_fd, timeout_ms);
}

int iso_main_work_wait_event(SDL_Event *event, int timeout_ms) {
  if (iso_main_work_waits(0)) return SDL_PollEvent(event);
  if (g_fd >= 0 && !atomic_exchange(&g_watching, 1)) sem_post(&g_ask);
  return SDL_WaitEventTimeout(event, timeout_ms);
}
