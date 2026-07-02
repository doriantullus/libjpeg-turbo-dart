/*
 * jclossls.dart
 *
 * Dart port of jclossls.c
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
 * This file contains prediction, sample differencing, and point transform
 * routines for the lossless JPEG compressor.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jcdiffct.dart' show JpegLosslessCompressor;

// Predictors (from jlossls.h):
//   PREDICTOR1  Ra
//   PREDICTOR2  Rb
//   PREDICTOR3  Rc
//   PREDICTOR4  Ra + Rb - Rc
//   PREDICTOR5  Ra + ((Rb - Rc) >> 1)
//   PREDICTOR6  Rb + ((Ra - Rc) >> 1)
//   PREDICTOR7  (Ra + Rb) >> 1

JpegLosslessCompressor _getLossless(JpegCompress cinfo) =>
    cinfo.fdct as JpegLosslessCompressor;

/// Predictor 1 (Ra): 1-D differencer for second and subsequent rows.
/// The first sample in the row uses the vertical predictor (Rb).
void jpegDifference1(JpegCompress cinfo, int ci, JSampRow inputBuf,
    JSampRow prevRow, List<int> diffBuf, int width) {
  final losslessc = _getLossless(cinfo);

  var samp = inputBuf[0];
  diffBuf[0] = samp - prevRow[0];
  for (var i = 1; i < width; i++) {
    final ra = samp;
    samp = inputBuf[i];
    diffBuf[i] = samp - ra;
  }

  // Account for restart interval (no-op if not using restarts).
  if (cinfo.restartInterval != 0) {
    if (--losslessc.restartRowsToGo[ci] == 0) {
      _resetPredictor(cinfo, ci);
    }
  }
}

/// Predictor 2 (Rb).
void jpegDifference2(JpegCompress cinfo, int ci, JSampRow inputBuf,
    JSampRow prevRow, List<int> diffBuf, int width) {
  final losslessc = _getLossless(cinfo);

  var rb = prevRow[0];
  var samp = inputBuf[0];
  diffBuf[0] = samp - rb;
  for (var i = 1; i < width; i++) {
    rb = prevRow[i];
    samp = inputBuf[i];
    diffBuf[i] = samp - rb;
  }

  if (cinfo.restartInterval != 0) {
    if (--losslessc.restartRowsToGo[ci] == 0) {
      _resetPredictor(cinfo, ci);
    }
  }
}

/// Predictor 3 (Rc).
void jpegDifference3(JpegCompress cinfo, int ci, JSampRow inputBuf,
    JSampRow prevRow, List<int> diffBuf, int width) {
  final losslessc = _getLossless(cinfo);

  var rb = prevRow[0];
  var samp = inputBuf[0];
  diffBuf[0] = samp - rb;
  for (var i = 1; i < width; i++) {
    final rc = rb;
    rb = prevRow[i];
    samp = inputBuf[i];
    diffBuf[i] = samp - rc;
  }

  if (cinfo.restartInterval != 0) {
    if (--losslessc.restartRowsToGo[ci] == 0) {
      _resetPredictor(cinfo, ci);
    }
  }
}

/// Predictor 4 (Ra + Rb - Rc).
void jpegDifference4(JpegCompress cinfo, int ci, JSampRow inputBuf,
    JSampRow prevRow, List<int> diffBuf, int width) {
  final losslessc = _getLossless(cinfo);

  var rb = prevRow[0];
  var samp = inputBuf[0];
  diffBuf[0] = samp - rb;
  for (var i = 1; i < width; i++) {
    final rc = rb;
    rb = prevRow[i];
    final ra = samp;
    samp = inputBuf[i];
    diffBuf[i] = samp - (ra + rb - rc);
  }

  if (cinfo.restartInterval != 0) {
    if (--losslessc.restartRowsToGo[ci] == 0) {
      _resetPredictor(cinfo, ci);
    }
  }
}

/// Predictor 5 (Ra + ((Rb - Rc) >> 1)).
void jpegDifference5(JpegCompress cinfo, int ci, JSampRow inputBuf,
    JSampRow prevRow, List<int> diffBuf, int width) {
  final losslessc = _getLossless(cinfo);

  var rb = prevRow[0];
  var samp = inputBuf[0];
  diffBuf[0] = samp - rb;
  for (var i = 1; i < width; i++) {
    final rc = rb;
    rb = prevRow[i];
    final ra = samp;
    samp = inputBuf[i];
    diffBuf[i] = samp - (ra + ((rb - rc) >> 1));
  }

  if (cinfo.restartInterval != 0) {
    if (--losslessc.restartRowsToGo[ci] == 0) {
      _resetPredictor(cinfo, ci);
    }
  }
}

/// Predictor 6 (Rb + ((Ra - Rc) >> 1)).
void jpegDifference6(JpegCompress cinfo, int ci, JSampRow inputBuf,
    JSampRow prevRow, List<int> diffBuf, int width) {
  final losslessc = _getLossless(cinfo);

  var rb = prevRow[0];
  var samp = inputBuf[0];
  diffBuf[0] = samp - rb;
  for (var i = 1; i < width; i++) {
    final rc = rb;
    rb = prevRow[i];
    final ra = samp;
    samp = inputBuf[i];
    diffBuf[i] = samp - (rb + ((ra - rc) >> 1));
  }

  if (cinfo.restartInterval != 0) {
    if (--losslessc.restartRowsToGo[ci] == 0) {
      _resetPredictor(cinfo, ci);
    }
  }
}

/// Predictor 7 ((Ra + Rb) >> 1).
void jpegDifference7(JpegCompress cinfo, int ci, JSampRow inputBuf,
    JSampRow prevRow, List<int> diffBuf, int width) {
  final losslessc = _getLossless(cinfo);

  var rb = prevRow[0];
  var samp = inputBuf[0];
  diffBuf[0] = samp - rb;
  for (var i = 1; i < width; i++) {
    rb = prevRow[i];
    final ra = samp;
    samp = inputBuf[i];
    diffBuf[i] = samp - ((ra + rb) >> 1);
  }

  if (cinfo.restartInterval != 0) {
    if (--losslessc.restartRowsToGo[ci] == 0) {
      _resetPredictor(cinfo, ci);
    }
  }
}

/// Differencer for the first row in a scan or restart interval.  The first
/// sample in the row is differenced using the special predictor constant
/// x = 2^(P-Pt-1).  The rest of the samples are differenced using the
/// 1-D horizontal predictor (1).
void jpegDifferenceFirstRow(JpegCompress cinfo, int ci, JSampRow inputBuf,
    JSampRow prevRow, List<int> diffBuf, int width) {
  final losslessc = _getLossless(cinfo);
  final err = cinfo.err as JpegErrorMgr;
  var restart = false;

  var samp = inputBuf[0];
  diffBuf[0] = samp - (1 << (cinfo.dataPrecision - cinfo.al - 1));
  for (var i = 1; i < width; i++) {
    final ra = samp;
    samp = inputBuf[i];
    diffBuf[i] = samp - ra;
  }

  // Account for restart interval (no-op if not using restarts).
  if (cinfo.restartInterval != 0) {
    if (--losslessc.restartRowsToGo[ci] == 0) {
      _resetPredictor(cinfo, ci);
      restart = true;
    }
  }

  // Now that we have differenced the first row, we want to use the
  // differencer that corresponds to the predictor specified in the
  // scan header.
  //
  // Note that we don't do this if we have just reset the predictor
  // for a new restart interval.
  if (!restart) {
    switch (cinfo.ss) {
      case 1:
        losslessc.predictDifference[ci] = jpegDifference1;
        break;
      case 2:
        losslessc.predictDifference[ci] = jpegDifference2;
        break;
      case 3:
        losslessc.predictDifference[ci] = jpegDifference3;
        break;
      case 4:
        losslessc.predictDifference[ci] = jpegDifference4;
        break;
      case 5:
        losslessc.predictDifference[ci] = jpegDifference5;
        break;
      case 6:
        losslessc.predictDifference[ci] = jpegDifference6;
        break;
      case 7:
        losslessc.predictDifference[ci] = jpegDifference7;
        break;
      default:
        errexit(err, JMessageCode.jerrBadProgression);
    }
  }
}

/// Reset predictor at the start of a pass or restart interval.
void _resetPredictor(JpegCompress cinfo, int ci) {
  final losslessc = _getLossless(cinfo);

  // Initialize restart counter.
  losslessc.restartRowsToGo[ci] =
      cinfo.restartInterval ~/ cinfo.mcusPerRow;

  // Set difference function to first row function.
  losslessc.predictDifference[ci] = jpegDifferenceFirstRow;
}

// ============================================================
// Sample downscaling by 2^Pt
// ============================================================

void _simpleDownscale(
    JpegCompress cinfo, JSampRow inputBuf, JSampRow outputBuf, int width) {
  for (var i = 0; i < width; i++) {
    outputBuf[i] = inputBuf[i] >> cinfo.al;
  }
}

void _noscale(
    JpegCompress cinfo, JSampRow inputBuf, JSampRow outputBuf, int width) {
  for (var i = 0; i < width; i++) {
    outputBuf[i] = inputBuf[i];
  }
}

// ============================================================
// start_pass_lossless
// ============================================================

/// Initialize for a processing pass.
void startPassLosslessC(JpegCompress cinfo) {
  final losslessc = _getLossless(cinfo);
  final err = cinfo.err as JpegErrorMgr;

  // Set scaler function based on Pt.
  if (cinfo.al != 0) {
    losslessc.scalerScale = _simpleDownscale;
  } else {
    losslessc.scalerScale = _noscale;
  }

  // Check that the restart interval is an integer multiple of the number
  // of MCUs in an MCU row.
  if (cinfo.restartInterval % cinfo.mcusPerRow != 0) {
    errexit2(err, JMessageCode.jerrBadRestart, cinfo.restartInterval,
        cinfo.mcusPerRow);
  }

  // Set predictors for start of pass.
  for (var ci = 0; ci < cinfo.numComponents; ci++) {
    _resetPredictor(cinfo, ci);
  }
}

// ============================================================
// jinit_lossless_compressor
// ============================================================

/// Initialize the lossless compressor.
void jinitLosslessCompressor(JpegCompress cinfo) {
  final err = cinfo.err as JpegErrorMgr;

  // Lossless JPEG images can have 2 to 16 bits per sample.
  if (cinfo.dataPrecision > 16 || cinfo.dataPrecision < 2) {
    errexit1(err, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  final losslessc = JpegLosslessCompressor();
  cinfo.fdct = losslessc;
  losslessc.startPass = startPassLosslessC;
}
