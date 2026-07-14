// jcdiffct.dart
//
// Dart port of jcdiffct.c.
//
// This file was part of the Independent JPEG Group's software:
// Copyright (C) 1994-1997, Thomas G. Lane.
// Lossless JPEG Modifications:
// Copyright (C) 1999, Ken Murchison.
// libjpeg-turbo Modifications:
// Copyright (C) 2022, 2024, D. R. Commander.
// Dart port:
// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// file.
//
// This file contains the difference buffer controller for compression.
// This controller is the top level of the lossless JPEG compressor proper.
// The difference buffer lies between the prediction/differencing and entropy
// encoding steps.

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jutils.dart';
import 'jmorecfg.dart';
import 'jerror.dart';

// ============================================================
// Lossless compressor / decompressor types (from jlossls.h)
// ============================================================

/// Prediction/differencing method (compressor side).
typedef PredictDifferenceMethod =
    void Function(
      JpegCompress cinfo,
      int ci,
      JSampRow inputBuf,
      JSampRow prevRow,
      List<int> diffBuf,
      int width,
    );

/// Scaler method (compressor side).
typedef ScalerScaleMethodC =
    void Function(
      JpegCompress cinfo,
      JSampRow inputBuf,
      JSampRow outputBuf,
      int width,
    );

/// Prediction/undifferencing method (decompressor side).
typedef PredictUndifferenceMethod =
    void Function(
      JpegDecompress cinfo,
      int compIndex,
      List<int> diffBuf,
      List<int> prevRow,
      List<int> undiffBuf,
      int width,
    );

/// Scaler method (decompressor side).
typedef ScalerScaleMethodD =
    void Function(
      JpegDecompress cinfo,
      List<int> diffBuf,
      JSampRow outputBuf,
      int width,
    );

/// Lossless compressor (mirrors `jpeg_lossless_compressor` from jlossls.h).
///
/// In the C code, this struct has `struct jpeg_forward_dct` as its first
/// member (public fields).  In Dart, we extend [JpegForwardDct] to maintain
/// the subtype relationship.
class JpegLosslessCompressor extends JpegForwardDct {
  /// Per-component prediction/differencing methods.
  final List<PredictDifferenceMethod?> predictDifference =
      List<PredictDifferenceMethod?>.filled(maxComponents, null);

  /// MCU rows left in the restart interval for each component.
  final List<int> restartRowsToGo = List<int>.filled(maxComponents, 0);

  /// Sample scaling method.
  ScalerScaleMethodC? scalerScale;
}

/// Lossless decompressor (mirrors `jpeg_lossless_decompressor` from jlossls.h).
///
/// In the C code, this struct has `struct jpeg_inverse_dct` as its first
/// member (public fields).  In Dart, we extend [JpegInverseDct] to maintain
/// the subtype relationship.
class JpegLosslessDecompressor extends JpegInverseDct {
  /// Per-component prediction/undifferencing methods.
  final List<PredictUndifferenceMethod?> predictUndifference =
      List<PredictUndifferenceMethod?>.filled(maxComponents, null);

  /// Sample scaling method.
  ScalerScaleMethodD? scalerScale;
}

// ============================================================
// JDiffArray — difference buffer type
// ============================================================

/// A difference array (2D): array of difference rows.
typedef JDiffArray = List<List<int>>;

/// A difference image: per-component array of JDiffArray.
typedef JDiffImage = List<JDiffArray>;

// ============================================================
// CDiffController — private buffer controller for compression
// ============================================================

/// Private buffer controller object for lossless compression.
///
/// Mirrors the C `my_diff_controller` struct from jcdiffct.c.
class CDiffController extends JpegCCoefController {
  /// iMCU row number within image.
  int imcuRowNum = 0;

  /// Counts MCUs processed in current row.
  int mcuCtr = 0;

  /// Counts MCU rows within iMCU row.
  int mcuVertOffset = 0;

  /// Number of MCU rows needed per iMCU row.
  int mcuRowsPerImcuRow = 0;

  /// Row of point-transformed samples (per component).
  final List<JSampRow> curRow = List<JSampRow>.generate(
    maxComponents,
    (_) => <int>[],
  );

  /// Previous row of point-transformed samples (per component).
  final List<JSampRow> prevRow = List<JSampRow>.generate(
    maxComponents,
    (_) => <int>[],
  );

  /// iMCU row of differences (per component).
  final List<JDiffArray> diffBuf = List<JDiffArray>.generate(
    maxComponents,
    (_) => <List<int>>[],
  );

  /// In multi-pass modes, virtual sample array for each component.
  final List<JvirtSarrayPtr?> wholeImage = List<JvirtSarrayPtr?>.filled(
    maxComponents,
    null,
  );
}

// ============================================================
// start_iMCU_row — reset within-iMCU-row counters
// ============================================================

/// Reset within-iMCU-row counters for a new row.
void _startImcuRow(JpegCompress cinfo) {
  final diff = cinfo.coef as CDiffController;

  // In an interleaved scan, an MCU row is the same as an iMCU row.
  // In a noninterleaved scan, an iMCU row has v_samp_factor MCU rows.
  // But at the bottom of the image, process only what's left.
  if (cinfo.compsInScan > 1) {
    diff.mcuRowsPerImcuRow = 1;
  } else {
    if (diff.imcuRowNum < cinfo.totalImcuRows - 1) {
      diff.mcuRowsPerImcuRow = cinfo.curCompInfo[0].vSampFactor;
    } else {
      diff.mcuRowsPerImcuRow = cinfo.curCompInfo[0].lastRowHeight;
    }
  }

  diff.mcuCtr = 0;
  diff.mcuVertOffset = 0;
}

// ============================================================
// start_pass_diff — initialize for a processing pass
// ============================================================

/// Initialize for a processing pass (compression difference controller).
void startPassDiff(JpegCompress cinfo, JBufMode passMode) {
  final diff = cinfo.coef as CDiffController;

  // Because it is hitching a ride on the jpeg_forward_dct struct,
  // start_pass_lossless() will be called at the start of the initial pass.
  // This ensures that it will be called at the start of the Huffman
  // optimization and output passes as well.
  if (passMode == JBufMode.crankDest) {
    cinfo.fdct?.startPass?.call(cinfo);
  }

  diff.imcuRowNum = 0;
  _startImcuRow(cinfo);

  switch (passMode) {
    case JBufMode.passThru:
      if (diff.wholeImage[0] != null) {
        throw JpegError('Bad buffer mode', JMessageCode.jerrBadBufferMode);
      }
      cinfo.coef!.compressData = compressData;
      break;
    case JBufMode.saveAndPass:
      if (diff.wholeImage[0] == null) {
        throw JpegError('Bad buffer mode', JMessageCode.jerrBadBufferMode);
      }
      cinfo.coef!.compressData = compressFirstPass;
      break;
    case JBufMode.crankDest:
      if (diff.wholeImage[0] == null) {
        throw JpegError('Bad buffer mode', JMessageCode.jerrBadBufferMode);
      }
      cinfo.coef!.compressData = compressOutput;
      break;
    default:
      throw JpegError('Bad buffer mode', JMessageCode.jerrBadBufferMode);
  }
}

// ============================================================
// compress_data — process data in the single-pass case
// ============================================================

/// Process some data in the single-pass case.
///
/// We process the equivalent of one fully interleaved MCU row ("iMCU" row)
/// per call, ie, v_samp_factor rows for each component in the image.
/// Returns `true` if the iMCU row is completed, `false` if suspended.
///
/// [inputBuf] contains a plane for each component in image, which we index
/// according to the component's SOF position.
bool compressData(JpegCompress cinfo, JSampImage? inputBuf) {
  final diff = cinfo.coef as CDiffController;
  final losslessc = cinfo.fdct as JpegLosslessCompressor;
  final lastImcuRow = cinfo.totalImcuRows - 1;

  // Loop to write as much as one whole iMCU row.
  for (
    var yoffset = diff.mcuVertOffset;
    yoffset < diff.mcuRowsPerImcuRow;
    yoffset++
  ) {
    var mcuColNum = diff.mcuCtr;

    // Scale and predict each scanline of the MCU row separately.
    //
    // Note: We only do this if we are at the start of an MCU row, ie,
    // we don't want to reprocess a row suspended by the output.
    if (mcuColNum == 0) {
      for (var ci = 0; ci < cinfo.compsInScan; ci++) {
        final compptr = cinfo.curCompInfo[ci];
        final compi = compptr.componentIndex;
        int sampRows;
        if (diff.imcuRowNum < lastImcuRow) {
          sampRows = compptr.vSampFactor;
        } else {
          // NB: can't use last_row_height here, since may not be set!
          sampRows = compptr.heightInBlocks % compptr.vSampFactor;
          if (sampRows == 0) {
            sampRows = compptr.vSampFactor;
          } else {
            // Fill dummy difference rows at the bottom edge with zeros,
            // which will encode to the smallest amount of data.
            for (
              var sampRow = sampRows;
              sampRow < compptr.vSampFactor;
              sampRow++
            ) {
              final width = jroundUp(
                compptr.widthInBlocks,
                compptr.hSampFactor,
              );
              for (var x = 0; x < width; x++) {
                diff.diffBuf[compi][sampRow][x] = 0;
              }
            }
          }
        }
        final sampsAcross = compptr.widthInBlocks;

        for (var sampRow = 0; sampRow < sampRows; sampRow++) {
          losslessc.scalerScale!(
            cinfo,
            inputBuf![compi][sampRow],
            diff.curRow[compi],
            sampsAcross,
          );
          losslessc.predictDifference[compi]!(
            cinfo,
            compi,
            diff.curRow[compi],
            diff.prevRow[compi],
            diff.diffBuf[compi][sampRow],
            sampsAcross,
          );
          // Swap cur and prev rows
          final temp = diff.curRow[compi];
          diff.curRow[compi] = diff.prevRow[compi];
          diff.prevRow[compi] = temp;
        }
      }
    }

    // Try to write the MCU row (or remaining portion of suspended MCU row).
    final mcuCount = cinfo.entropy!.encodeMcus!(
      cinfo,
      diff.diffBuf,
      yoffset,
      mcuColNum,
      cinfo.mcusPerRow - mcuColNum,
    );
    if (mcuCount != cinfo.mcusPerRow - mcuColNum) {
      // Suspension forced; update state counters and exit.
      diff.mcuVertOffset = yoffset;
      diff.mcuCtr += mcuCount;
      return false;
    }

    // Completed an MCU row, but perhaps not an iMCU row.
    diff.mcuCtr = 0;
  }

  // Completed the iMCU row, advance counters for next one.
  diff.imcuRowNum++;
  _startImcuRow(cinfo);
  return true;
}

// ============================================================
// compress_first_pass — first pass of multi-pass case
// ============================================================

/// Process some data in the first pass of a multi-pass case.
///
/// We process the equivalent of one fully interleaved MCU row ("iMCU" row)
/// per call, ie, v_samp_factor rows for each component in the image.
/// This amount of data is read from the source buffer and saved into the
/// virtual arrays.
///
/// We must also emit the data to the compressor.  This is conveniently done
/// by calling [compressOutput] after we've loaded the current strip of the
/// virtual arrays.
bool compressFirstPass(JpegCompress cinfo, JSampImage? inputBuf) {
  final diff = cinfo.coef as CDiffController;
  final lastImcuRow = cinfo.totalImcuRows - 1;

  for (var ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];

    // Align the virtual buffer for this component.
    final buffer = cinfo.mem!.accessVirtSarray!(
      cinfo,
      diff.wholeImage[ci]!,
      diff.imcuRowNum * compptr.vSampFactor,
      compptr.vSampFactor,
      true,
    );

    // Count non-dummy sample rows in this iMCU row.
    int sampRows;
    if (diff.imcuRowNum < lastImcuRow) {
      sampRows = compptr.vSampFactor;
    } else {
      // NB: can't use last_row_height here, since may not be set!
      sampRows = compptr.heightInBlocks % compptr.vSampFactor;
      if (sampRows == 0) sampRows = compptr.vSampFactor;
    }
    final sampsAcross = compptr.widthInBlocks;

    // Perform point transform scaling and prediction/differencing for all
    // non-dummy rows in this iMCU row.  Each call on these functions
    // processes a complete row of samples.
    for (var sampRow = 0; sampRow < sampRows; sampRow++) {
      // Copy input to buffer (memcpy equivalent).
      for (var x = 0; x < sampsAcross; x++) {
        buffer[sampRow][x] = inputBuf![ci][sampRow][x];
      }
    }
  }

  // NB: compress_output will increment iMCU_row_num if successful.
  // A suspension return will result in redoing all the work above next time.

  // Emit data to the compressor, sharing code with subsequent passes.
  return compressOutput(cinfo, inputBuf);
}

// ============================================================
// compress_output — subsequent passes of multi-pass case
// ============================================================

/// Process some data in subsequent passes of a multi-pass case.
///
/// We process the equivalent of one fully interleaved MCU row ("iMCU" row)
/// per call, ie, v_samp_factor rows for each component in the scan.
/// The data is obtained from the virtual arrays and fed to the compressor.
/// Returns `true` if the iMCU row is completed, `false` if suspended.
///
/// [inputBuf] is ignored; it is likely to be a null pointer.
bool compressOutput(JpegCompress cinfo, JSampImage? inputBuf) {
  final diff = cinfo.coef as CDiffController;
  final buffer = List<JSampArray>.generate(maxCompsInScan, (_) => <JSampRow>[]);

  // Align the virtual buffers for the components used in this scan.
  // NB: during first pass, this is safe only because the buffers will
  // already be aligned properly, so jmemmgr.c won't need to do any I/O.
  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    final compi = compptr.componentIndex;
    buffer[compi] = cinfo.mem!.accessVirtSarray!(
      cinfo,
      diff.wholeImage[compi]!,
      diff.imcuRowNum * compptr.vSampFactor,
      compptr.vSampFactor,
      false,
    );
  }

  return compressData(cinfo, buffer);
}

// ============================================================
// jinit_c_diff_controller — initialize difference buffer controller
// ============================================================

/// Initialize the difference buffer controller for compression.
///
/// [needFullBuffer] — true if a full-image virtual sample array is needed
/// (for Huffman optimization or multi-scan files).
void jinitCDiffController(JpegCompress cinfo, bool needFullBuffer) {
  // Validate data precision.
  if (cinfo.dataPrecision > 16 || cinfo.dataPrecision < 2) {
    throw JpegError(
      'Bad precision: ${cinfo.dataPrecision}',
      JMessageCode.jerrBadPrecision,
    );
  }

  final diff = CDiffController();
  cinfo.coef = diff;
  cinfo.coef!.startPass = startPassDiff;

  // Create the prediction row buffers.
  for (var ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final width = jroundUp(compptr.widthInBlocks, compptr.hSampFactor);
    diff.curRow[ci] = Int32List(width);
    diff.prevRow[ci] = Int32List(width);
  }

  // Create the difference buffer (prefill with zeros).
  for (var ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final width = jroundUp(compptr.widthInBlocks, compptr.hSampFactor);
    diff.diffBuf[ci] = List<List<int>>.generate(
      compptr.vSampFactor,
      (_) => Int32List(width),
    );
  }

  // Create the sample buffer if needed.
  if (needFullBuffer) {
    // Allocate a full-image virtual array for each component, padded to a
    // multiple of samp_factor differences in each direction.
    for (var ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      diff.wholeImage[ci] = cinfo.mem!.requestVirtSarray!(
        cinfo,
        jpoolImage,
        false,
        jroundUp(compptr.widthInBlocks, compptr.hSampFactor),
        jroundUp(compptr.heightInBlocks, compptr.vSampFactor),
        compptr.vSampFactor,
      );
    }
  } else {
    diff.wholeImage[0] = null; // flag for no virtual arrays
  }
}
