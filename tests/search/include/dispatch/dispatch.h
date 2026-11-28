#ifndef LM_SEARCH_QUEUED_DISPATCH
#define LM_SEARCH_QUEUED_DISPATCH
typedef void *dispatch_queue_t;
void LMSearchTestDispatch(void (^block)(void));
static inline dispatch_queue_t dispatch_get_main_queue(void) { return (void *)1; }
static inline void dispatch_async(dispatch_queue_t queue, void (^block)(void)) { (void)queue; LMSearchTestDispatch(block); }
#endif
