/*
 * jconfig.dart
 *
 * Dart port of jconfig.h / jconfig.h.in
 * Configuration constants for the JPEG library.
 *
 * Copyright (C) 2009-2026 D. R. Commander
 * Copyright (C) 1991-2020 Thomas G. Lane, Guido Vollbeding
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

/// JPEG library version (mimicking libjpeg-turbo version 3.1)
const int jpegLibVersion = 80;

/// Whether the library supports C_ARITH_CODING / D_ARITH_CODING
const bool withArithCoding = true;

/// Whether the library supports 12-bit precision
const bool bitsInJsampleIs8 = true;

/// Whether SIMD extensions are available (always false in pure Dart)
const bool withSimd = false;

/// Whether profiling is enabled
const bool withProfile = false;

/// Whether lossless JPEG is supported
const bool cLosslessSupported = true;
const bool dLosslessSupported = true;
