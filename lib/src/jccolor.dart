/*
 * jccolor.dart
 *
 * Dart port of jccolor.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright 2009 Pierre Ossman <ossman@cendio.se> for Cendio AB
 * Copyright (C) 2009-2012, 2015, 2022, 2024-2025, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains input colorspace conversion routines.
 */

import 'dart:typed_data';

import 'jpeglib.dart';
import 'jmorecfg.dart';
import 'jerror.dart';

// ============================================================
// Fixed-point constants
// ============================================================

/// Speediest right-shift on some machines
const int scaleBits = 16;

/// One half in fixed-point
int get oneHalf => 1 << (scaleBits - 1);

/// FIX(x) = round to nearest integer scaled by 2^16
int fix(double x) => (x * (1 << scaleBits) + 0.5).toInt();

// ============================================================
// RGB -> YCbCr table offsets (into one big lookup table)
// ============================================================

// C computes the section offsets at compile time from _MAXJSAMPLE
// (jccolor.c R_Y_OFF..B_CR_OFF, TABLE_SIZE); the single-pipeline port
// computes them at runtime from cinfo.dataPrecision in rgbYccStart and
// stores them on the converter (2048-entry table at 8-bit, 32768 at
// 12-bit).  Only the R => Y offset is the same at every precision.
const int rYOff = 0; // offset to R => Y section

// Compile-time 8-bit offsets for the 8-bit-specialized converter bodies
// (measurably faster than runtime offsets in the per-pixel loops; C gets
// the same effect by compiling jccolor.c per precision).
const int _gYOff8 = 1 * (maxJsample + 1);
const int _bYOff8 = 2 * (maxJsample + 1);
const int _rCbOff8 = 3 * (maxJsample + 1);
const int _gCbOff8 = 4 * (maxJsample + 1);
const int _bCbOff8 = 5 * (maxJsample + 1); // B=>Cb == R=>Cr
const int _gCrOff8 = 6 * (maxJsample + 1);
const int _bCrOff8 = 7 * (maxJsample + 1);

// ============================================================
// Private subobject
// ============================================================

/// Private color converter state (mirrors my_color_converter)
class _MyColorConverter extends JpegColorConverter {
  /// Table for RGB to YCbCr conversion (length = 8 * (maxSample + 1))
  List<int>? rgbYccTab;

  /// Runtime table-section offsets, k * (maxSample + 1).  Filled in by
  /// rgbYccStart; the defaults match the 8-bit layout.
  int gYOff = 1 * (maxJsample + 1); // offset to G => Y section
  int bYOff = 2 * (maxJsample + 1); // offset to B => Y section
  int rCbOff = 3 * (maxJsample + 1);
  int gCbOff = 4 * (maxJsample + 1);
  int bCbOff = 5 * (maxJsample + 1); // B=>Cb and R=>Cr are the same
  int gCrOff = 6 * (maxJsample + 1);
  int bCrOff = 7 * (maxJsample + 1);

  /// RANGE_LIMIT mask: 12-bit samples ride in 16-bit containers, so C masks
  /// them with 0xFFF before the table lookups (jccolor.c RANGE_LIMIT).  At
  /// 8-bit RANGE_LIMIT is the identity, expressed here as an all-ones mask.
  int rangeMask = -1;

  /// Runtime _MAXJSAMPLE for the CMYK complement.
  int maxSample = maxJsample;
}

/// Convenience accessor
_MyColorConverter _getConverter(JpegCompress cinfo) =>
    cinfo.cconvert as _MyColorConverter;

// ============================================================
// RGB -> YCbCr conversion: most common case
// ============================================================

/// Initialize for RGB->YCC colorspace conversion.
void rgbYccStart(JpegCompress cinfo) {
  final _MyColorConverter cconvert = _getConverter(cinfo);

  // Runtime equivalents of C's compile-time constants: _MAXJSAMPLE,
  // CBCR_OFFSET = _CENTERJSAMPLE << SCALEBITS, TABLE_SIZE, and the section
  // offsets k * (_MAXJSAMPLE + 1).
  final int maxSample = (1 << cinfo.dataPrecision) - 1;
  final int cbcrOffset = (1 << (cinfo.dataPrecision - 1)) << scaleBits;
  final int tableSize = 8 * (maxSample + 1);
  cconvert.maxSample = maxSample;
  cconvert.rangeMask = cinfo.dataPrecision == 12 ? 0xFFF : -1;
  final int gYOff = cconvert.gYOff = 1 * (maxSample + 1);
  final int bYOff = cconvert.bYOff = 2 * (maxSample + 1);
  final int rCbOff = cconvert.rCbOff = 3 * (maxSample + 1);
  final int gCbOff = cconvert.gCbOff = 4 * (maxSample + 1);
  final int bCbOff = cconvert.bCbOff = 5 * (maxSample + 1);
  final int gCrOff = cconvert.gCrOff = 6 * (maxSample + 1);
  final int bCrOff = cconvert.bCrOff = 7 * (maxSample + 1);

  // Allocate and fill in the conversion tables.  Int32List: entries max
  // out around FIX(0.5)*maxSample + CBCR_OFFSET + ONE_HALF (2^28-1 at
  // 12-bit), well inside 32 bits, and the typed table keeps the per-pixel
  // loop monomorphic.
  final Int32List rgbYccTab = Int32List(tableSize);
  cconvert.rgbYccTab = rgbYccTab;

  for (int i = 0; i <= maxSample; i++) {
    rgbYccTab[i + rYOff] = fix(0.29900) * i;
    rgbYccTab[i + gYOff] = fix(0.58700) * i;
    rgbYccTab[i + bYOff] = fix(0.11400) * i + oneHalf;
    rgbYccTab[i + rCbOff] = (-fix(0.16874)) * i;
    rgbYccTab[i + gCbOff] = (-fix(0.33126)) * i;
    // We use a rounding fudge-factor of 0.5-epsilon for Cb and Cr.
    // This ensures that the maximum output will round to _MAXJSAMPLE
    // not _MAXJSAMPLE+1, and thus that we don't have to range-limit.
    rgbYccTab[i + bCbOff] = fix(0.50000) * i + cbcrOffset + oneHalf - 1;
    // B=>Cb and R=>Cr tables are the same
    // rgbYccTab[i + rCrOff] = fix(0.50000) * i + cbcrOffset + oneHalf - 1;
    rgbYccTab[i + gCrOff] = (-fix(0.41869)) * i;
    rgbYccTab[i + bCrOff] = (-fix(0.08131)) * i;
  }
}

// ============================================================
// Generic RGB -> YCbCr / grayscale / RGB conversion
// ============================================================

/// Convert some rows of RGB samples to YCbCr.
/// [rOff], [gOff], [bOff] are the byte offsets of R, G, B in the interleaved
/// input. [pixelSize] is the stride between pixels.
void _rgbYccConvertGeneric(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
) {
  // Dispatch once per strip: the 8-bit body keeps compile-time table
  // offsets and no RANGE_LIMIT mask (C's 8-bit build), the 12-bit body
  // uses the runtime offsets and the & 0xFFF mask.
  if (cinfo.dataPrecision == 8) {
    _rgbYccConvertGeneric8(
      cinfo,
      inputBuf,
      outputBuf,
      outputRow,
      numRows,
      rOff,
      gOff,
      bOff,
      pixelSize,
    );
  } else {
    _rgbYccConvertGeneric12(
      cinfo,
      inputBuf,
      outputBuf,
      outputRow,
      numRows,
      rOff,
      gOff,
      bOff,
      pixelSize,
    );
  }
}

void _rgbYccConvertGeneric8(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
) {
  final _MyColorConverter cconvert = _getConverter(cinfo);
  final List<int> ctab = cconvert.rgbYccTab!;
  final int numCols = cinfo.imageWidth;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[row];
    final JSampRow outptr0 = outputBuf[0][outputRow];
    final JSampRow outptr1 = outputBuf[1][outputRow];
    final JSampRow outptr2 = outputBuf[2][outputRow];
    outputRow++;
    int ip = 0;
    for (int col = 0; col < numCols; col++) {
      final int r = inptr[ip + rOff];
      final int g = inptr[ip + gOff];
      final int b = inptr[ip + bOff];
      ip += pixelSize;
      // If the inputs are 0.._MAXJSAMPLE, the outputs of these equations
      // must be too; we do not need an explicit range-limiting operation.
      // Y
      outptr0[col] =
          (ctab[r + rYOff] + ctab[g + _gYOff8] + ctab[b + _bYOff8]) >>
          scaleBits;
      // Cb
      outptr1[col] =
          (ctab[r + _rCbOff8] + ctab[g + _gCbOff8] + ctab[b + _bCbOff8]) >>
          scaleBits;
      // Cr
      outptr2[col] =
          (ctab[r + _bCbOff8] + ctab[g + _gCrOff8] + ctab[b + _bCrOff8]) >>
          scaleBits;
    }
  }
}

void _rgbYccConvertGeneric12(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
) {
  final _MyColorConverter cconvert = _getConverter(cinfo);
  final List<int> ctab = cconvert.rgbYccTab!;
  final int numCols = cinfo.imageWidth;
  // Hoist the runtime table offsets and RANGE_LIMIT mask (& 0xFFF,
  // jccolor.c) so the per-pixel loop reads only locals.
  final int gYOff = cconvert.gYOff, bYOff = cconvert.bYOff;
  final int rCbOff = cconvert.rCbOff, gCbOff = cconvert.gCbOff;
  final int bCbOff = cconvert.bCbOff; // B=>Cb and R=>Cr are the same
  final int gCrOff = cconvert.gCrOff, bCrOff = cconvert.bCrOff;
  final int rangeMask = cconvert.rangeMask;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[row];
    final JSampRow outptr0 = outputBuf[0][outputRow];
    final JSampRow outptr1 = outputBuf[1][outputRow];
    final JSampRow outptr2 = outputBuf[2][outputRow];
    outputRow++;
    int ip = 0;
    for (int col = 0; col < numCols; col++) {
      final int r = inptr[ip + rOff] & rangeMask;
      final int g = inptr[ip + gOff] & rangeMask;
      final int b = inptr[ip + bOff] & rangeMask;
      ip += pixelSize;
      // If the inputs are 0.._MAXJSAMPLE, the outputs of these equations
      // must be too; we do not need an explicit range-limiting operation.
      // Y
      outptr0[col] =
          (ctab[r + rYOff] + ctab[g + gYOff] + ctab[b + bYOff]) >> scaleBits;
      // Cb
      outptr1[col] =
          (ctab[r + rCbOff] + ctab[g + gCbOff] + ctab[b + bCbOff]) >> scaleBits;
      // Cr
      outptr2[col] =
          (ctab[r + bCbOff] + ctab[g + gCrOff] + ctab[b + bCrOff]) >> scaleBits;
    }
  }
}

/// Convert some rows of RGB samples to grayscale.
void _rgbGrayConvertGeneric(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
) {
  final _MyColorConverter cconvert = _getConverter(cinfo);
  final List<int> ctab = cconvert.rgbYccTab!;
  final int numCols = cinfo.imageWidth;
  // 8-bit: compile-time offsets, no mask (C's 8-bit build); 12-bit:
  // runtime offsets + & 0xFFF.
  final bool is8 = cinfo.dataPrecision == 8;
  final int gYOff = is8 ? _gYOff8 : cconvert.gYOff;
  final int bYOff = is8 ? _bYOff8 : cconvert.bYOff;
  final int rangeMask = cconvert.rangeMask;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[row];
    final JSampRow outptr = outputBuf[0][outputRow];
    outputRow++;
    int ip = 0;
    for (int col = 0; col < numCols; col++) {
      final int r = inptr[ip + rOff] & rangeMask;
      final int g = inptr[ip + gOff] & rangeMask;
      final int b = inptr[ip + bOff] & rangeMask;
      ip += pixelSize;
      // Y
      outptr[col] =
          (ctab[r + rYOff] + ctab[g + gYOff] + ctab[b + bYOff]) >> scaleBits;
    }
  }
}

/// Convert some rows of extended-RGB samples to plain RGB (just reorder).
void _rgbRgbConvertGeneric(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
) {
  final int numCols = cinfo.imageWidth;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[row];
    final JSampRow outptr0 = outputBuf[0][outputRow];
    final JSampRow outptr1 = outputBuf[1][outputRow];
    final JSampRow outptr2 = outputBuf[2][outputRow];
    outputRow++;
    int ip = 0;
    for (int col = 0; col < numCols; col++) {
      outptr0[col] = inptr[ip + rOff];
      outptr1[col] = inptr[ip + gOff];
      outptr2[col] = inptr[ip + bOff];
      ip += pixelSize;
    }
  }
}

// ============================================================
// Per-colorspace wrapper functions for RGB -> YCbCr
// ============================================================

void extrgbYccConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbYccConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extRgbRed,
  extRgbGreen,
  extRgbBlue,
  extRgbPixelSize,
);

void extrgbxYccConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbYccConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extRgbxRed,
  extRgbxGreen,
  extRgbxBlue,
  extRgbxPixelSize,
);

void extbgrYccConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbYccConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extBgrRed,
  extBgrGreen,
  extBgrBlue,
  extBgrPixelSize,
);

void extbgrxYccConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbYccConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extBgrxRed,
  extBgrxGreen,
  extBgrxBlue,
  extBgrxPixelSize,
);

void extxbgrYccConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbYccConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extXbgrRed,
  extXbgrGreen,
  extXbgrBlue,
  extXbgrPixelSize,
);

void extxrgbYccConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbYccConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extXrgbRed,
  extXrgbGreen,
  extXrgbBlue,
  extXrgbPixelSize,
);

/// Specialized plain-RGB converter (the overwhelmingly common case), with
/// typed inner loops.  The output rows are the prep controller's Uint16List
/// buffers; the input row is the caller's buffer and gets a Uint8List fast
/// path.  Mirrors the per-format loops the C library compiles from
/// jccolext.c.
void rgbYccConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) {
  // Dispatch once per strip: the 8-bit body keeps compile-time table
  // offsets and no RANGE_LIMIT mask (C's 8-bit build); the 12-bit body
  // uses the runtime offsets and the & 0xFFF mask.
  if (cinfo.dataPrecision == 8) {
    _rgbYccConvert8(cinfo, inputBuf, outputBuf, outputRow, numRows);
  } else {
    _rgbYccConvertGeneric12(
      cinfo,
      inputBuf,
      outputBuf,
      outputRow,
      numRows,
      0,
      1,
      2,
      3,
    );
  }
}

void _rgbYccConvert8(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) {
  final _MyColorConverter cconvert = _getConverter(cinfo);
  final Int32List ctab = cconvert.rgbYccTab! as Int32List;
  final int numCols = cinfo.imageWidth;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[row];
    final Uint16List outptr0 = outputBuf[0][outputRow] as Uint16List;
    final Uint16List outptr1 = outputBuf[1][outputRow] as Uint16List;
    final Uint16List outptr2 = outputBuf[2][outputRow] as Uint16List;
    outputRow++;
    int ip = 0;
    if (inptr is Uint8List) {
      for (int col = 0; col < numCols; col++) {
        final int r = inptr[ip];
        final int g = inptr[ip + 1];
        final int b = inptr[ip + 2];
        ip += 3;
        outptr0[col] =
            (ctab[r + rYOff] + ctab[g + _gYOff8] + ctab[b + _bYOff8]) >>
            scaleBits;
        outptr1[col] =
            (ctab[r + _rCbOff8] + ctab[g + _gCbOff8] + ctab[b + _bCbOff8]) >>
            scaleBits;
        outptr2[col] =
            (ctab[r + _bCbOff8] + ctab[g + _gCrOff8] + ctab[b + _bCrOff8]) >>
            scaleBits;
      }
    } else {
      for (int col = 0; col < numCols; col++) {
        final int r = inptr[ip];
        final int g = inptr[ip + 1];
        final int b = inptr[ip + 2];
        ip += 3;
        outptr0[col] =
            (ctab[r + rYOff] + ctab[g + _gYOff8] + ctab[b + _bYOff8]) >>
            scaleBits;
        outptr1[col] =
            (ctab[r + _rCbOff8] + ctab[g + _gCbOff8] + ctab[b + _bCbOff8]) >>
            scaleBits;
        outptr2[col] =
            (ctab[r + _bCbOff8] + ctab[g + _gCrOff8] + ctab[b + _bCrOff8]) >>
            scaleBits;
      }
    }
  }
}

// ============================================================
// Per-colorspace wrapper functions for RGB -> grayscale
// ============================================================

void extrgbGrayConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbGrayConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extRgbRed,
  extRgbGreen,
  extRgbBlue,
  extRgbPixelSize,
);

void extrgbxGrayConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbGrayConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extRgbxRed,
  extRgbxGreen,
  extRgbxBlue,
  extRgbxPixelSize,
);

void extbgrGrayConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbGrayConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extBgrRed,
  extBgrGreen,
  extBgrBlue,
  extBgrPixelSize,
);

void extbgrxGrayConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbGrayConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extBgrxRed,
  extBgrxGreen,
  extBgrxBlue,
  extBgrxPixelSize,
);

void extxbgrGrayConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbGrayConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extXbgrRed,
  extXbgrGreen,
  extXbgrBlue,
  extXbgrPixelSize,
);

void extxrgbGrayConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbGrayConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extXrgbRed,
  extXrgbGreen,
  extXrgbBlue,
  extXrgbPixelSize,
);

void rgbGrayConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbGrayConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  rgbRed,
  rgbGreen,
  rgbBlue,
  rgbPixelSize,
);

// ============================================================
// Per-colorspace wrapper functions for RGB -> RGB
// ============================================================

void extrgbRgbConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extRgbRed,
  extRgbGreen,
  extRgbBlue,
  extRgbPixelSize,
);

void extrgbxRgbConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extRgbxRed,
  extRgbxGreen,
  extRgbxBlue,
  extRgbxPixelSize,
);

void extbgrRgbConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extBgrRed,
  extBgrGreen,
  extBgrBlue,
  extBgrPixelSize,
);

void extbgrxRgbConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extBgrxRed,
  extBgrxGreen,
  extBgrxBlue,
  extBgrxPixelSize,
);

void extxbgrRgbConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extXbgrRed,
  extXbgrGreen,
  extXbgrBlue,
  extXbgrPixelSize,
);

void extxrgbRgbConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  extXrgbRed,
  extXrgbGreen,
  extXrgbBlue,
  extXrgbPixelSize,
);

void rgbRgbConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  outputBuf,
  outputRow,
  numRows,
  rgbRed,
  rgbGreen,
  rgbBlue,
  rgbPixelSize,
);

// ============================================================
// CMYK -> YCCK conversion
// ============================================================

/// Convert some rows of samples to the JPEG colorspace.
/// This version handles Adobe-style CMYK->YCCK conversion,
/// where we convert R=1-C, G=1-M, and B=1-Y to YCbCr using the same
/// conversion as above, while passing K (black) unchanged.
/// We assume rgbYccStart has been called.
void cmykYcckConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) {
  final _MyColorConverter cconvert = _getConverter(cinfo);
  final List<int> ctab = cconvert.rgbYccTab!;
  final int numCols = cinfo.imageWidth;
  final int maxSample = cconvert.maxSample;
  final int gYOff = cconvert.gYOff, bYOff = cconvert.bYOff;
  final int rCbOff = cconvert.rCbOff, gCbOff = cconvert.gCbOff;
  final int bCbOff = cconvert.bCbOff; // B=>Cb and R=>Cr are the same
  final int gCrOff = cconvert.gCrOff, bCrOff = cconvert.bCrOff;
  final int rangeMask = cconvert.rangeMask;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[row];
    final JSampRow outptr0 = outputBuf[0][outputRow];
    final JSampRow outptr1 = outputBuf[1][outputRow];
    final JSampRow outptr2 = outputBuf[2][outputRow];
    final JSampRow outptr3 = outputBuf[3][outputRow];
    outputRow++;
    int ip = 0;
    for (int col = 0; col < numCols; col++) {
      final int r = maxSample - (inptr[ip + 0] & rangeMask);
      final int g = maxSample - (inptr[ip + 1] & rangeMask);
      final int b = maxSample - (inptr[ip + 2] & rangeMask);
      // K passes through as-is
      outptr3[col] = inptr[ip + 3];
      ip += 4;
      // If the inputs are 0.._MAXJSAMPLE, the outputs of these equations
      // must be too; we do not need an explicit range-limiting operation.
      // Hence the value being shifted is never negative.
      // Y
      outptr0[col] =
          (ctab[r + rYOff] + ctab[g + gYOff] + ctab[b + bYOff]) >> scaleBits;
      // Cb
      outptr1[col] =
          (ctab[r + rCbOff] + ctab[g + gCbOff] + ctab[b + bCbOff]) >> scaleBits;
      // Cr
      outptr2[col] =
          (ctab[r + bCbOff] + ctab[g + gCrOff] + ctab[b + bCrOff]) >> scaleBits;
    }
  }
}

// ============================================================
// Grayscale conversion (no conversion, just copy first component)
// ============================================================

/// Convert some rows of samples to the JPEG colorspace.
/// This version handles grayscale output with no conversion.
/// The source can be either plain grayscale or YCbCr (since Y == gray).
void grayscaleConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) {
  final int numCols = cinfo.imageWidth;
  final int inStride = cinfo.inputComponents;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[row];
    final JSampRow outptr = outputBuf[0][outputRow];
    outputRow++;
    int ip = 0;
    for (int col = 0; col < numCols; col++) {
      outptr[col] = inptr[ip];
      ip += inStride;
    }
  }
}

// ============================================================
// Null conversion (multi-component pass-through)
// ============================================================

/// Convert some rows of samples to the JPEG colorspace.
/// This version handles multi-component colorspaces without conversion.
/// We assume input_components == num_components.
void nullConvert(
  JpegCompress cinfo,
  JSampArray inputBuf,
  JSampImage outputBuf,
  int outputRow,
  int numRows,
) {
  final int nc = cinfo.numComponents;
  final int numCols = cinfo.imageWidth;

  if (nc == 3) {
    for (int row = 0; row < numRows; row++) {
      final JSampRow inptr = inputBuf[row];
      final JSampRow outptr0 = outputBuf[0][outputRow];
      final JSampRow outptr1 = outputBuf[1][outputRow];
      final JSampRow outptr2 = outputBuf[2][outputRow];
      outputRow++;
      int ip = 0;
      for (int col = 0; col < numCols; col++) {
        outptr0[col] = inptr[ip++];
        outptr1[col] = inptr[ip++];
        outptr2[col] = inptr[ip++];
      }
    }
  } else if (nc == 4) {
    for (int row = 0; row < numRows; row++) {
      final JSampRow inptr = inputBuf[row];
      final JSampRow outptr0 = outputBuf[0][outputRow];
      final JSampRow outptr1 = outputBuf[1][outputRow];
      final JSampRow outptr2 = outputBuf[2][outputRow];
      final JSampRow outptr3 = outputBuf[3][outputRow];
      outputRow++;
      int ip = 0;
      for (int col = 0; col < numCols; col++) {
        outptr0[col] = inptr[ip++];
        outptr1[col] = inptr[ip++];
        outptr2[col] = inptr[ip++];
        outptr3[col] = inptr[ip++];
      }
    }
  } else {
    for (int row = 0; row < numRows; row++) {
      // It seems fastest to make a separate pass for each component.
      for (int ci = 0; ci < nc; ci++) {
        final JSampRow inptr = inputBuf[row];
        final JSampRow outptr = outputBuf[ci][outputRow];
        int ip = ci;
        for (int col = 0; col < numCols; col++) {
          outptr[col] = inptr[ip];
          ip += nc;
        }
      }
      outputRow++;
    }
  }
}

// ============================================================
// Empty start_pass method
// ============================================================

/// Empty method for start_pass.
void nullMethod(JpegCompress cinfo) {
  // no work needed
}

// ============================================================
// Module initialization routine for input colorspace conversion
// ============================================================

/// Initialize the color converter for a compression run.
/// Mirrors _jinit_color_converter() in jccolor.c.
void jinitColorConverter(JpegCompress cinfo) {
  // Verify data precision
  if (cinfo.master != null && cinfo.master!.lossless) {
    if (cinfo.dataPrecision > 16 || cinfo.dataPrecision < 2) {
      errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
    }
  } else {
    if (cinfo.dataPrecision != 8 && cinfo.dataPrecision != 12) {
      errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
    }
  }

  final _MyColorConverter cconvert = _MyColorConverter();
  cinfo.cconvert = cconvert;
  // set start_pass to null method until we find out differently
  cconvert.startPass = nullMethod;

  // Make sure input_components agrees with in_color_space
  switch (cinfo.inColorSpace) {
    case JColorSpace.grayscale:
      if (cinfo.inputComponents != 1) {
        errexit(cinfo, JMessageCode.jerrBadInColorspace);
      }
      break;

    case JColorSpace.rgb:
    case JColorSpace.extRgb:
    case JColorSpace.extRgbx:
    case JColorSpace.extBgr:
    case JColorSpace.extBgrx:
    case JColorSpace.extXbgr:
    case JColorSpace.extXrgb:
    case JColorSpace.extRgba:
    case JColorSpace.extBgra:
    case JColorSpace.extAbgr:
    case JColorSpace.extArgb:
      if (cinfo.inputComponents !=
          rgbPixelSizeTable[cinfo.inColorSpace.index]) {
        errexit(cinfo, JMessageCode.jerrBadInColorspace);
      }
      break;

    case JColorSpace.yCbCr:
      if (cinfo.inputComponents != 3) {
        errexit(cinfo, JMessageCode.jerrBadInColorspace);
      }
      break;

    case JColorSpace.cmyk:
    case JColorSpace.yCck:
      if (cinfo.inputComponents != 4) {
        errexit(cinfo, JMessageCode.jerrBadInColorspace);
      }
      break;

    default: // JCS_UNKNOWN can be anything
      if (cinfo.inputComponents < 1) {
        errexit(cinfo, JMessageCode.jerrBadInColorspace);
      }
      break;
  }

  // Check num_components, set conversion method based on requested space.
  // NOTE: We do not allow any lossy color conversion algorithms in lossless
  // mode.
  switch (cinfo.jpegColorSpace) {
    case JColorSpace.grayscale:
      if (cinfo.master != null &&
          cinfo.master!.lossless &&
          cinfo.inColorSpace != cinfo.jpegColorSpace) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      if (cinfo.numComponents != 1) {
        errexit(cinfo, JMessageCode.jerrBadJColorspace);
      }
      if (cinfo.inColorSpace == JColorSpace.grayscale) {
        cconvert.colorConvert = grayscaleConvert;
      } else if (isExtRgb(cinfo.inColorSpace)) {
        cconvert.startPass = rgbYccStart;
        switch (cinfo.inColorSpace) {
          case JColorSpace.extRgb:
            cconvert.colorConvert = extrgbGrayConvert;
            break;
          case JColorSpace.extRgbx:
          case JColorSpace.extRgba:
            cconvert.colorConvert = extrgbxGrayConvert;
            break;
          case JColorSpace.extBgr:
            cconvert.colorConvert = extbgrGrayConvert;
            break;
          case JColorSpace.extBgrx:
          case JColorSpace.extBgra:
            cconvert.colorConvert = extbgrxGrayConvert;
            break;
          case JColorSpace.extXbgr:
          case JColorSpace.extAbgr:
            cconvert.colorConvert = extxbgrGrayConvert;
            break;
          case JColorSpace.extXrgb:
          case JColorSpace.extArgb:
            cconvert.colorConvert = extxrgbGrayConvert;
            break;
          default:
            cconvert.colorConvert = rgbGrayConvert;
        }
      } else if (cinfo.inColorSpace == JColorSpace.yCbCr) {
        cconvert.colorConvert = grayscaleConvert;
      } else {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      break;

    case JColorSpace.rgb:
      if (cinfo.master != null &&
          cinfo.master!.lossless &&
          !isExtRgb(cinfo.inColorSpace)) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      if (cinfo.numComponents != 3) {
        errexit(cinfo, JMessageCode.jerrBadJColorspace);
      }
      if (rgbRedOffset[cinfo.inColorSpace.index] == 0 &&
          rgbGreenOffset[cinfo.inColorSpace.index] == 1 &&
          rgbBlueOffset[cinfo.inColorSpace.index] == 2 &&
          rgbPixelSizeTable[cinfo.inColorSpace.index] == 3) {
        cconvert.colorConvert = nullConvert;
      } else if (isExtRgb(cinfo.inColorSpace)) {
        switch (cinfo.inColorSpace) {
          case JColorSpace.extRgb:
            cconvert.colorConvert = extrgbRgbConvert;
            break;
          case JColorSpace.extRgbx:
          case JColorSpace.extRgba:
            cconvert.colorConvert = extrgbxRgbConvert;
            break;
          case JColorSpace.extBgr:
            cconvert.colorConvert = extbgrRgbConvert;
            break;
          case JColorSpace.extBgrx:
          case JColorSpace.extBgra:
            cconvert.colorConvert = extbgrxRgbConvert;
            break;
          case JColorSpace.extXbgr:
          case JColorSpace.extAbgr:
            cconvert.colorConvert = extxbgrRgbConvert;
            break;
          case JColorSpace.extXrgb:
          case JColorSpace.extArgb:
            cconvert.colorConvert = extxrgbRgbConvert;
            break;
          default:
            cconvert.colorConvert = rgbRgbConvert;
        }
      } else {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      break;

    case JColorSpace.yCbCr:
      if (cinfo.master != null &&
          cinfo.master!.lossless &&
          cinfo.inColorSpace != cinfo.jpegColorSpace) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      if (cinfo.numComponents != 3) {
        errexit(cinfo, JMessageCode.jerrBadJColorspace);
      }
      if (isExtRgb(cinfo.inColorSpace)) {
        cconvert.startPass = rgbYccStart;
        switch (cinfo.inColorSpace) {
          case JColorSpace.extRgb:
            cconvert.colorConvert = extrgbYccConvert;
            break;
          case JColorSpace.extRgbx:
          case JColorSpace.extRgba:
            cconvert.colorConvert = extrgbxYccConvert;
            break;
          case JColorSpace.extBgr:
            cconvert.colorConvert = extbgrYccConvert;
            break;
          case JColorSpace.extBgrx:
          case JColorSpace.extBgra:
            cconvert.colorConvert = extbgrxYccConvert;
            break;
          case JColorSpace.extXbgr:
          case JColorSpace.extAbgr:
            cconvert.colorConvert = extxbgrYccConvert;
            break;
          case JColorSpace.extXrgb:
          case JColorSpace.extArgb:
            cconvert.colorConvert = extxrgbYccConvert;
            break;
          default:
            cconvert.colorConvert = rgbYccConvert;
        }
      } else if (cinfo.inColorSpace == JColorSpace.yCbCr) {
        cconvert.colorConvert = nullConvert;
      } else {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      break;

    case JColorSpace.cmyk:
      if (cinfo.master != null &&
          cinfo.master!.lossless &&
          cinfo.inColorSpace != cinfo.jpegColorSpace) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      if (cinfo.numComponents != 4) {
        errexit(cinfo, JMessageCode.jerrBadJColorspace);
      }
      if (cinfo.inColorSpace == JColorSpace.cmyk) {
        cconvert.colorConvert = nullConvert;
      } else {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      break;

    case JColorSpace.yCck:
      if (cinfo.master != null &&
          cinfo.master!.lossless &&
          cinfo.inColorSpace != cinfo.jpegColorSpace) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      if (cinfo.numComponents != 4) {
        errexit(cinfo, JMessageCode.jerrBadJColorspace);
      }
      if (cinfo.inColorSpace == JColorSpace.cmyk) {
        cconvert.startPass = rgbYccStart;
        cconvert.colorConvert = cmykYcckConvert;
      } else if (cinfo.inColorSpace == JColorSpace.yCck) {
        cconvert.colorConvert = nullConvert;
      } else {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      break;

    default: // allow null conversion of JCS_UNKNOWN
      if (cinfo.jpegColorSpace != cinfo.inColorSpace ||
          cinfo.numComponents != cinfo.inputComponents) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      cconvert.colorConvert = nullConvert;
      break;
  }
}
