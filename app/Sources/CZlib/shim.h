#ifndef GLANCE_CZLIB_SHIM_H
#define GLANCE_CZLIB_SHIM_H

#include <zlib.h>

// zlib's init calls are macros, which Swift does not import.

// A raw DEFLATE stream (no zlib header or checksum) with a window of
// 1 << window_bits bytes.
static inline int glance_deflate_init(z_streamp stream, int level, int window_bits, int mem_level) {
    return deflateInit2(stream, level, Z_DEFLATED, -window_bits, mem_level, Z_DEFAULT_STRATEGY);
}

static inline int glance_inflate_init(z_streamp stream, int window_bits) {
    return inflateInit2(stream, -window_bits);
}

#endif
