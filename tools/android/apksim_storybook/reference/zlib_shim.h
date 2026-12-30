#pragma once
// The system's zlib, as a module (Archive.swift).
#include <zlib.h>

static inline int iso_inflate_raw_init(z_stream *stream) { return inflateInit2(stream, -MAX_WBITS); }
