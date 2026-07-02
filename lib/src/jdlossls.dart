/*
 * jdlossls.dart
 *
 * Dart port of jdlossls.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1998, Thomas G. Lane.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2022, 2024, 2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains prediction, sample undifferencing, point transform, and
 * sample scaling routines for the lossless JPEG decompressor.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jcdiffct.dart' show JpegLosslessDecompressor;

// Predictors (from jlossls.h).  RIGHT_SHIFT on a signed value is an
// arithmetic shift, which Dart's >> operator also is for negative ints.
//
// PREDICTOR1  Ra
// PREDICTOR2  Rb
// PREDICTOR3  Rc
// PREDICTOR4  Ra + Rb - Rc
// PREDICTOR5  Ra + ((Rb - Rc) >> 1)
// PREDICTOR6  Rb + ((Ra - Rc) >> 1)
// PREDICTOR7  (Ra + Rb) >> 1

/// 1-D undifferencer for the first row of a scan or restart interval.
/// The first sample uses the special predictor constant x = 2^(P-Pt-1);
/// the rest use the 1-D horizontal predictor (1).
///
/// The reconstructed sample is calculated modulo 2^16.
void jpegUndifferenceFirstRow(JpegDecompress cinfo, int compIndex,
    List<int> diffBuf, List<int> prevRow, List<int> undiffBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Int32List undiff = undiffBuf as Int32List;
  final losslessd = cinfo.idct as JpegLosslessDecompressor;
  final err = cinfo.err as JpegErrorMgr;

  var ra = (diff[0] + (1 << (cinfo.dataPrecision - cinfo.al - 1))) & 0xFFFF;
  undiff[0] = ra;
  for (var i = 1; i < width; i++) {
    ra = (diff[i] + ra) & 0xFFFF;
    undiff[i] = ra;
  }

  // Now that we have undifferenced the first row, use the undifferencer
  // that corresponds to the predictor specified in the scan header.
  switch (cinfo.ss) {
    case 1:
      losslessd.predictUndifference[compIndex] = jpegUndifference1;
      break;
    case 2:
      losslessd.predictUndifference[compIndex] = jpegUndifference2;
      break;
    case 3:
      losslessd.predictUndifference[compIndex] = jpegUndifference3;
      break;
    case 4:
      losslessd.predictUndifference[compIndex] = jpegUndifference4;
      break;
    case 5:
      losslessd.predictUndifference[compIndex] = jpegUndifference5;
      break;
    case 6:
      losslessd.predictUndifference[compIndex] = jpegUndifference6;
      break;
    case 7:
      losslessd.predictUndifference[compIndex] = jpegUndifference7;
      break;
    default:
      errexit(err, JMessageCode.jerrBadProgression);
  }
}

/// Predictor 1 (Ra): 1-D undifferencer for second and subsequent rows.
/// The first sample in the row uses the vertical predictor (Rb).
void jpegUndifference1(JpegDecompress cinfo, int compIndex, List<int> diffBuf,
    List<int> prevRow, List<int> undiffBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Int32List prev = prevRow as Int32List;
  final Int32List undiff = undiffBuf as Int32List;
  var ra = (diff[0] + prev[0]) & 0xFFFF;
  undiff[0] = ra;
  for (var i = 1; i < width; i++) {
    ra = (diff[i] + ra) & 0xFFFF;
    undiff[i] = ra;
  }
}

/// Predictor 2 (Rb).
///
/// Note: prevRow and undiffBuf may alias the same storage (in an
/// interleaved image with Vi=1), so Rb/Rc are buffered before writing the
/// reconstructed sample.
void jpegUndifference2(JpegDecompress cinfo, int compIndex, List<int> diffBuf,
    List<int> prevRow, List<int> undiffBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Int32List prev = prevRow as Int32List;
  final Int32List undiff = undiffBuf as Int32List;
  var rb = prev[0];
  var ra = (diff[0] + rb) & 0xFFFF;
  undiff[0] = ra;
  for (var i = 1; i < width; i++) {
    rb = prev[i];
    ra = (diff[i] + rb) & 0xFFFF;
    undiff[i] = ra;
  }
}

/// Predictor 3 (Rc).
void jpegUndifference3(JpegDecompress cinfo, int compIndex, List<int> diffBuf,
    List<int> prevRow, List<int> undiffBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Int32List prev = prevRow as Int32List;
  final Int32List undiff = undiffBuf as Int32List;
  var rb = prev[0];
  var ra = (diff[0] + rb) & 0xFFFF;
  undiff[0] = ra;
  for (var i = 1; i < width; i++) {
    final rc = rb;
    rb = prev[i];
    ra = (diff[i] + rc) & 0xFFFF;
    undiff[i] = ra;
  }
}

/// Predictor 4 (Ra + Rb - Rc).
void jpegUndifference4(JpegDecompress cinfo, int compIndex, List<int> diffBuf,
    List<int> prevRow, List<int> undiffBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Int32List prev = prevRow as Int32List;
  final Int32List undiff = undiffBuf as Int32List;
  var rb = prev[0];
  var ra = (diff[0] + rb) & 0xFFFF;
  undiff[0] = ra;
  for (var i = 1; i < width; i++) {
    final rc = rb;
    rb = prev[i];
    ra = (diff[i] + (ra + rb - rc)) & 0xFFFF;
    undiff[i] = ra;
  }
}

/// Predictor 5 (Ra + ((Rb - Rc) >> 1)).
void jpegUndifference5(JpegDecompress cinfo, int compIndex, List<int> diffBuf,
    List<int> prevRow, List<int> undiffBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Int32List prev = prevRow as Int32List;
  final Int32List undiff = undiffBuf as Int32List;
  var rb = prev[0];
  var ra = (diff[0] + rb) & 0xFFFF;
  undiff[0] = ra;
  for (var i = 1; i < width; i++) {
    final rc = rb;
    rb = prev[i];
    ra = (diff[i] + (ra + ((rb - rc) >> 1))) & 0xFFFF;
    undiff[i] = ra;
  }
}

/// Predictor 6 (Rb + ((Ra - Rc) >> 1)).
void jpegUndifference6(JpegDecompress cinfo, int compIndex, List<int> diffBuf,
    List<int> prevRow, List<int> undiffBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Int32List prev = prevRow as Int32List;
  final Int32List undiff = undiffBuf as Int32List;
  var rb = prev[0];
  var ra = (diff[0] + rb) & 0xFFFF;
  undiff[0] = ra;
  for (var i = 1; i < width; i++) {
    final rc = rb;
    rb = prev[i];
    ra = (diff[i] + (rb + ((ra - rc) >> 1))) & 0xFFFF;
    undiff[i] = ra;
  }
}

/// Predictor 7 ((Ra + Rb) >> 1).
void jpegUndifference7(JpegDecompress cinfo, int compIndex, List<int> diffBuf,
    List<int> prevRow, List<int> undiffBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Int32List prev = prevRow as Int32List;
  final Int32List undiff = undiffBuf as Int32List;
  var rb = prev[0];
  var ra = (diff[0] + rb) & 0xFFFF;
  undiff[0] = ra;
  for (var i = 1; i < width; i++) {
    rb = prev[i];
    ra = (diff[i] + ((ra + rb) >> 1)) & 0xFFFF;
    undiff[i] = ra;
  }
}

// ============================================================
// Sample upscaling by 2^Pt
// ============================================================

void _simpleUpscale(
    JpegDecompress cinfo, List<int> diffBuf, JSampRow outputBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Uint16List out = outputBuf as Uint16List;
  final int al = cinfo.al;
  for (var i = 0; i < width; i++) {
    out[i] = diff[i] << al;
  }
}

void _noscale(
    JpegDecompress cinfo, List<int> diffBuf, JSampRow outputBuf, int width) {
  final Int32List diff = diffBuf as Int32List;
  final Uint16List out = outputBuf as Uint16List;
  for (var i = 0; i < width; i++) {
    out[i] = diff[i];
  }
}

// ============================================================
// start_pass_lossless
// ============================================================

/// Initialize for an input processing pass.
void startPassLossless(JpegDecompress cinfo) {
  final losslessd = cinfo.idct as JpegLosslessDecompressor;
  final err = cinfo.err as JpegErrorMgr;

  // Check that the scan parameters Ss, Se, Ah, Al are OK for lossless JPEG.
  //
  // Ss is the predictor selection value (psv).  Legal values for sequential
  // lossless JPEG are: 1 <= psv <= 7.
  //
  // Se and Ah are not used and should be zero.
  //
  // Al specifies the point transform (Pt).
  // Legal values are: 0 <= Pt <= (data precision - 1).
  if (cinfo.ss < 1 ||
      cinfo.ss > 7 ||
      cinfo.se != 0 ||
      cinfo.ah != 0 ||
      cinfo.al < 0 ||
      cinfo.al >= cinfo.dataPrecision) {
    errexit(err, JMessageCode.jerrBadProgression);
  }

  // Set undifference functions to first row function.
  for (var ci = 0; ci < cinfo.numComponents; ci++) {
    losslessd.predictUndifference[ci] = jpegUndifferenceFirstRow;
  }

  // Set scaler function based on Pt.
  if (cinfo.al != 0) {
    losslessd.scalerScale = _simpleUpscale;
  } else {
    losslessd.scalerScale = _noscale;
  }
}

// ============================================================
// jinit_lossless_decompressor
// ============================================================

/// Initialize the lossless decompressor.
void jinitLosslessDecompressor(JpegDecompress cinfo) {
  final err = cinfo.err as JpegErrorMgr;

  // Lossless JPEG images can have 2 to 16 bits per sample.
  if (cinfo.dataPrecision > 16 || cinfo.dataPrecision < 2) {
    errexit1(err, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  final losslessd = JpegLosslessDecompressor();
  cinfo.idct = losslessd;
  losslessd.startPass = startPassLossless;
}
