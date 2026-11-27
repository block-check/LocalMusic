#ifndef LM_HOST_DISPATCH_H
#define LM_HOST_DISPATCH_H
/* Deterministic test adapter only. It tests API contracts, NOT dispatch timing,
 * threading, block retention or main-run-loop behavior on iOS. */
typedef void *dispatch_queue_t;
static inline dispatch_queue_t dispatch_get_main_queue(void) { return (void *)0; }
static inline void dispatch_async(dispatch_queue_t queue, void (^work)(void)) { (void)queue; work(); }
#endif
