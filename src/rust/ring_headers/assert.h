#ifndef MUSIC_RING_ASSERT_H
#define MUSIC_RING_ASSERT_H
#ifdef NDEBUG
#define assert(expr) ((void)0)
#else
#define assert(expr) ((void)((expr) ? 0 : (__builtin_trap(), 0)))
#endif
#endif
