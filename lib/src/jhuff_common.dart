// jhuff_common.dart
//
// Dart port of jhuff.h, jchuff.h (common portions).
// Common Huffman types and utilities shared between encoder and decoder.
//
// This file was part of the Independent JPEG Group's software:
// Copyright (C) 1991-1997, Thomas G. Lane.
// libjpeg-turbo Modifications:
// Copyright (C) 2010-2011, 2015-2016, 2021-2025, D. R. Commander.
// Copyright (C) 2018, Matthias Räncker.
// Copyright (C) 2022, Felix Hanau.
// Dart port:
// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// file.
//
// This file contains declarations for Huffman entropy coding/decoding
// routines that are shared between the sequential encoder (jchuff.c), the
// progressive encoder (jcphuff.c), the sequential decoder (jdhuff.c), the
// progressive decoder (jdphuff.c), and the lossless decoder (jdlhuff.c).

// ============================================================
// Huffman-specific constants
// ============================================================

/// Number of bits of lookahead used by the Huffman decoder.
const int huffLookahead = 8;

/// Bit buffer size — we always use 64-bit buffers in the Dart port.
const int bitBufSize = 64;

/// Mask for the low [bitBufSize] bits of the bit buffer.
///
/// In C the bit buffer is a `uint64_t`, so bits shifted past the top
/// (already-consumed bits) are discarded automatically.  In Dart integers
/// are arbitrary-precision, so we must explicitly mask after shifting to
/// keep only the low 64 bits — otherwise extracted bits read stale
/// consumed bits instead of the current ones.
const int bitBufMask = (1 << bitBufSize) - 1;

// Note: JHuffTbl is already defined in jpeglib.dart with bits[17],
// huffval[256], and sentTable fields.
//
// Note: jpegNaturalOrder is already defined in jutils.dart.

// ============================================================
// Bit-counting helpers (from jpeg_nbits.h)
// ============================================================

/// Number of bits needed to represent the absolute value of [x].
///
/// Equivalent to the C macro `JPEG_NBITS(x)` which returns 0 for 0,
/// and `floor(log2(|x|)) + 1` for nonzero values.
int jpegNbits(int x) {
  return (x < 0 ? -x : x).bitLength;
}

/// Number of bits needed to represent a nonzero positive value [x].
/// Equivalent to `JPEG_NBITS_NONZERO(x)`.  `int.bitLength` compiles to a
/// count-leading-zeros instruction, replacing the shift loop.
int jpegNbitsNonzero(int x) {
  assert(x > 0);
  return x.bitLength;
}
