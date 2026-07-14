/*
 * jdcolor.dart
 *
 * Dart port of jdcolor.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1997, Thomas G. Lane.
 * Modified 2011 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright 2009 Pierre Ossman <ossman@cendio.se> for Cendio AB
 * Copyright (C) 2009, 2011-2012, 2014-2015, 2022, 2024-2025, D. R. Commander.
 * Copyright (C) 2013, Linaro Limited.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains output colorspace conversion routines.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jutils.dart';

// ============================================================
// Fixed-point constants
// ============================================================

/// Speediest right-shift on some machines
const int dScaleBits = 16;

/// One half in fixed-point
int get dOneHalf => 1 << (dScaleBits - 1);

/// FIX(x) = round to nearest integer scaled by 2^16
int dFix(double x) => (x * (1 << dScaleBits) + 0.5).toInt();

// ============================================================
// RGB -> Y table offsets (for decompression rgb_gray_convert)
// ============================================================

// The G/B section offsets and total size are multiples of (maxSample + 1),
// so they depend on the data precision (jdcolor.c R_Y_OFF/G_Y_OFF/B_Y_OFF/
// TABLE_SIZE with _MAXJSAMPLE).
const int dRyOff = 0; // R => Y section
int dGyOff(JpegDecompress cinfo) => 1 * (cinfo.maxSample + 1); // G => Y
int dByOff(JpegDecompress cinfo) => 2 * (cinfo.maxSample + 1); // B => Y
int dTableSize(JpegDecompress cinfo) => 3 * (cinfo.maxSample + 1);

// ============================================================
// RGB565 packing macros
// ============================================================

int packShort565Le(int r, int g, int b) =>
    (((r << 8) & 0xF800) | ((g << 3) & 0x7E0) | (b >> 3)) & 0xFFFF;

int packShort565Be(int r, int g, int b) =>
    ((r & 0xF8) | (g >> 5) | ((g << 11) & 0xE000) | ((b << 5) & 0x1F00)) &
    0xFFFF;

int packTwoPixelsLe(int l, int r) => ((r << 16) | l) & 0xFFFFFFFF;
int packTwoPixelsBe(int l, int r) => ((l << 16) | r) & 0xFFFFFFFF;

int dither565R(int r, int dither) => r + (dither & 0xFF);
int dither565G(int g, int dither) => g + ((dither & 0xFF) >> 1);
int dither565B(int b, int dither) => b + (dither & 0xFF);

const int ditherMask = 0x3;
int ditherRotate(int x) =>
    (((x & 0xFF) << 24) | ((x >> 8) & 0x00FFFFFF)) & 0xFFFFFFFF;

const List<int> ditherMatrix = [0x0008020A, 0x0C040E06, 0x030B0109, 0x0F070D05];

/// Check if this platform is big-endian.
/// In Dart we're always platform-independent, so we treat as little-endian.
/// The output is written as 16-bit ints regardless of endianness.
bool isBigEndian() => false;

// ============================================================
// Private subobject
// ============================================================

/// Private color deconverter state (mirrors my_color_deconverter)
class _MyColorDeconverter extends JpegColorDeconverter {
  /// Table for Cr to R conversion
  List<int>? crRTab;

  /// Table for Cb to B conversion
  List<int>? cbBTab;

  /// Table for Cr to G conversion
  List<int>? crGTab;

  /// Table for Cb to G conversion
  List<int>? cbGTab;

  /// Table for RGB to Y conversion
  List<int>? rgbYTab;
}

/// Convenience accessor
_MyColorDeconverter _getDeconverter(JpegDecompress cinfo) =>
    cinfo.cconvert as _MyColorDeconverter;

// ============================================================
// YCbCr -> RGB conversion: most common case
// ============================================================

/// Initialize tables for YCC->RGB colorspace conversion.
void buildYccRgbTable(JpegDecompress cinfo) {
  final _MyColorDeconverter cconvert = _getDeconverter(cinfo);
  final int maxSample = cinfo.maxSample;
  final int centerSample = cinfo.centerSample;

  cconvert.crRTab = Int32List(maxSample + 1);
  cconvert.cbBTab = Int32List(maxSample + 1);
  cconvert.crGTab = Int32List(maxSample + 1);
  cconvert.cbGTab = Int32List(maxSample + 1);

  final List<int> crRTab = cconvert.crRTab!;
  final List<int> cbBTab = cconvert.cbBTab!;
  final List<int> crGTab = cconvert.crGTab!;
  final List<int> cbGTab = cconvert.cbGTab!;

  int x = -centerSample;
  for (int i = 0; i <= maxSample; i++, x++) {
    // i is the actual input pixel value, in the range 0.._MAXJSAMPLE
    // The Cb or Cr value we are thinking of is x = i - _CENTERJSAMPLE
    // Cr=>R value is nearest int to 1.40200 * x
    crRTab[i] = rightShift(dFix(1.40200) * x + dOneHalf, dScaleBits);
    // Cb=>B value is nearest int to 1.77200 * x
    cbBTab[i] = rightShift(dFix(1.77200) * x + dOneHalf, dScaleBits);
    // Cr=>G value is scaled-up -0.71414 * x
    crGTab[i] = (-dFix(0.71414)) * x;
    // Cb=>G value is scaled-up -0.34414 * x
    // We also add in ONE_HALF so that need not do it in inner loop
    cbGTab[i] = (-dFix(0.34414)) * x + dOneHalf;
  }
}

// ============================================================
// RGB -> Y conversion table (for decompression rgb_gray)
// ============================================================

/// Initialize for RGB->grayscale colorspace conversion.
void buildRgbYTable(JpegDecompress cinfo) {
  final _MyColorDeconverter cconvert = _getDeconverter(cinfo);

  final int maxSample = cinfo.maxSample;
  final int gyOff = dGyOff(cinfo);
  final int byOff = dByOff(cinfo);
  final Int32List rgbYTab = Int32List(dTableSize(cinfo));
  cconvert.rgbYTab = rgbYTab;

  for (int i = 0; i <= maxSample; i++) {
    rgbYTab[i + dRyOff] = dFix(0.29900) * i;
    rgbYTab[i + gyOff] = dFix(0.58700) * i;
    rgbYTab[i + byOff] = dFix(0.11400) * i + dOneHalf;
  }
}

// ============================================================
// YCbCr -> RGB conversion (generic, parameterized by pixel offsets)
// ============================================================

/// Convert YCbCr to extended-RGB output with arbitrary byte offsets.
/// [rOff], [gOff], [bOff] are the output byte offsets. [pixelSize] is the
/// output stride. If [alphaOff] >= 0, the alpha byte is set to maxSample.
void _yccRgbConvertGeneric(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
  int alphaOff,
) {
  final _MyColorDeconverter cconvert = _getDeconverter(cinfo);
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final int maxSample = cinfo.moduleMaxSample; // alpha fill (C module const)
  final List<int> crRTab = cconvert.crRTab!;
  final List<int> cbBTab = cconvert.cbBTab!;
  final List<int> crGTab = cconvert.crGTab!;
  final List<int> cbGTab = cconvert.cbGTab!;
  final int numCols = cinfo.outputWidth;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr0 = inputBuf[0][inputRow];
    final JSampRow inptr1 = inputBuf[1][inputRow];
    final JSampRow inptr2 = inputBuf[2][inputRow];
    inputRow++;
    final JSampRow outptr = outputBuf[row];
    int op = 0;
    for (int col = 0; col < numCols; col++) {
      final int y = inptr0[col];
      final int cb = inptr1[col];
      final int cr = inptr2[col];
      // Range-limiting is essential due to noise introduced by DCT losses.
      outptr[op + rOff] = rangeLimit[y + crRTab[cr] + rangeLimitBase];
      outptr[op + gOff] =
          rangeLimit[y +
              rightShift(cbGTab[cb] + crGTab[cr], dScaleBits) +
              rangeLimitBase];
      outptr[op + bOff] = rangeLimit[y + cbBTab[cb] + rangeLimitBase];
      if (alphaOff >= 0) {
        outptr[op + alphaOff] = maxSample;
      }
      op += pixelSize;
    }
  }
}

// ============================================================
// Grayscale to RGB conversion (generic, parameterized by pixel offsets)
// ============================================================

void _grayRgbConvertGeneric(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
  int alphaOff,
) {
  final int numCols = cinfo.outputWidth;
  final int maxSample = cinfo.moduleMaxSample; // alpha fill (C module const)

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[0][inputRow++];
    final JSampRow outptr = outputBuf[row];
    int op = 0;
    for (int col = 0; col < numCols; col++) {
      final int val = inptr[col];
      outptr[op + rOff] = val;
      outptr[op + gOff] = val;
      outptr[op + bOff] = val;
      if (alphaOff >= 0) {
        outptr[op + alphaOff] = maxSample;
      }
      op += pixelSize;
    }
  }
}

// ============================================================
// RGB to extended-RGB conversion (generic, parameterized by pixel offsets)
// ============================================================

void _rgbRgbConvertGeneric(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
  int alphaOff,
) {
  final int numCols = cinfo.outputWidth;
  final int maxSample = cinfo.moduleMaxSample; // alpha fill (C module const)

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr0 = inputBuf[0][inputRow];
    final JSampRow inptr1 = inputBuf[1][inputRow];
    final JSampRow inptr2 = inputBuf[2][inputRow];
    inputRow++;
    final JSampRow outptr = outputBuf[row];
    int op = 0;
    for (int col = 0; col < numCols; col++) {
      outptr[op + rOff] = inptr0[col];
      outptr[op + gOff] = inptr1[col];
      outptr[op + bOff] = inptr2[col];
      if (alphaOff >= 0) {
        outptr[op + alphaOff] = maxSample;
      }
      op += pixelSize;
    }
  }
}

// ============================================================
// Per-colorspace wrapper functions for YCbCr -> RGB
// ============================================================

void yccExtrgbConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _yccRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extRgbRed,
  extRgbGreen,
  extRgbBlue,
  extRgbPixelSize,
  -1,
);

void yccExtrgbxConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _yccRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extRgbxRed,
  extRgbxGreen,
  extRgbxBlue,
  extRgbxPixelSize,
  3,
);

void yccExtbgrConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _yccRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extBgrRed,
  extBgrGreen,
  extBgrBlue,
  extBgrPixelSize,
  -1,
);

void yccExtbgrxConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _yccRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extBgrxRed,
  extBgrxGreen,
  extBgrxBlue,
  extBgrxPixelSize,
  3,
);

void yccExtxbgrConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _yccRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extXbgrRed,
  extXbgrGreen,
  extXbgrBlue,
  extXbgrPixelSize,
  0,
);

void yccExtxrgbConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _yccRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extXrgbRed,
  extXrgbGreen,
  extXrgbBlue,
  extXrgbPixelSize,
  0,
);

/// Specialized plain-RGB converter (the overwhelmingly common case).
/// Mirrors the C library, which compiles a dedicated loop per pixel format
/// from jdcolext.c; constant offsets let the compiler generate a tight loop.
void yccRgbConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  final _MyColorDeconverter cconvert = _getDeconverter(cinfo);
  // Monomorphize the hot loop: decoded rows are Uint16List (jmemmgr) and
  // the tables are Int32List.  The output row is the caller's buffer, so
  // it gets a typed fast path per common runtime type.
  final Int32List rangeLimit = cinfo.sampleRangeLimit! as Int32List;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final Int32List crRTab = cconvert.crRTab! as Int32List;
  final Int32List cbBTab = cconvert.cbBTab! as Int32List;
  final Int32List crGTab = cconvert.crGTab! as Int32List;
  final Int32List cbGTab = cconvert.cbGTab! as Int32List;
  final int numCols = cinfo.outputWidth;

  for (int row = 0; row < numRows; row++) {
    final Uint16List inptr0 = inputBuf[0][inputRow] as Uint16List;
    final Uint16List inptr1 = inputBuf[1][inputRow] as Uint16List;
    final Uint16List inptr2 = inputBuf[2][inputRow] as Uint16List;
    inputRow++;
    final JSampRow outptr = outputBuf[row];
    int op = 0;
    if (outptr is Uint8List) {
      for (int col = 0; col < numCols; col++) {
        final int y = inptr0[col];
        final int cb = inptr1[col];
        final int cr = inptr2[col];
        // Range-limiting is essential due to noise introduced by DCT losses.
        outptr[op] = rangeLimit[y + crRTab[cr] + rangeLimitBase];
        outptr[op + 1] =
            rangeLimit[y +
                ((cbGTab[cb] + crGTab[cr]) >> dScaleBits) +
                rangeLimitBase];
        outptr[op + 2] = rangeLimit[y + cbBTab[cb] + rangeLimitBase];
        op += 3;
      }
    } else if (outptr is Uint16List) {
      for (int col = 0; col < numCols; col++) {
        final int y = inptr0[col];
        final int cb = inptr1[col];
        final int cr = inptr2[col];
        outptr[op] = rangeLimit[y + crRTab[cr] + rangeLimitBase];
        outptr[op + 1] =
            rangeLimit[y +
                ((cbGTab[cb] + crGTab[cr]) >> dScaleBits) +
                rangeLimitBase];
        outptr[op + 2] = rangeLimit[y + cbBTab[cb] + rangeLimitBase];
        op += 3;
      }
    } else {
      for (int col = 0; col < numCols; col++) {
        final int y = inptr0[col];
        final int cb = inptr1[col];
        final int cr = inptr2[col];
        outptr[op] = rangeLimit[y + crRTab[cr] + rangeLimitBase];
        outptr[op + 1] =
            rangeLimit[y +
                ((cbGTab[cb] + crGTab[cr]) >> dScaleBits) +
                rangeLimitBase];
        outptr[op + 2] = rangeLimit[y + cbBTab[cb] + rangeLimitBase];
        op += 3;
      }
    }
  }
}

// ============================================================
// Per-colorspace wrapper functions for grayscale -> RGB
// ============================================================

void grayExtrgbConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _grayRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extRgbRed,
  extRgbGreen,
  extRgbBlue,
  extRgbPixelSize,
  -1,
);

void grayExtrgbxConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _grayRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extRgbxRed,
  extRgbxGreen,
  extRgbxBlue,
  extRgbxPixelSize,
  3,
);

void grayExtbgrConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _grayRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extBgrRed,
  extBgrGreen,
  extBgrBlue,
  extBgrPixelSize,
  -1,
);

void grayExtbgrxConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _grayRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extBgrxRed,
  extBgrxGreen,
  extBgrxBlue,
  extBgrxPixelSize,
  3,
);

void grayExtxbgrConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _grayRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extXbgrRed,
  extXbgrGreen,
  extXbgrBlue,
  extXbgrPixelSize,
  0,
);

void grayExtxrgbConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _grayRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extXrgbRed,
  extXrgbGreen,
  extXrgbBlue,
  extXrgbPixelSize,
  0,
);

void grayRgbConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _grayRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  rgbRed,
  rgbGreen,
  rgbBlue,
  rgbPixelSize,
  -1,
);

// ============================================================
// Per-colorspace wrapper functions for RGB -> extended RGB
// ============================================================

void rgbExtrgbConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extRgbRed,
  extRgbGreen,
  extRgbBlue,
  extRgbPixelSize,
  -1,
);

void rgbExtrgbxConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extRgbxRed,
  extRgbxGreen,
  extRgbxBlue,
  extRgbxPixelSize,
  3,
);

void rgbExtbgrConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extBgrRed,
  extBgrGreen,
  extBgrBlue,
  extBgrPixelSize,
  -1,
);

void rgbExtbgrxConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extBgrxRed,
  extBgrxGreen,
  extBgrxBlue,
  extBgrxPixelSize,
  3,
);

void rgbExtxbgrConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extXbgrRed,
  extXbgrGreen,
  extXbgrBlue,
  extXbgrPixelSize,
  0,
);

void rgbExtxrgbConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  extXrgbRed,
  extXrgbGreen,
  extXrgbBlue,
  extXrgbPixelSize,
  0,
);

void rgbRgbConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) => _rgbRgbConvertGeneric(
  cinfo,
  inputBuf,
  inputRow,
  outputBuf,
  numRows,
  rgbRed,
  rgbGreen,
  rgbBlue,
  rgbPixelSize,
  -1,
);

// ============================================================
// RGB -> grayscale conversion (decompression side)
// ============================================================

/// Convert RGB to grayscale.
void rgbGrayConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  final _MyColorDeconverter cconvert = _getDeconverter(cinfo);
  final List<int> ctab = cconvert.rgbYTab!;
  final int numCols = cinfo.outputWidth;
  final int gyOff = dGyOff(cinfo);
  final int byOff = dByOff(cinfo);

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr0 = inputBuf[0][inputRow];
    final JSampRow inptr1 = inputBuf[1][inputRow];
    final JSampRow inptr2 = inputBuf[2][inputRow];
    inputRow++;
    final JSampRow outptr = outputBuf[row];
    for (int col = 0; col < numCols; col++) {
      final int r = inptr0[col];
      final int g = inptr1[col];
      final int b = inptr2[col];
      // Y
      outptr[col] =
          (ctab[r + dRyOff] + ctab[g + gyOff] + ctab[b + byOff]) >> dScaleBits;
    }
  }
}

// ============================================================
// Null conversion (separate-planes to interleaved, no color change)
// ============================================================

/// Color conversion for no colorspace change: just copy the data,
/// converting from separate-planes to interleaved representation.
void nullConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  final int numComponents = cinfo.numComponents;
  final int numCols = cinfo.outputWidth;

  if (numComponents == 3) {
    for (int row = 0; row < numRows; row++) {
      final Uint16List inptr0 = inputBuf[0][inputRow] as Uint16List;
      final Uint16List inptr1 = inputBuf[1][inputRow] as Uint16List;
      final Uint16List inptr2 = inputBuf[2][inputRow] as Uint16List;
      inputRow++;
      final JSampRow outptr = outputBuf[row];
      int op = 0;
      if (outptr is Uint8List) {
        for (int col = 0; col < numCols; col++) {
          outptr[op++] = inptr0[col];
          outptr[op++] = inptr1[col];
          outptr[op++] = inptr2[col];
        }
      } else {
        for (int col = 0; col < numCols; col++) {
          outptr[op++] = inptr0[col];
          outptr[op++] = inptr1[col];
          outptr[op++] = inptr2[col];
        }
      }
    }
  } else if (numComponents == 4) {
    for (int row = 0; row < numRows; row++) {
      final JSampRow inptr0 = inputBuf[0][inputRow];
      final JSampRow inptr1 = inputBuf[1][inputRow];
      final JSampRow inptr2 = inputBuf[2][inputRow];
      final JSampRow inptr3 = inputBuf[3][inputRow];
      inputRow++;
      final JSampRow outptr = outputBuf[row];
      int op = 0;
      for (int col = 0; col < numCols; col++) {
        outptr[op++] = inptr0[col];
        outptr[op++] = inptr1[col];
        outptr[op++] = inptr2[col];
        outptr[op++] = inptr3[col];
      }
    }
  } else {
    for (int row = 0; row < numRows; row++) {
      for (int ci = 0; ci < numComponents; ci++) {
        final JSampRow inptr = inputBuf[ci][inputRow];
        final JSampRow outptr = outputBuf[row];
        int op = ci;
        for (int col = 0; col < numCols; col++) {
          outptr[op] = inptr[col];
          op += numComponents;
        }
      }
      inputRow++;
    }
  }
}

// ============================================================
// Grayscale conversion (decompression, just copy Y)
// ============================================================

/// Color conversion for grayscale: just copy the data.
/// This also works for YCbCr -> grayscale conversion, in which
/// we just copy the Y (luminance) component and ignore chrominance.
void grayscaleConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  jcopySampleRows(
    inputBuf[0],
    inputRow,
    outputBuf,
    0,
    numRows,
    cinfo.outputWidth,
  );
}

// ============================================================
// YCCK -> CMYK conversion
// ============================================================

/// Adobe-style YCCK->CMYK conversion.
/// We convert YCbCr to R=1-C, G=1-M, and B=1-Y using the same
/// conversion as above, while passing K (black) unchanged.
/// We assume buildYccRgbTable has been called.
void ycckCmykConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  final _MyColorDeconverter cconvert = _getDeconverter(cinfo);
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final int maxSample = cinfo.maxSample;
  final List<int> crRTab = cconvert.crRTab!;
  final List<int> cbBTab = cconvert.cbBTab!;
  final List<int> crGTab = cconvert.crGTab!;
  final List<int> cbGTab = cconvert.cbGTab!;
  final int numCols = cinfo.outputWidth;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr0 = inputBuf[0][inputRow];
    final JSampRow inptr1 = inputBuf[1][inputRow];
    final JSampRow inptr2 = inputBuf[2][inputRow];
    final JSampRow inptr3 = inputBuf[3][inputRow];
    inputRow++;
    final JSampRow outptr = outputBuf[row];
    int op = 0;
    for (int col = 0; col < numCols; col++) {
      final int y = inptr0[col];
      final int cb = inptr1[col];
      final int cr = inptr2[col];
      // Range-limiting is essential due to noise introduced by DCT losses.
      outptr[op + 0] =
          rangeLimit[maxSample - (y + crRTab[cr]) + rangeLimitBase]; // red
      outptr[op + 1] =
          rangeLimit[maxSample -
              (y + // green
                  rightShift(cbGTab[cb] + crGTab[cr], dScaleBits)) +
              rangeLimitBase];
      outptr[op + 2] =
          rangeLimit[maxSample - (y + cbBTab[cb]) + rangeLimitBase]; // blue
      // K passes through unchanged
      outptr[op + 3] = inptr3[col];
      op += 4;
    }
  }
}

// ============================================================
// RGB565 conversion
// ============================================================

/// YCbCr -> RGB565 conversion (no dithering)
void _yccRgb565ConvertInternal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
  int Function(int, int, int) packShort565,
) {
  final _MyColorDeconverter cconvert = _getDeconverter(cinfo);
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final List<int> crRTab = cconvert.crRTab!;
  final List<int> cbBTab = cconvert.cbBTab!;
  final List<int> crGTab = cconvert.crGTab!;
  final List<int> cbGTab = cconvert.cbGTab!;
  final int numCols = cinfo.outputWidth;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr0 = inputBuf[0][inputRow];
    final JSampRow inptr1 = inputBuf[1][inputRow];
    final JSampRow inptr2 = inputBuf[2][inputRow];
    inputRow++;
    final JSampRow outptr = outputBuf[row];
    int col = 0;
    int op = 0;
    // Process pairs of pixels (each output is 2 bytes)
    final int pairs = numCols ~/ 2;
    for (int p = 0; p < pairs; p++) {
      int y = inptr0[col];
      int cb = inptr1[col];
      int cr = inptr2[col];
      col++;
      int r = rangeLimit[y + crRTab[cr] + rangeLimitBase];
      int g =
          rangeLimit[y +
              rightShift(cbGTab[cb] + crGTab[cr], dScaleBits) +
              rangeLimitBase];
      int b = rangeLimit[y + cbBTab[cb] + rangeLimitBase];
      int rgb = packShort565(r, g, b);

      y = inptr0[col];
      cb = inptr1[col];
      cr = inptr2[col];
      col++;
      r = rangeLimit[y + crRTab[cr] + rangeLimitBase];
      g =
          rangeLimit[y +
              rightShift(cbGTab[cb] + crGTab[cr], dScaleBits) +
              rangeLimitBase];
      b = rangeLimit[y + cbBTab[cb] + rangeLimitBase];
      int rgb2 = packShort565(r, g, b);

      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
      outptr[op++] = rgb2 & 0xFF;
      outptr[op++] = (rgb2 >> 8) & 0xFF;
    }
    // Handle odd pixel
    if ((numCols & 1) != 0) {
      final int y = inptr0[col];
      final int cb = inptr1[col];
      final int cr = inptr2[col];
      final int r = rangeLimit[y + crRTab[cr] + rangeLimitBase];
      final int g =
          rangeLimit[y +
              rightShift(cbGTab[cb] + crGTab[cr], dScaleBits) +
              rangeLimitBase];
      final int b = rangeLimit[y + cbBTab[cb] + rangeLimitBase];
      final int rgb = packShort565(r, g, b);
      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
    }
  }
}

/// YCbCr -> RGB565 conversion with ordered dithering
void _yccRgb565DConvertInternal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
  int Function(int, int, int) packShort565,
) {
  final _MyColorDeconverter cconvert = _getDeconverter(cinfo);
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final List<int> crRTab = cconvert.crRTab!;
  final List<int> cbBTab = cconvert.cbBTab!;
  final List<int> crGTab = cconvert.crGTab!;
  final List<int> cbGTab = cconvert.cbGTab!;
  final int numCols = cinfo.outputWidth;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  int d0 = ditherMatrix[cinfo.outputScanline & ditherMask];

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr0 = inputBuf[0][inputRow];
    final JSampRow inptr1 = inputBuf[1][inputRow];
    final JSampRow inptr2 = inputBuf[2][inputRow];
    inputRow++;
    final JSampRow outptr = outputBuf[row];
    int col = 0;
    int op = 0;
    final int pairs = numCols ~/ 2;
    for (int p = 0; p < pairs; p++) {
      int y = inptr0[col];
      int cb = inptr1[col];
      int cr = inptr2[col];
      col++;
      int r = rangeLimit[dither565R(y + crRTab[cr], d0) + rangeLimitBase];
      int g =
          rangeLimit[dither565G(
                y + rightShift(cbGTab[cb] + crGTab[cr], dScaleBits),
                d0,
              ) +
              rangeLimitBase];
      int b = rangeLimit[dither565B(y + cbBTab[cb], d0) + rangeLimitBase];
      d0 = ditherRotate(d0);
      int rgb = packShort565(r, g, b);

      y = inptr0[col];
      cb = inptr1[col];
      cr = inptr2[col];
      col++;
      r = rangeLimit[dither565R(y + crRTab[cr], d0) + rangeLimitBase];
      g =
          rangeLimit[dither565G(
                y + rightShift(cbGTab[cb] + crGTab[cr], dScaleBits),
                d0,
              ) +
              rangeLimitBase];
      b = rangeLimit[dither565B(y + cbBTab[cb], d0) + rangeLimitBase];
      d0 = ditherRotate(d0);
      int rgb2 = packShort565(r, g, b);

      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
      outptr[op++] = rgb2 & 0xFF;
      outptr[op++] = (rgb2 >> 8) & 0xFF;
    }
    if ((numCols & 1) != 0) {
      final int y = inptr0[col];
      final int cb = inptr1[col];
      final int cr = inptr2[col];
      final int r = rangeLimit[dither565R(y + crRTab[cr], d0) + rangeLimitBase];
      final int g =
          rangeLimit[dither565G(
                y + rightShift(cbGTab[cb] + crGTab[cr], dScaleBits),
                d0,
              ) +
              rangeLimitBase];
      final int b = rangeLimit[dither565B(y + cbBTab[cb], d0) + rangeLimitBase];
      final int rgb = packShort565(r, g, b);
      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
    }
  }
}

/// RGB -> RGB565 conversion (no dithering)
void _rgbRgb565ConvertInternal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
  int Function(int, int, int) packShort565,
) {
  final int numCols = cinfo.outputWidth;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr0 = inputBuf[0][inputRow];
    final JSampRow inptr1 = inputBuf[1][inputRow];
    final JSampRow inptr2 = inputBuf[2][inputRow];
    inputRow++;
    final JSampRow outptr = outputBuf[row];
    int col = 0;
    int op = 0;
    final int pairs = numCols ~/ 2;
    for (int p = 0; p < pairs; p++) {
      int r = inptr0[col];
      int g = inptr1[col];
      int b = inptr2[col];
      col++;
      int rgb = packShort565(r, g, b);

      r = inptr0[col];
      g = inptr1[col];
      b = inptr2[col];
      col++;
      int rgb2 = packShort565(r, g, b);

      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
      outptr[op++] = rgb2 & 0xFF;
      outptr[op++] = (rgb2 >> 8) & 0xFF;
    }
    if ((numCols & 1) != 0) {
      final int r = inptr0[col];
      final int g = inptr1[col];
      final int b = inptr2[col];
      final int rgb = packShort565(r, g, b);
      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
    }
  }
}

/// RGB -> RGB565 conversion with ordered dithering
void _rgbRgb565DConvertInternal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
  int Function(int, int, int) packShort565,
) {
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final int numCols = cinfo.outputWidth;
  int d0 = ditherMatrix[cinfo.outputScanline & ditherMask];

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr0 = inputBuf[0][inputRow];
    final JSampRow inptr1 = inputBuf[1][inputRow];
    final JSampRow inptr2 = inputBuf[2][inputRow];
    inputRow++;
    final JSampRow outptr = outputBuf[row];
    int col = 0;
    int op = 0;
    final int pairs = numCols ~/ 2;
    for (int p = 0; p < pairs; p++) {
      int r = rangeLimit[dither565R(inptr0[col], d0) + rangeLimitBase];
      int g = rangeLimit[dither565G(inptr1[col], d0) + rangeLimitBase];
      int b = rangeLimit[dither565B(inptr2[col], d0) + rangeLimitBase];
      col++;
      d0 = ditherRotate(d0);
      int rgb = packShort565(r, g, b);

      r = rangeLimit[dither565R(inptr0[col], d0) + rangeLimitBase];
      g = rangeLimit[dither565G(inptr1[col], d0) + rangeLimitBase];
      b = rangeLimit[dither565B(inptr2[col], d0) + rangeLimitBase];
      col++;
      d0 = ditherRotate(d0);
      int rgb2 = packShort565(r, g, b);

      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
      outptr[op++] = rgb2 & 0xFF;
      outptr[op++] = (rgb2 >> 8) & 0xFF;
    }
    if ((numCols & 1) != 0) {
      final int r = rangeLimit[dither565R(inptr0[col], d0) + rangeLimitBase];
      final int g = rangeLimit[dither565G(inptr1[col], d0) + rangeLimitBase];
      final int b = rangeLimit[dither565B(inptr2[col], d0) + rangeLimitBase];
      final int rgb = packShort565(r, g, b);
      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
    }
  }
}

/// Grayscale -> RGB565 conversion (no dithering)
void _grayRgb565ConvertInternal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
  int Function(int, int, int) packShort565,
) {
  final int numCols = cinfo.outputWidth;

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[0][inputRow++];
    final JSampRow outptr = outputBuf[row];
    int col = 0;
    int op = 0;
    final int pairs = numCols ~/ 2;
    for (int p = 0; p < pairs; p++) {
      int g = inptr[col++];
      int rgb = packShort565(g, g, g);
      g = inptr[col++];
      int rgb2 = packShort565(g, g, g);
      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
      outptr[op++] = rgb2 & 0xFF;
      outptr[op++] = (rgb2 >> 8) & 0xFF;
    }
    if ((numCols & 1) != 0) {
      final int g = inptr[col];
      final int rgb = packShort565(g, g, g);
      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
    }
  }
}

/// Grayscale -> RGB565 conversion with ordered dithering
void _grayRgb565DConvertInternal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
  int Function(int, int, int) packShort565,
) {
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final int numCols = cinfo.outputWidth;
  int d0 = ditherMatrix[cinfo.outputScanline & ditherMask];

  for (int row = 0; row < numRows; row++) {
    final JSampRow inptr = inputBuf[0][inputRow++];
    final JSampRow outptr = outputBuf[row];
    int col = 0;
    int op = 0;
    final int pairs = numCols ~/ 2;
    for (int p = 0; p < pairs; p++) {
      int g = rangeLimit[dither565R(inptr[col++], d0) + rangeLimitBase];
      int rgb = packShort565(g, g, g);
      d0 = ditherRotate(d0);
      g = rangeLimit[dither565R(inptr[col++], d0) + rangeLimitBase];
      int rgb2 = packShort565(g, g, g);
      d0 = ditherRotate(d0);
      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
      outptr[op++] = rgb2 & 0xFF;
      outptr[op++] = (rgb2 >> 8) & 0xFF;
    }
    if ((numCols & 1) != 0) {
      final int g = rangeLimit[dither565R(inptr[col], d0) + rangeLimitBase];
      final int rgb = packShort565(g, g, g);
      outptr[op++] = rgb & 0xFF;
      outptr[op++] = (rgb >> 8) & 0xFF;
    }
  }
}

// ============================================================
// RGB565 dispatch functions
// ============================================================

void yccRgb565Convert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  if (isBigEndian()) {
    _yccRgb565ConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Be,
    );
  } else {
    _yccRgb565ConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Le,
    );
  }
}

void yccRgb565DConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  if (isBigEndian()) {
    _yccRgb565DConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Be,
    );
  } else {
    _yccRgb565DConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Le,
    );
  }
}

void rgbRgb565Convert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  if (isBigEndian()) {
    _rgbRgb565ConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Be,
    );
  } else {
    _rgbRgb565ConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Le,
    );
  }
}

void rgbRgb565DConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  if (isBigEndian()) {
    _rgbRgb565DConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Be,
    );
  } else {
    _rgbRgb565DConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Le,
    );
  }
}

void grayRgb565Convert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  if (isBigEndian()) {
    _grayRgb565ConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Be,
    );
  } else {
    _grayRgb565ConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Le,
    );
  }
}

void grayRgb565DConvert(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inputRow,
  JSampArray outputBuf,
  int numRows,
) {
  if (isBigEndian()) {
    _grayRgb565DConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Be,
    );
  } else {
    _grayRgb565DConvertInternal(
      cinfo,
      inputBuf,
      inputRow,
      outputBuf,
      numRows,
      packShort565Le,
    );
  }
}

// ============================================================
// Empty start_pass method
// ============================================================

/// Empty method for start_pass.
void startPassDcolor(JpegDecompress cinfo) {
  // no work needed
}

// ============================================================
// Module initialization routine for output colorspace conversion
// ============================================================

/// Initialize the color deconverter for a decompression run.
/// Mirrors _jinit_color_deconverter() in jdcolor.c.
void jinitColorDeconverter(JpegDecompress cinfo) {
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

  final _MyColorDeconverter cconvert = _MyColorDeconverter();
  cinfo.cconvert = cconvert;
  cconvert.startPass = startPassDcolor;

  // Make sure num_components agrees with jpeg_color_space
  switch (cinfo.jpegColorSpace) {
    case JColorSpace.grayscale:
      if (cinfo.numComponents != 1) {
        errexit(cinfo, JMessageCode.jerrBadJColorspace);
      }
      break;

    case JColorSpace.rgb:
    case JColorSpace.yCbCr:
      if (cinfo.numComponents != 3) {
        errexit(cinfo, JMessageCode.jerrBadJColorspace);
      }
      break;

    case JColorSpace.cmyk:
    case JColorSpace.yCck:
      if (cinfo.numComponents != 4) {
        errexit(cinfo, JMessageCode.jerrBadJColorspace);
      }
      break;

    default: // JCS_UNKNOWN can be anything
      if (cinfo.numComponents < 1) {
        errexit(cinfo, JMessageCode.jerrBadJColorspace);
      }
      break;
  }

  // Set out_color_components and conversion method based on requested space.
  // Also clear the component_needed flags for any unused components,
  // so that earlier pipeline stages can avoid useless computation.
  // NOTE: We do not allow any lossy color conversion algorithms in lossless
  // mode.

  switch (cinfo.outColorSpace) {
    case JColorSpace.grayscale:
      if (cinfo.master != null &&
          cinfo.master!.lossless &&
          cinfo.jpegColorSpace != cinfo.outColorSpace) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      cinfo.outColorComponents = 1;
      if (cinfo.jpegColorSpace == JColorSpace.grayscale ||
          cinfo.jpegColorSpace == JColorSpace.yCbCr) {
        cconvert.colorConvert = grayscaleConvert;
        // For color->grayscale conversion, only the Y (0) component is needed
        for (int ci = 1; ci < cinfo.numComponents; ci++) {
          cinfo.compInfo[ci].componentNeeded = false;
        }
      } else if (cinfo.jpegColorSpace == JColorSpace.rgb) {
        cconvert.colorConvert = rgbGrayConvert;
        buildRgbYTable(cinfo);
      } else {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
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
      if (cinfo.master != null &&
          cinfo.master!.lossless &&
          cinfo.jpegColorSpace != JColorSpace.rgb) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      cinfo.outColorComponents = rgbPixelSizeTable[cinfo.outColorSpace.index];
      if (cinfo.jpegColorSpace == JColorSpace.yCbCr) {
        switch (cinfo.outColorSpace) {
          case JColorSpace.extRgb:
            cconvert.colorConvert = yccExtrgbConvert;
            break;
          case JColorSpace.extRgbx:
          case JColorSpace.extRgba:
            cconvert.colorConvert = yccExtrgbxConvert;
            break;
          case JColorSpace.extBgr:
            cconvert.colorConvert = yccExtbgrConvert;
            break;
          case JColorSpace.extBgrx:
          case JColorSpace.extBgra:
            cconvert.colorConvert = yccExtbgrxConvert;
            break;
          case JColorSpace.extXbgr:
          case JColorSpace.extAbgr:
            cconvert.colorConvert = yccExtxbgrConvert;
            break;
          case JColorSpace.extXrgb:
          case JColorSpace.extArgb:
            cconvert.colorConvert = yccExtxrgbConvert;
            break;
          default:
            cconvert.colorConvert = yccRgbConvert;
        }
        buildYccRgbTable(cinfo);
      } else if (cinfo.jpegColorSpace == JColorSpace.grayscale) {
        switch (cinfo.outColorSpace) {
          case JColorSpace.extRgb:
            cconvert.colorConvert = grayExtrgbConvert;
            break;
          case JColorSpace.extRgbx:
          case JColorSpace.extRgba:
            cconvert.colorConvert = grayExtrgbxConvert;
            break;
          case JColorSpace.extBgr:
            cconvert.colorConvert = grayExtbgrConvert;
            break;
          case JColorSpace.extBgrx:
          case JColorSpace.extBgra:
            cconvert.colorConvert = grayExtbgrxConvert;
            break;
          case JColorSpace.extXbgr:
          case JColorSpace.extAbgr:
            cconvert.colorConvert = grayExtxbgrConvert;
            break;
          case JColorSpace.extXrgb:
          case JColorSpace.extArgb:
            cconvert.colorConvert = grayExtxrgbConvert;
            break;
          default:
            cconvert.colorConvert = grayRgbConvert;
        }
      } else if (cinfo.jpegColorSpace == JColorSpace.rgb) {
        if (rgbRedOffset[cinfo.outColorSpace.index] == 0 &&
            rgbGreenOffset[cinfo.outColorSpace.index] == 1 &&
            rgbBlueOffset[cinfo.outColorSpace.index] == 2 &&
            rgbPixelSizeTable[cinfo.outColorSpace.index] == 3) {
          cconvert.colorConvert = nullConvert;
        } else {
          switch (cinfo.outColorSpace) {
            case JColorSpace.extRgb:
              cconvert.colorConvert = rgbExtrgbConvert;
              break;
            case JColorSpace.extRgbx:
            case JColorSpace.extRgba:
              cconvert.colorConvert = rgbExtrgbxConvert;
              break;
            case JColorSpace.extBgr:
              cconvert.colorConvert = rgbExtbgrConvert;
              break;
            case JColorSpace.extBgrx:
            case JColorSpace.extBgra:
              cconvert.colorConvert = rgbExtbgrxConvert;
              break;
            case JColorSpace.extXbgr:
            case JColorSpace.extAbgr:
              cconvert.colorConvert = rgbExtxbgrConvert;
              break;
            case JColorSpace.extXrgb:
            case JColorSpace.extArgb:
              cconvert.colorConvert = rgbExtxrgbConvert;
              break;
            default:
              cconvert.colorConvert = rgbRgbConvert;
          }
        }
      } else {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      break;

    case JColorSpace.rgb565:
      if (cinfo.master != null && cinfo.master!.lossless) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      cinfo.outColorComponents = 3;
      if (cinfo.ditherMode == JDitherMode.none) {
        if (cinfo.jpegColorSpace == JColorSpace.yCbCr) {
          cconvert.colorConvert = yccRgb565Convert;
          buildYccRgbTable(cinfo);
        } else if (cinfo.jpegColorSpace == JColorSpace.grayscale) {
          cconvert.colorConvert = grayRgb565Convert;
        } else if (cinfo.jpegColorSpace == JColorSpace.rgb) {
          cconvert.colorConvert = rgbRgb565Convert;
        } else {
          errexit(cinfo, JMessageCode.jerrConversionNotimpl);
        }
      } else {
        // only ordered dithering is supported
        if (cinfo.jpegColorSpace == JColorSpace.yCbCr) {
          cconvert.colorConvert = yccRgb565DConvert;
          buildYccRgbTable(cinfo);
        } else if (cinfo.jpegColorSpace == JColorSpace.grayscale) {
          cconvert.colorConvert = grayRgb565DConvert;
        } else if (cinfo.jpegColorSpace == JColorSpace.rgb) {
          cconvert.colorConvert = rgbRgb565DConvert;
        } else {
          errexit(cinfo, JMessageCode.jerrConversionNotimpl);
        }
      }
      break;

    case JColorSpace.cmyk:
      if (cinfo.master != null &&
          cinfo.master!.lossless &&
          cinfo.jpegColorSpace != cinfo.outColorSpace) {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      cinfo.outColorComponents = 4;
      if (cinfo.jpegColorSpace == JColorSpace.yCck) {
        cconvert.colorConvert = ycckCmykConvert;
        buildYccRgbTable(cinfo);
      } else if (cinfo.jpegColorSpace == JColorSpace.cmyk) {
        cconvert.colorConvert = nullConvert;
      } else {
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      break;

    default:
      // Permit null conversion to same output space
      if (cinfo.outColorSpace == cinfo.jpegColorSpace) {
        cinfo.outColorComponents = cinfo.numComponents;
        cconvert.colorConvert = nullConvert;
      } else {
        // unsupported non-null conversion
        errexit(cinfo, JMessageCode.jerrConversionNotimpl);
      }
      break;
  }

  if (cinfo.quantizeColors) {
    cinfo.outputComponents = 1; // single colormapped output component
  } else {
    cinfo.outputComponents = cinfo.outColorComponents;
  }
}
