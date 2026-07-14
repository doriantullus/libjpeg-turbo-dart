/*
 * jdmerge.dart
 *
 * Dart port of jdmerge.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright 2009 Pierre Ossman <ossman@cendio.se> for Cendio AB
 * Copyright (C) 2009, 2011, 2014-2015, 2020, 2022, 2025, D. R. Commander.
 * Copyright (C) 2013, Linaro Limited.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains code for merged upsampling/color conversion.
 *
 * This file combines functions from jdsample.c and jdcolor.c;
 * read those files first to understand what's going on.
 *
 * When the chroma components are to be upsampled by simple replication
 * (ie, box filtering), we can save some work in color conversion by
 * calculating all the output pixels corresponding to a pair of chroma
 * samples at one time.  In the conversion equations
 *      R = Y           + K1 * Cr
 *      G = Y + K2 * Cb + K3 * Cr
 *      B = Y + K4 * Cb
 * only the Y term varies among the group of pixels corresponding to a pair
 * of chroma samples, so the rest of the terms can be calculated just once.
 * At typical sampling ratios, this eliminates half or three-quarters of the
 * multiplications needed for color conversion.
 *
 * This file currently provides implementations for the following cases:
 *      YCbCr => RGB color conversion only.
 *      Sampling ratios of 2h1v or 2h2v.
 *      No scaling needed at upsample time.
 *      Corner-aligned (non-CCIR601) sampling alignment.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jutils.dart';
// RGB565 packing/dithering helpers shared with the plain color converter
// (C duplicates these macros in jdmerge.c; the port shares one copy).
import 'jdcolor.dart'
    show
        packShort565Le,
        packShort565Be,
        dither565R,
        dither565G,
        dither565B,
        ditherMask,
        ditherMatrix,
        ditherRotate,
        isBigEndian;

// ============================================================
// Fixed-point constants
// ============================================================

const int _scaleBits = 16;
int get _oneHalf => 1 << (_scaleBits - 1);
int _fix(double x) => (x * (1 << _scaleBits) + 0.5).toInt();

// ============================================================
// Private merged upsampler state (mirrors my_merged_upsampler)
// ============================================================

/// Pointer to routine to do actual upsampling/conversion of one row group.
typedef MergedUpsampleMethod =
    void Function(
      JpegDecompress cinfo,
      JSampImage inputBuf,
      int inRowGroupCtr,
      JSampArray outputBuf,
    );

class MyMergedUpsampler extends JpegUpsampler {
  /// Pointer to routine to do actual upsampling/conversion
  MergedUpsampleMethod? upmethod;

  // Private state for YCC->RGB conversion
  List<int>? crRTab; // => table for Cr to R conversion
  List<int>? cbBTab; // => table for Cb to B conversion
  List<int>? crGTab; // => table for Cr to G conversion (scaled)
  List<int>? cbGTab; // => table for Cb to G conversion (scaled)

  // For 2:1 vertical sampling, we produce two output rows at a time.
  JSampRow? spareRow;
  bool spareFull = false;

  int outRowWidth = 0;
  int rowsToGo = 0;
}

// ============================================================
// build_ycc_rgb_table
// ============================================================

/// Initialize tables for YCC->RGB colorspace conversion.
void _buildYccRgbTable(JpegDecompress cinfo) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  final int maxSample = cinfo.maxSample;
  final int centerSample = cinfo.centerSample;

  upsample.crRTab = Int32List(maxSample + 1);
  upsample.cbBTab = Int32List(maxSample + 1);
  upsample.crGTab = Int32List(maxSample + 1);
  upsample.cbGTab = Int32List(maxSample + 1);

  for (int i = 0, x = -centerSample; i <= maxSample; i++, x++) {
    // Cr=>R value is nearest int to 1.40200 * x
    upsample.crRTab![i] = (_fix(1.40200) * x + _oneHalf) >> _scaleBits;
    // Cb=>B value is nearest int to 1.77200 * x
    upsample.cbBTab![i] = (_fix(1.77200) * x + _oneHalf) >> _scaleBits;
    // Cr=>G value is scaled-up -0.71414 * x
    upsample.crGTab![i] = (-_fix(0.71414)) * x;
    // Cb=>G value is scaled-up -0.34414 * x
    // We also add in ONE_HALF so that need not do it in inner loop
    upsample.cbGTab![i] = (-_fix(0.34414)) * x + _oneHalf;
  }
}

// ============================================================
// start_pass_merged_upsample
// ============================================================

/// Initialize for an upsampling pass.
void _startPassMergedUpsample(JpegDecompress cinfo) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  upsample.spareFull = false;
  upsample.rowsToGo = cinfo.outputHeight;
}

// ============================================================
// h2v1_merged_upsample — 2:1 horizontal, 1:1 vertical
// ============================================================

/// Upsample and color convert for 2:1 horizontal, 1:1 vertical.
void _h2v1MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  final Int32List rangeLimit = cinfo.sampleRangeLimit! as Int32List;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final Int32List crRTab = upsample.crRTab! as Int32List;
  final Int32List cbBTab = upsample.cbBTab! as Int32List;
  final Int32List crGTab = upsample.crGTab! as Int32List;
  final Int32List cbGTab = upsample.cbGTab! as Int32List;

  final Uint16List inptr0 = inputBuf[0][inRowGroupCtr] as Uint16List;
  final Uint16List inptr1 = inputBuf[1][inRowGroupCtr] as Uint16List;
  final Uint16List inptr2 = inputBuf[2][inRowGroupCtr] as Uint16List;
  final outptr = outputBuf[0];

  // Loop for each pair of output pixels.
  // Note: the luma and chroma rows advance at different rates, so they
  // need separate indexes (the C code uses separate pointers).
  int lumIdx = 0;
  int chromaIdx = 0;
  int outIdx = 0;
  for (int col = cinfo.outputWidth >> 1; col > 0; col--) {
    // Do the chroma part of the calculation
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    chromaIdx++;
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    // Fetch 2 Y values and emit 2 pixels
    int y = inptr0[lumIdx];
    lumIdx++;
    outptr[outIdx + rgbRed] = rangeLimit[y + cred + rangeLimitBase];
    outptr[outIdx + rgbGreen] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr[outIdx + rgbBlue] = rangeLimit[y + cblue + rangeLimitBase];
    outIdx += rgbPixelSize;

    y = inptr0[lumIdx];
    lumIdx++;
    outptr[outIdx + rgbRed] = rangeLimit[y + cred + rangeLimitBase];
    outptr[outIdx + rgbGreen] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr[outIdx + rgbBlue] = rangeLimit[y + cblue + rangeLimitBase];
    outIdx += rgbPixelSize;
  }

  // If image width is odd, do the last output column separately
  if ((cinfo.outputWidth & 1) != 0) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];
    final y = inptr0[lumIdx];
    outptr[outIdx + rgbRed] = rangeLimit[y + cred + rangeLimitBase];
    outptr[outIdx + rgbGreen] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr[outIdx + rgbBlue] = rangeLimit[y + cblue + rangeLimitBase];
  }
}

// ============================================================
// h2v2_merged_upsample — 2:1 horizontal, 2:1 vertical
// ============================================================

/// Upsample and color convert for 2:1 horizontal, 2:1 vertical.
void _h2v2MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  final Int32List rangeLimit = cinfo.sampleRangeLimit! as Int32List;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final Int32List crRTab = upsample.crRTab! as Int32List;
  final Int32List cbBTab = upsample.cbBTab! as Int32List;
  final Int32List crGTab = upsample.crGTab! as Int32List;
  final Int32List cbGTab = upsample.cbGTab! as Int32List;

  final Uint16List inptr00 = inputBuf[0][inRowGroupCtr * 2] as Uint16List;
  final Uint16List inptr01 = inputBuf[0][inRowGroupCtr * 2 + 1] as Uint16List;
  final Uint16List inptr1 = inputBuf[1][inRowGroupCtr] as Uint16List;
  final Uint16List inptr2 = inputBuf[2][inRowGroupCtr] as Uint16List;
  final outptr0 = outputBuf[0];
  final outptr1 = outputBuf[1];

  // Loop for each group of output pixels
  int inIdx0 = 0;
  int inIdx1 = 0;
  int chromaIdx = 0;
  int outIdx0 = 0;
  int outIdx1 = 0;

  for (int col = cinfo.outputWidth >> 1; col > 0; col--) {
    // Do the chroma part of the calculation
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    chromaIdx++;
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    // Fetch 4 Y values and emit 4 pixels (2 per row)
    int y = inptr00[inIdx0];
    inIdx0++;
    outptr0[outIdx0 + rgbRed] = rangeLimit[y + cred + rangeLimitBase];
    outptr0[outIdx0 + rgbGreen] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr0[outIdx0 + rgbBlue] = rangeLimit[y + cblue + rangeLimitBase];
    outIdx0 += rgbPixelSize;

    y = inptr00[inIdx0];
    inIdx0++;
    outptr0[outIdx0 + rgbRed] = rangeLimit[y + cred + rangeLimitBase];
    outptr0[outIdx0 + rgbGreen] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr0[outIdx0 + rgbBlue] = rangeLimit[y + cblue + rangeLimitBase];
    outIdx0 += rgbPixelSize;

    y = inptr01[inIdx1];
    inIdx1++;
    outptr1[outIdx1 + rgbRed] = rangeLimit[y + cred + rangeLimitBase];
    outptr1[outIdx1 + rgbGreen] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr1[outIdx1 + rgbBlue] = rangeLimit[y + cblue + rangeLimitBase];
    outIdx1 += rgbPixelSize;

    y = inptr01[inIdx1];
    inIdx1++;
    outptr1[outIdx1 + rgbRed] = rangeLimit[y + cred + rangeLimitBase];
    outptr1[outIdx1 + rgbGreen] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr1[outIdx1 + rgbBlue] = rangeLimit[y + cblue + rangeLimitBase];
    outIdx1 += rgbPixelSize;
  }

  // If image width is odd, do the last output column separately
  if ((cinfo.outputWidth & 1) != 0) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    int y = inptr00[inIdx0];
    outptr0[outIdx0 + rgbRed] = rangeLimit[y + cred + rangeLimitBase];
    outptr0[outIdx0 + rgbGreen] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr0[outIdx0 + rgbBlue] = rangeLimit[y + cblue + rangeLimitBase];

    y = inptr01[inIdx1];
    outptr1[outIdx1 + rgbRed] = rangeLimit[y + cred + rangeLimitBase];
    outptr1[outIdx1 + rgbGreen] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr1[outIdx1 + rgbBlue] = rangeLimit[y + cblue + rangeLimitBase];
  }
}

// ============================================================
// Extended-RGB merged upsampling (generic, parameterized by pixel offsets)
// Mirrors the per-format loops the C library compiles from jdmrgext.c.
// If [alphaOff] >= 0, the alpha byte is set to _MAXJSAMPLE.
// ============================================================

void _h2v1MergedUpsampleGeneric(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
  int alphaOff,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final int maxSample = cinfo.moduleMaxSample; // alpha fill (C module const)
  final List<int> crRTab = upsample.crRTab!;
  final List<int> cbBTab = upsample.cbBTab!;
  final List<int> crGTab = upsample.crGTab!;
  final List<int> cbGTab = upsample.cbGTab!;

  final JSampRow inptr0 = inputBuf[0][inRowGroupCtr];
  final JSampRow inptr1 = inputBuf[1][inRowGroupCtr];
  final JSampRow inptr2 = inputBuf[2][inRowGroupCtr];
  final JSampRow outptr = outputBuf[0];

  int lumIdx = 0;
  int chromaIdx = 0;
  int outIdx = 0;
  for (int col = cinfo.outputWidth >> 1; col > 0; col--) {
    // Do the chroma part of the calculation
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    chromaIdx++;
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    // Fetch 2 Y values and emit 2 pixels
    int y = inptr0[lumIdx++];
    outptr[outIdx + rOff] = rangeLimit[y + cred + rangeLimitBase];
    outptr[outIdx + gOff] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr[outIdx + bOff] = rangeLimit[y + cblue + rangeLimitBase];
    if (alphaOff >= 0) outptr[outIdx + alphaOff] = maxSample;
    outIdx += pixelSize;

    y = inptr0[lumIdx++];
    outptr[outIdx + rOff] = rangeLimit[y + cred + rangeLimitBase];
    outptr[outIdx + gOff] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr[outIdx + bOff] = rangeLimit[y + cblue + rangeLimitBase];
    if (alphaOff >= 0) outptr[outIdx + alphaOff] = maxSample;
    outIdx += pixelSize;
  }

  // If image width is odd, do the last output column separately
  if ((cinfo.outputWidth & 1) != 0) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];
    final y = inptr0[lumIdx];
    outptr[outIdx + rOff] = rangeLimit[y + cred + rangeLimitBase];
    outptr[outIdx + gOff] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr[outIdx + bOff] = rangeLimit[y + cblue + rangeLimitBase];
    if (alphaOff >= 0) outptr[outIdx + alphaOff] = maxSample;
  }
}

void _h2v2MergedUpsampleGeneric(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
  int rOff,
  int gOff,
  int bOff,
  int pixelSize,
  int alphaOff,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final int maxSample = cinfo.moduleMaxSample; // alpha fill (C module const)
  final List<int> crRTab = upsample.crRTab!;
  final List<int> cbBTab = upsample.cbBTab!;
  final List<int> crGTab = upsample.crGTab!;
  final List<int> cbGTab = upsample.cbGTab!;

  final JSampRow inptr00 = inputBuf[0][inRowGroupCtr * 2];
  final JSampRow inptr01 = inputBuf[0][inRowGroupCtr * 2 + 1];
  final JSampRow inptr1 = inputBuf[1][inRowGroupCtr];
  final JSampRow inptr2 = inputBuf[2][inRowGroupCtr];
  final JSampRow outptr0 = outputBuf[0];
  final JSampRow outptr1 = outputBuf[1];

  int inIdx0 = 0;
  int inIdx1 = 0;
  int chromaIdx = 0;
  int outIdx0 = 0;
  int outIdx1 = 0;

  for (int col = cinfo.outputWidth >> 1; col > 0; col--) {
    // Do the chroma part of the calculation
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    chromaIdx++;
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    // Fetch 4 Y values and emit 4 pixels (2 per row)
    int y = inptr00[inIdx0++];
    outptr0[outIdx0 + rOff] = rangeLimit[y + cred + rangeLimitBase];
    outptr0[outIdx0 + gOff] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr0[outIdx0 + bOff] = rangeLimit[y + cblue + rangeLimitBase];
    if (alphaOff >= 0) outptr0[outIdx0 + alphaOff] = maxSample;
    outIdx0 += pixelSize;

    y = inptr00[inIdx0++];
    outptr0[outIdx0 + rOff] = rangeLimit[y + cred + rangeLimitBase];
    outptr0[outIdx0 + gOff] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr0[outIdx0 + bOff] = rangeLimit[y + cblue + rangeLimitBase];
    if (alphaOff >= 0) outptr0[outIdx0 + alphaOff] = maxSample;
    outIdx0 += pixelSize;

    y = inptr01[inIdx1++];
    outptr1[outIdx1 + rOff] = rangeLimit[y + cred + rangeLimitBase];
    outptr1[outIdx1 + gOff] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr1[outIdx1 + bOff] = rangeLimit[y + cblue + rangeLimitBase];
    if (alphaOff >= 0) outptr1[outIdx1 + alphaOff] = maxSample;
    outIdx1 += pixelSize;

    y = inptr01[inIdx1++];
    outptr1[outIdx1 + rOff] = rangeLimit[y + cred + rangeLimitBase];
    outptr1[outIdx1 + gOff] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr1[outIdx1 + bOff] = rangeLimit[y + cblue + rangeLimitBase];
    if (alphaOff >= 0) outptr1[outIdx1 + alphaOff] = maxSample;
    outIdx1 += pixelSize;
  }

  // If image width is odd, do the last output column separately
  if ((cinfo.outputWidth & 1) != 0) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    int y = inptr00[inIdx0];
    outptr0[outIdx0 + rOff] = rangeLimit[y + cred + rangeLimitBase];
    outptr0[outIdx0 + gOff] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr0[outIdx0 + bOff] = rangeLimit[y + cblue + rangeLimitBase];
    if (alphaOff >= 0) outptr0[outIdx0 + alphaOff] = maxSample;

    y = inptr01[inIdx1];
    outptr1[outIdx1 + rOff] = rangeLimit[y + cred + rangeLimitBase];
    outptr1[outIdx1 + gOff] = rangeLimit[y + cgreen + rangeLimitBase];
    outptr1[outIdx1 + bOff] = rangeLimit[y + cblue + rangeLimitBase];
    if (alphaOff >= 0) outptr1[outIdx1 + alphaOff] = maxSample;
  }
}

// Per-colorspace wrappers (mirror the jdmrgext.c per-format compiles)

void _extrgbH2v1MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v1MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extRgbRed,
  extRgbGreen,
  extRgbBlue,
  extRgbPixelSize,
  -1,
);

void _extrgbxH2v1MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v1MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extRgbxRed,
  extRgbxGreen,
  extRgbxBlue,
  extRgbxPixelSize,
  3,
);

void _extbgrH2v1MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v1MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extBgrRed,
  extBgrGreen,
  extBgrBlue,
  extBgrPixelSize,
  -1,
);

void _extbgrxH2v1MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v1MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extBgrxRed,
  extBgrxGreen,
  extBgrxBlue,
  extBgrxPixelSize,
  3,
);

void _extxbgrH2v1MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v1MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extXbgrRed,
  extXbgrGreen,
  extXbgrBlue,
  extXbgrPixelSize,
  0,
);

void _extxrgbH2v1MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v1MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extXrgbRed,
  extXrgbGreen,
  extXrgbBlue,
  extXrgbPixelSize,
  0,
);

void _extrgbH2v2MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v2MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extRgbRed,
  extRgbGreen,
  extRgbBlue,
  extRgbPixelSize,
  -1,
);

void _extrgbxH2v2MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v2MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extRgbxRed,
  extRgbxGreen,
  extRgbxBlue,
  extRgbxPixelSize,
  3,
);

void _extbgrH2v2MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v2MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extBgrRed,
  extBgrGreen,
  extBgrBlue,
  extBgrPixelSize,
  -1,
);

void _extbgrxH2v2MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v2MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extBgrxRed,
  extBgrxGreen,
  extBgrxBlue,
  extBgrxPixelSize,
  3,
);

void _extxbgrH2v2MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v2MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extXbgrRed,
  extXbgrGreen,
  extXbgrBlue,
  extXbgrPixelSize,
  0,
);

void _extxrgbH2v2MergedUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) => _h2v2MergedUpsampleGeneric(
  cinfo,
  inputBuf,
  inRowGroupCtr,
  outputBuf,
  extXrgbRed,
  extXrgbGreen,
  extXrgbBlue,
  extXrgbPixelSize,
  0,
);

// ============================================================
// RGB565 merged upsampling (ports jdmrg565.c)
// ============================================================

void _h2v1MergedUpsample565Internal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
  int Function(int, int, int) packShort565,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final List<int> crRTab = upsample.crRTab!;
  final List<int> cbBTab = upsample.cbBTab!;
  final List<int> crGTab = upsample.crGTab!;
  final List<int> cbGTab = upsample.cbGTab!;

  final JSampRow inptr0 = inputBuf[0][inRowGroupCtr];
  final JSampRow inptr1 = inputBuf[1][inRowGroupCtr];
  final JSampRow inptr2 = inputBuf[2][inRowGroupCtr];
  final JSampRow outptr = outputBuf[0];

  int lumIdx = 0;
  int chromaIdx = 0;
  int op = 0;
  for (int col = cinfo.outputWidth >> 1; col > 0; col--) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    chromaIdx++;
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    int y = inptr0[lumIdx++];
    int r = rangeLimit[y + cred + rangeLimitBase];
    int g = rangeLimit[y + cgreen + rangeLimitBase];
    int b = rangeLimit[y + cblue + rangeLimitBase];
    final int rgb = packShort565(r, g, b);

    y = inptr0[lumIdx++];
    r = rangeLimit[y + cred + rangeLimitBase];
    g = rangeLimit[y + cgreen + rangeLimitBase];
    b = rangeLimit[y + cblue + rangeLimitBase];
    final int rgb2 = packShort565(r, g, b);

    outptr[op++] = rgb & 0xFF;
    outptr[op++] = (rgb >> 8) & 0xFF;
    outptr[op++] = rgb2 & 0xFF;
    outptr[op++] = (rgb2 >> 8) & 0xFF;
  }

  if ((cinfo.outputWidth & 1) != 0) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];
    final y = inptr0[lumIdx];
    final r = rangeLimit[y + cred + rangeLimitBase];
    final g = rangeLimit[y + cgreen + rangeLimitBase];
    final b = rangeLimit[y + cblue + rangeLimitBase];
    final int rgb = packShort565(r, g, b);
    outptr[op++] = rgb & 0xFF;
    outptr[op++] = (rgb >> 8) & 0xFF;
  }
}

void _h2v1MergedUpsample565DInternal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
  int Function(int, int, int) packShort565,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final List<int> crRTab = upsample.crRTab!;
  final List<int> cbBTab = upsample.cbBTab!;
  final List<int> crGTab = upsample.crGTab!;
  final List<int> cbGTab = upsample.cbGTab!;
  int d0 = ditherMatrix[cinfo.outputScanline & ditherMask];

  final JSampRow inptr0 = inputBuf[0][inRowGroupCtr];
  final JSampRow inptr1 = inputBuf[1][inRowGroupCtr];
  final JSampRow inptr2 = inputBuf[2][inRowGroupCtr];
  final JSampRow outptr = outputBuf[0];

  int lumIdx = 0;
  int chromaIdx = 0;
  int op = 0;
  for (int col = cinfo.outputWidth >> 1; col > 0; col--) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    chromaIdx++;
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    int y = inptr0[lumIdx++];
    int r = rangeLimit[dither565R(y + cred, d0) + rangeLimitBase];
    int g = rangeLimit[dither565G(y + cgreen, d0) + rangeLimitBase];
    int b = rangeLimit[dither565B(y + cblue, d0) + rangeLimitBase];
    d0 = ditherRotate(d0);
    final int rgb = packShort565(r, g, b);

    y = inptr0[lumIdx++];
    r = rangeLimit[dither565R(y + cred, d0) + rangeLimitBase];
    g = rangeLimit[dither565G(y + cgreen, d0) + rangeLimitBase];
    b = rangeLimit[dither565B(y + cblue, d0) + rangeLimitBase];
    d0 = ditherRotate(d0);
    final int rgb2 = packShort565(r, g, b);

    outptr[op++] = rgb & 0xFF;
    outptr[op++] = (rgb >> 8) & 0xFF;
    outptr[op++] = rgb2 & 0xFF;
    outptr[op++] = (rgb2 >> 8) & 0xFF;
  }

  if ((cinfo.outputWidth & 1) != 0) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];
    final y = inptr0[lumIdx];
    final r = rangeLimit[dither565R(y + cred, d0) + rangeLimitBase];
    final g = rangeLimit[dither565G(y + cgreen, d0) + rangeLimitBase];
    final b = rangeLimit[dither565B(y + cblue, d0) + rangeLimitBase];
    final int rgb = packShort565(r, g, b);
    outptr[op++] = rgb & 0xFF;
    outptr[op++] = (rgb >> 8) & 0xFF;
  }
}

void _h2v2MergedUpsample565Internal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
  int Function(int, int, int) packShort565,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final List<int> crRTab = upsample.crRTab!;
  final List<int> cbBTab = upsample.cbBTab!;
  final List<int> crGTab = upsample.crGTab!;
  final List<int> cbGTab = upsample.cbGTab!;

  final JSampRow inptr00 = inputBuf[0][inRowGroupCtr * 2];
  final JSampRow inptr01 = inputBuf[0][inRowGroupCtr * 2 + 1];
  final JSampRow inptr1 = inputBuf[1][inRowGroupCtr];
  final JSampRow inptr2 = inputBuf[2][inRowGroupCtr];
  final JSampRow outptr0 = outputBuf[0];
  final JSampRow outptr1 = outputBuf[1];

  int inIdx0 = 0;
  int inIdx1 = 0;
  int chromaIdx = 0;
  int op0 = 0;
  int op1 = 0;
  for (int col = cinfo.outputWidth >> 1; col > 0; col--) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    chromaIdx++;
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    int y = inptr00[inIdx0++];
    int r = rangeLimit[y + cred + rangeLimitBase];
    int g = rangeLimit[y + cgreen + rangeLimitBase];
    int b = rangeLimit[y + cblue + rangeLimitBase];
    int rgb = packShort565(r, g, b);

    y = inptr00[inIdx0++];
    r = rangeLimit[y + cred + rangeLimitBase];
    g = rangeLimit[y + cgreen + rangeLimitBase];
    b = rangeLimit[y + cblue + rangeLimitBase];
    int rgb2 = packShort565(r, g, b);

    outptr0[op0++] = rgb & 0xFF;
    outptr0[op0++] = (rgb >> 8) & 0xFF;
    outptr0[op0++] = rgb2 & 0xFF;
    outptr0[op0++] = (rgb2 >> 8) & 0xFF;

    y = inptr01[inIdx1++];
    r = rangeLimit[y + cred + rangeLimitBase];
    g = rangeLimit[y + cgreen + rangeLimitBase];
    b = rangeLimit[y + cblue + rangeLimitBase];
    rgb = packShort565(r, g, b);

    y = inptr01[inIdx1++];
    r = rangeLimit[y + cred + rangeLimitBase];
    g = rangeLimit[y + cgreen + rangeLimitBase];
    b = rangeLimit[y + cblue + rangeLimitBase];
    rgb2 = packShort565(r, g, b);

    outptr1[op1++] = rgb & 0xFF;
    outptr1[op1++] = (rgb >> 8) & 0xFF;
    outptr1[op1++] = rgb2 & 0xFF;
    outptr1[op1++] = (rgb2 >> 8) & 0xFF;
  }

  if ((cinfo.outputWidth & 1) != 0) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    int y = inptr00[inIdx0];
    int r = rangeLimit[y + cred + rangeLimitBase];
    int g = rangeLimit[y + cgreen + rangeLimitBase];
    int b = rangeLimit[y + cblue + rangeLimitBase];
    int rgb = packShort565(r, g, b);
    outptr0[op0++] = rgb & 0xFF;
    outptr0[op0++] = (rgb >> 8) & 0xFF;

    y = inptr01[inIdx1];
    r = rangeLimit[y + cred + rangeLimitBase];
    g = rangeLimit[y + cgreen + rangeLimitBase];
    b = rangeLimit[y + cblue + rangeLimitBase];
    rgb = packShort565(r, g, b);
    outptr1[op1++] = rgb & 0xFF;
    outptr1[op1++] = (rgb >> 8) & 0xFF;
  }
}

void _h2v2MergedUpsample565DInternal(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
  int Function(int, int, int) packShort565,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;
  final List<int> rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final List<int> crRTab = upsample.crRTab!;
  final List<int> cbBTab = upsample.cbBTab!;
  final List<int> crGTab = upsample.crGTab!;
  final List<int> cbGTab = upsample.cbGTab!;
  int d0 = ditherMatrix[cinfo.outputScanline & ditherMask];
  int d1 = ditherMatrix[(cinfo.outputScanline + 1) & ditherMask];

  final JSampRow inptr00 = inputBuf[0][inRowGroupCtr * 2];
  final JSampRow inptr01 = inputBuf[0][inRowGroupCtr * 2 + 1];
  final JSampRow inptr1 = inputBuf[1][inRowGroupCtr];
  final JSampRow inptr2 = inputBuf[2][inRowGroupCtr];
  final JSampRow outptr0 = outputBuf[0];
  final JSampRow outptr1 = outputBuf[1];

  int inIdx0 = 0;
  int inIdx1 = 0;
  int chromaIdx = 0;
  int op0 = 0;
  int op1 = 0;
  for (int col = cinfo.outputWidth >> 1; col > 0; col--) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    chromaIdx++;
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    int y = inptr00[inIdx0++];
    int r = rangeLimit[dither565R(y + cred, d0) + rangeLimitBase];
    int g = rangeLimit[dither565G(y + cgreen, d0) + rangeLimitBase];
    int b = rangeLimit[dither565B(y + cblue, d0) + rangeLimitBase];
    d0 = ditherRotate(d0);
    int rgb = packShort565(r, g, b);

    y = inptr00[inIdx0++];
    r = rangeLimit[dither565R(y + cred, d0) + rangeLimitBase];
    g = rangeLimit[dither565G(y + cgreen, d0) + rangeLimitBase];
    b = rangeLimit[dither565B(y + cblue, d0) + rangeLimitBase];
    d0 = ditherRotate(d0);
    int rgb2 = packShort565(r, g, b);

    outptr0[op0++] = rgb & 0xFF;
    outptr0[op0++] = (rgb >> 8) & 0xFF;
    outptr0[op0++] = rgb2 & 0xFF;
    outptr0[op0++] = (rgb2 >> 8) & 0xFF;

    y = inptr01[inIdx1++];
    r = rangeLimit[dither565R(y + cred, d1) + rangeLimitBase];
    g = rangeLimit[dither565G(y + cgreen, d1) + rangeLimitBase];
    b = rangeLimit[dither565B(y + cblue, d1) + rangeLimitBase];
    d1 = ditherRotate(d1);
    rgb = packShort565(r, g, b);

    y = inptr01[inIdx1++];
    r = rangeLimit[dither565R(y + cred, d1) + rangeLimitBase];
    g = rangeLimit[dither565G(y + cgreen, d1) + rangeLimitBase];
    b = rangeLimit[dither565B(y + cblue, d1) + rangeLimitBase];
    d1 = ditherRotate(d1);
    rgb2 = packShort565(r, g, b);

    outptr1[op1++] = rgb & 0xFF;
    outptr1[op1++] = (rgb >> 8) & 0xFF;
    outptr1[op1++] = rgb2 & 0xFF;
    outptr1[op1++] = (rgb2 >> 8) & 0xFF;
  }

  if ((cinfo.outputWidth & 1) != 0) {
    final cb = inptr1[chromaIdx];
    final cr = inptr2[chromaIdx];
    final cred = crRTab[cr];
    final cgreen = (cbGTab[cb] + crGTab[cr]) >> _scaleBits;
    final cblue = cbBTab[cb];

    int y = inptr00[inIdx0];
    int r = rangeLimit[dither565R(y + cred, d0) + rangeLimitBase];
    int g = rangeLimit[dither565G(y + cgreen, d0) + rangeLimitBase];
    int b = rangeLimit[dither565B(y + cblue, d0) + rangeLimitBase];
    int rgb = packShort565(r, g, b);
    outptr0[op0++] = rgb & 0xFF;
    outptr0[op0++] = (rgb >> 8) & 0xFF;

    y = inptr01[inIdx1];
    r = rangeLimit[dither565R(y + cred, d1) + rangeLimitBase];
    g = rangeLimit[dither565G(y + cgreen, d1) + rangeLimitBase];
    b = rangeLimit[dither565B(y + cblue, d1) + rangeLimitBase];
    rgb = packShort565(r, g, b);
    outptr1[op1++] = rgb & 0xFF;
    outptr1[op1++] = (rgb >> 8) & 0xFF;
  }
}

// RGB565 dispatch (endianness pattern mirrors jdmerge.c / jdcolor.dart)

void _h2v1MergedUpsample565(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) {
  _h2v1MergedUpsample565Internal(
    cinfo,
    inputBuf,
    inRowGroupCtr,
    outputBuf,
    isBigEndian() ? packShort565Be : packShort565Le,
  );
}

void _h2v1MergedUpsample565D(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) {
  _h2v1MergedUpsample565DInternal(
    cinfo,
    inputBuf,
    inRowGroupCtr,
    outputBuf,
    isBigEndian() ? packShort565Be : packShort565Le,
  );
}

void _h2v2MergedUpsample565(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) {
  _h2v2MergedUpsample565Internal(
    cinfo,
    inputBuf,
    inRowGroupCtr,
    outputBuf,
    isBigEndian() ? packShort565Be : packShort565Le,
  );
}

void _h2v2MergedUpsample565D(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  int inRowGroupCtr,
  JSampArray outputBuf,
) {
  _h2v2MergedUpsample565DInternal(
    cinfo,
    inputBuf,
    inRowGroupCtr,
    outputBuf,
    isBigEndian() ? packShort565Be : packShort565Le,
  );
}

// ============================================================
// merged_2v_upsample — control routine for 2:1 vertical
// ============================================================

/// Control routine to do upsampling (and color conversion) for 2:1 vertical.
void _merged2vUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  List<int> inRowGroupCtr,
  int inRowGroupsAvail,
  JSampArray outputBuf,
  List<int> outRowCtr,
  int outRowsAvail,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;

  int numRows; // number of rows returned to caller

  if (upsample.spareFull) {
    // If we have a spare row saved from a previous cycle, just return it.
    int size = upsample.outRowWidth;
    if (cinfo.outColorSpace == JColorSpace.rgb565) {
      size = cinfo.outputWidth * 2;
    }
    jcopySampleRows(
      [upsample.spareRow!],
      0,
      [outputBuf[outRowCtr[0]]],
      0,
      1,
      size,
    );
    numRows = 1;
    upsample.spareFull = false;
  } else {
    // Figure number of rows to return to caller.
    numRows = 2;
    // Not more than the distance to the end of the image
    if (numRows > upsample.rowsToGo) numRows = upsample.rowsToGo;
    // And not more than what the client can accept
    final avail = outRowsAvail - outRowCtr[0];
    if (numRows > avail) numRows = avail;

    // Create output pointer array for upsampler.
    final workPtrs = List<JSampRow>.filled(2, []);
    workPtrs[0] = outputBuf[outRowCtr[0]];
    if (numRows > 1) {
      workPtrs[1] = outputBuf[outRowCtr[0] + 1];
    } else {
      workPtrs[1] = upsample.spareRow!;
      upsample.spareFull = true;
    }

    // Now do the upsampling.
    upsample.upmethod!(cinfo, inputBuf, inRowGroupCtr[0], workPtrs);
  }

  // Adjust counts
  outRowCtr[0] += numRows;
  upsample.rowsToGo -= numRows;
  // When the buffer is emptied, declare this input row group consumed
  if (!upsample.spareFull) {
    inRowGroupCtr[0]++;
  }
}

// ============================================================
// merged_1v_upsample — control routine for 1:1 vertical
// ============================================================

/// Control routine to do upsampling (and color conversion) for 1:1 vertical.
void _merged1vUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  List<int> inRowGroupCtr,
  int inRowGroupsAvail,
  JSampArray outputBuf,
  List<int> outRowCtr,
  int outRowsAvail,
) {
  final upsample = cinfo.upsample as MyMergedUpsampler;

  // Just do the upsampling.  Skip the sublist copy in the common case.
  upsample.upmethod!(
    cinfo,
    inputBuf,
    inRowGroupCtr[0],
    outRowCtr[0] == 0 ? outputBuf : outputBuf.sublist(outRowCtr[0]),
  );

  // Adjust counts
  outRowCtr[0]++;
  inRowGroupCtr[0]++;
}

// ============================================================
// jinit_merged_upsampler
// ============================================================

/// Module initialization routine for merged upsampling/color conversion.
void jinitMergedUpsampler(JpegDecompress cinfo) {
  if (cinfo.dataPrecision != 8 && cinfo.dataPrecision != 12) {
    errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  final upsample = MyMergedUpsampler();
  cinfo.upsample = upsample;
  upsample.startPass = _startPassMergedUpsample;
  upsample.needContextRows = false;

  upsample.outRowWidth = cinfo.outputWidth * cinfo.outColorComponents;

  if (cinfo.maxVSampFactor == 2) {
    upsample.upsample = _merged2vUpsample;

    // Select the upmethod based on output color space
    switch (cinfo.outColorSpace) {
      case JColorSpace.extRgb:
        upsample.upmethod = _extrgbH2v2MergedUpsample;
        break;
      case JColorSpace.extRgbx:
      case JColorSpace.extRgba:
        upsample.upmethod = _extrgbxH2v2MergedUpsample;
        break;
      case JColorSpace.extBgr:
        upsample.upmethod = _extbgrH2v2MergedUpsample;
        break;
      case JColorSpace.extBgrx:
      case JColorSpace.extBgra:
        upsample.upmethod = _extbgrxH2v2MergedUpsample;
        break;
      case JColorSpace.extXbgr:
      case JColorSpace.extAbgr:
        upsample.upmethod = _extxbgrH2v2MergedUpsample;
        break;
      case JColorSpace.extXrgb:
      case JColorSpace.extArgb:
        upsample.upmethod = _extxrgbH2v2MergedUpsample;
        break;
      default:
        upsample.upmethod = _h2v2MergedUpsample;
    }
    if (cinfo.outColorSpace == JColorSpace.rgb565) {
      if (cinfo.ditherMode != JDitherMode.none) {
        upsample.upmethod = _h2v2MergedUpsample565D;
      } else {
        upsample.upmethod = _h2v2MergedUpsample565;
      }
    }

    // Allocate a spare row buffer (Uint16List so row copies take the
    // typed fast path in jcopySampleRows)
    upsample.spareRow = Uint16List(upsample.outRowWidth);
  } else {
    upsample.upsample = _merged1vUpsample;

    // Select the upmethod based on output color space
    switch (cinfo.outColorSpace) {
      case JColorSpace.extRgb:
        upsample.upmethod = _extrgbH2v1MergedUpsample;
        break;
      case JColorSpace.extRgbx:
      case JColorSpace.extRgba:
        upsample.upmethod = _extrgbxH2v1MergedUpsample;
        break;
      case JColorSpace.extBgr:
        upsample.upmethod = _extbgrH2v1MergedUpsample;
        break;
      case JColorSpace.extBgrx:
      case JColorSpace.extBgra:
        upsample.upmethod = _extbgrxH2v1MergedUpsample;
        break;
      case JColorSpace.extXbgr:
      case JColorSpace.extAbgr:
        upsample.upmethod = _extxbgrH2v1MergedUpsample;
        break;
      case JColorSpace.extXrgb:
      case JColorSpace.extArgb:
        upsample.upmethod = _extxrgbH2v1MergedUpsample;
        break;
      default:
        upsample.upmethod = _h2v1MergedUpsample;
    }
    if (cinfo.outColorSpace == JColorSpace.rgb565) {
      if (cinfo.ditherMode != JDitherMode.none) {
        upsample.upmethod = _h2v1MergedUpsample565D;
      } else {
        upsample.upmethod = _h2v1MergedUpsample565;
      }
    }

    // No spare row needed
    upsample.spareRow = null;
  }

  _buildYccRgbTable(cinfo);
}
