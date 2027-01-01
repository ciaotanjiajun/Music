#ifndef MUSIC_RING_STDLIB_H
#define MUSIC_RING_STDLIB_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
void *malloc(size_t size);
void *calloc(size_t count, size_t size);
void *realloc(void *ptr, size_t size);
void free(void *ptr);
void abort(void);
#define _byteswap_ulong(x) __builtin_bswap32((unsigned int)(x))
#define _byteswap_uint64(x) __builtin_bswap64((unsigned long long)(x))
#ifdef __cplusplus
}
#endif
#endif
