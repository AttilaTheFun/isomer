// The main thread's work beside its window's events: SDL sleeps until an
// event, and the main queue's work (a `.task`, an `await` coming back) is none.
#ifndef ISO_MAIN_WORK_H
#define ISO_MAIN_WORK_H

#include <SDL2/SDL.h>

// `fd` can be read while work waits, as the main queue's own descriptor can.
// Called once, on the main thread, after SDL_Init.
void iso_main_work_watch(int fd);

// Whether work waits, or comes within `timeout_ms` (0: only a look).
int iso_main_work_waits(int timeout_ms);

// SDL_WaitEventTimeout, which work ends too.
int iso_main_work_wait_event(SDL_Event *event, int timeout_ms);

// Ends the main thread's wait for an event, from any thread.
void iso_main_work_wake(void);

#endif
