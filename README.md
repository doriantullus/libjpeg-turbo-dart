# libjpeg-turbo-dart

A pure Dart reimplementation of [libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo), the fast JPEG compression/decompression library.

## Overview

This is a from-scratch port of the entire libjpeg-turbo C library to Dart 3.12.2. It implements:

- **JPEG baseline (sequential) compression and decompression**
- **Progressive JPEG** compression and decompression
- **Lossless JPEG** compression and decompression
- **Arithmetic coding** (encoder and decoder)
- **Huffman coding** (encoder and decoder)
- **All three DCT/IDCT methods**: integer slow (islow), integer fast (ifast), floating-point
- **All 15 reduced-size IDCT variants** (1×1 through 16×16, excluding 8×8)
- **Color space conversion**: RGB, YCbCr, CMYK, YCCK, grayscale, RGB565, and extended RGB variants (RGBX, BGR, BGRX, XBGR, XRGB, RGBA, BGRA, ABGR, ARGB)
- **Chroma subsampling**: H1V1, H2V1, H2V2, H1V2, fancy upsampling/downsampling, merged upsampling
- **Color quantization**: 1-pass (ordered dither) and 2-pass (Floyd-Steinberg)
- **Lossless transcoding** (jpegtran-style transforms): flip, rotate, transpose, crop, trim
- **ICC profile** reading and writing
- **TurboJPEG API** — simplified wrapper API for compression/decompression
- **Transform support** (transupp) — lossless JPEG transformations

## What's NOT Ported

- **SIMD optimizations** (SSE2, AVX2, NEON, AltiVec) — not possible in pure Dart/WASM
- **12-bit and 16-bit data precision** variants — the architecture supports them but the type system makes this complex in Dart. The 8-bit precision path is fully implemented.
- **File I/O utilities** (cjpeg, djpeg, jpegtran CLI tools) — these are application-level, not library-level

## License

This software is covered by two compatible BSD-style open source licenses, identical to the original libjpeg-turbo:

- **The IJG (Independent JPEG Group) License** — applies to the libjpeg API library and associated code
- **The Modified (3-clause) BSD License** — applies to the TurboJPEG API library and associated programs

See [LICENSE.md](LICENSE.md) and [README.ijg](README.ijg) for full license text.

### Provenance

This package is a derivative work: a translation of the
[libjpeg-turbo](https://github.com/libjpeg-turbo/libjpeg-turbo) 3.2.0 C
sources (themselves based on the Independent JPEG Group's libjpeg) into
Dart.  Per the IJG license conditions, the original copyright notices are
retained unaltered in every ported source file, the accompanying
`README.ijg` file is included unaltered, and this section documents that
the sources have been modified (translated from C to Dart, with
Dart-specific restructuring and optimizations).  The Dart port itself is

- Copyright (C) 2026, Fredrik Smedberg

and that notice is layered on top of the original ones in each ported
file, the same way libjpeg-turbo layers its notices over the IJG's.  The
port is distributed under the same licenses as the code it derives from.

## Usage

```dart
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

// Compress an image to JPEG
final compressor = TjCompressor();
final jpegData = compressor.compress(
  imageData, // Uint8List of pixel data
  width,
  height,
  pixelFormat: TjPf.rgb,
  quality: 90,
  subsamp: TjSamp.samp444,
);

// Decompress a JPEG image
final decompressor = TjDecompressor();
final image = decompressor.decompress(
  jpegData,
  width: desiredWidth,
  height: desiredHeight,
  pixelFormat: TjPf.rgb,
);
```

## Architecture

The code follows the original libjpeg-turbo architecture with these key modules:

| Module | Files | Description |
|--------|-------|-------------|
| Core types | `jpeglib.dart`, `jmorecfg.dart`, `jconfig.dart` | Data structures, type definitions |
| Error handling | `jerror.dart` | Error codes, message table, error manager |
| Memory manager | `jmemmgr.dart` | Pool-based allocation (simplified for Dart GC) |
| DCT/IDCT | `jfdct_*.dart`, `jidct_*.dart`, `jdct.dart` | Forward/inverse DCT algorithms |
| Huffman coding | `jchuff.dart`, `jdhuff.dart`, `jstdhuff.dart` | Huffman encode/decode |
| Arithmetic coding | `jcarith.dart`, `jdarith.dart`, `jaricom.dart` | Arithmetic encode/decode |
| Color conversion | `jccolor.dart`, `jdcolor.dart` | RGB↔YCbCr, CMYK↔YCCK, etc. |
| Sampling | `jcsample.dart`, `jdsample.dart` | Chroma up/downsampling |
| Compression | `jcapimin.dart`, `jcparam.dart`, `jcmaster.dart`, etc. | Full compression pipeline |
| Decompression | `jdapimin.dart`, `jdmaster.dart`, `jdmarker.dart`, etc. | Full decompression pipeline |
| Progressive | `jcphuff.dart`, `jdphuff.dart` | Progressive Huffman |
| Lossless | `jclhuff.dart`, `jdlhuff.dart`, `jcdiffct.dart`, `jddiffct.dart` | Lossless JPEG |
| Transform | `transupp.dart` | Lossless JPEG transformations |
| TurboJPEG API | `turbojpeg.dart`, `tjutil.dart` | Simplified API wrapper |

## Acknowledgment

This software is based in part on the work of the Independent JPEG Group.