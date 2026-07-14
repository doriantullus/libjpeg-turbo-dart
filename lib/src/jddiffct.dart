// jddiffct.dart
//
// Dart port of jddiffct.c.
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
// This file contains the [un]difference buffer controller for decompression.
// This controller is the top level of the lossless JPEG decompressor proper.
// The difference buffer lies between the entropy decoding and
// prediction/undifferencing steps.  The undifference buffer lies between the
// prediction/undifferencing and scaling steps.
//
// In buffered-image mode, this controller is the interface between
// input-oriented processing and output-oriented processing.

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jutils.dart';
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jcdiffct.dart';

// ============================================================
// DDiffController — private buffer controller for decompression
// ============================================================

/// Private buffer controller object for lossless decompression.
///
/// Mirrors the C `my_diff_controller` struct from jddiffct.c.
class DDiffController extends JpegDCoefController {
  /// Counts MCUs processed in current row.
  int mcuCtr = 0;

  /// MCU rows left in this restart interval.
  int restartRowsToGo = 0;

  /// Counts MCU rows within iMCU row.
  int mcuVertOffset = 0;

  /// Number of such rows needed.
  int mcuRowsPerImcuRow = 0;

  /// iMCU row of differences (per component).
  final List<List<List<int>>> diffBuf = List<List<List<int>>>.generate(
    maxComponents,
    (_) => <List<int>>[],
  );

  /// iMCU row of undifferenced samples (per component).
  final List<List<List<int>>> undiffBuf = List<List<List<int>>>.generate(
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
// start_iMCU_row — reset within-iMCU-row counters (input side)
// ============================================================

/// Reset within-iMCU-row counters for a new row (input side).
void _startImcuRow(JpegDecompress cinfo) {
  final diff = cinfo.coef as DDiffController;

  // In an interleaved scan, an MCU row is the same as an iMCU row.
  // In a noninterleaved scan, an iMCU row has v_samp_factor MCU rows.
  // But at the bottom of the image, process only what's left.
  if (cinfo.compsInScan > 1) {
    diff.mcuRowsPerImcuRow = 1;
  } else {
    if (cinfo.inputImcuRow < cinfo.totalImcuRows - 1) {
      diff.mcuRowsPerImcuRow = cinfo.curCompInfo[0].vSampFactor;
    } else {
      diff.mcuRowsPerImcuRow = cinfo.curCompInfo[0].lastRowHeight;
    }
  }

  diff.mcuCtr = 0;
  diff.mcuVertOffset = 0;
}

// ============================================================
// start_input_pass — initialize for an input processing pass
// ============================================================

/// Initialize for an input processing pass (decompression difference controller).
void startInputPass(JpegDecompress cinfo) {
  final diff = cinfo.coef as DDiffController;

  // Because it is hitching a ride on the jpeg_inverse_dct struct,
  // start_pass_lossless() will be called at the start of the output pass.
  // This ensures that it will be called at the start of the input pass as
  // well.
  cinfo.idct?.startPass?.call(cinfo);

  // Check that the restart interval is an integer multiple of the number
  // of MCUs in an MCU row.
  if (cinfo.restartInterval % cinfo.mcusPerRow != 0) {
    throw JpegError(
      'Bad restart interval: ${cinfo.restartInterval} not divisible by ${cinfo.mcusPerRow}',
      JMessageCode.jerrBadRestart,
    );
  }

  // Initialize restart counter.
  diff.restartRowsToGo = cinfo.restartInterval ~/ cinfo.mcusPerRow;

  cinfo.inputImcuRow = 0;
  _startImcuRow(cinfo);
}

// ============================================================
// process_restart — check for restart marker & resynchronize
// ============================================================

/// Check for a restart marker & resynchronize decoder, undifferencer.
/// Returns `false` if must suspend.
bool processRestart(JpegDecompress cinfo) {
  final diff = cinfo.coef as DDiffController;

  if (!cinfo.entropy!.processRestart!(cinfo)) {
    return false;
  }

  cinfo.idct?.startPass?.call(cinfo);

  // Reset restart counter.
  diff.restartRowsToGo = cinfo.restartInterval ~/ cinfo.mcusPerRow;

  return true;
}

// ============================================================
// start_output_pass — initialize for an output processing pass
// ============================================================

/// Initialize for an output processing pass.
void startOutputPass(JpegDecompress cinfo) {
  cinfo.outputImcuRow = 0;
}

// ============================================================
// decompress_data — decompress and return data (single-pass)
// ============================================================

/// Decompress and return some data in the supplied buffer.
///
/// Always attempts to emit one fully interleaved MCU row ("iMCU" row).
/// Input and output must run in lockstep since we have only a one-MCU buffer.
///
/// Return value is [jpegRowCompleted], [jpegScanCompleted], or [jpegSuspended].
///
/// [outputBuf] contains a plane for each component in image, which we index
/// according to the component's SOF position.
int decompressData(JpegDecompress cinfo, JSampImage outputBuf) {
  final diff = cinfo.coef as DDiffController;
  final losslessd = cinfo.idct as JpegLosslessDecompressor;
  final lastImcuRow = cinfo.totalImcuRows - 1;

  // Loop to process as much as one whole iMCU row.
  for (
    var yoffset = diff.mcuVertOffset;
    yoffset < diff.mcuRowsPerImcuRow;
    yoffset++
  ) {
    // Process restart marker if needed; may have to suspend.
    if (cinfo.restartInterval != 0 && diff.restartRowsToGo == 0) {
      if (!processRestart(cinfo)) {
        return jpegSuspended;
      }
    }

    final mcuColNum = diff.mcuCtr;
    // Try to fetch an MCU row (or remaining portion of suspended MCU row).
    final mcuCount = cinfo.entropy!.decodeMcus!(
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
      return jpegSuspended;
    }

    // Account for restart interval (no-op if not using restarts).
    if (cinfo.restartInterval != 0) {
      diff.restartRowsToGo--;
    }

    // Completed an MCU row, but perhaps not an iMCU row.
    diff.mcuCtr = 0;
  }

  // Undifference and scale each scanline of the disassembled MCU row
  // separately.  We do not process dummy samples at the end of a scanline
  // or dummy rows at the end of the image.
  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    final compi = compptr.componentIndex;
    var prevRow = compptr.vSampFactor - 1;
    final maxRow = (cinfo.inputImcuRow == lastImcuRow
        ? compptr.lastRowHeight
        : compptr.vSampFactor);
    for (var row = 0; row < maxRow; prevRow = row, row++) {
      losslessd.predictUndifference[compi]!(
        cinfo,
        compi,
        diff.diffBuf[compi][row],
        diff.undiffBuf[compi][prevRow],
        diff.undiffBuf[compi][row],
        compptr.widthInBlocks,
      );
      losslessd.scalerScale!(
        cinfo,
        diff.undiffBuf[compi][row],
        outputBuf[compi][row],
        compptr.widthInBlocks,
      );
    }
  }

  // Completed the iMCU row, advance counters for next one.
  cinfo.inputImcuRow++;
  if (cinfo.inputImcuRow < cinfo.totalImcuRows) {
    _startImcuRow(cinfo);
    return jpegRowCompleted;
  }

  // Completed the scan.
  cinfo.inputctl?.finishInputPass?.call(cinfo);
  return jpegScanCompleted;
}

// ============================================================
// dummy_consume_data — dummy consume-input for single-pass
// ============================================================

/// Dummy consume-input routine for single-pass operation.
int dummyConsumeData(JpegDecompress cinfo) {
  return jpegSuspended; // Always indicate nothing was done.
}

// ============================================================
// consume_data — consume input data and store in full-image buffer
// ============================================================

/// Consume input data and store it in the full-image sample buffer.
///
/// We read as much as one fully interleaved MCU row ("iMCU" row) per call,
/// ie, v_samp_factor rows for each component in the scan.
/// Return value is [jpegRowCompleted], [jpegScanCompleted], or [jpegSuspended].
int consumeData(JpegDecompress cinfo) {
  final diff = cinfo.coef as DDiffController;
  // Empty placeholder rows; only the slots for components in the current
  // scan are filled below.  (Indexed by component index, as in C.)
  final buffer = List<JSampArray>.filled(maxCompsInScan, const <JSampRow>[]);

  // Align the virtual buffers for the components used in this scan.
  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    final compi = compptr.componentIndex;
    buffer[compi] = cinfo.mem!.accessVirtSarray!(
      cinfo,
      diff.wholeImage[compi]!,
      cinfo.inputImcuRow * compptr.vSampFactor,
      compptr.vSampFactor,
      true,
    );
  }

  return decompressData(cinfo, buffer);
}

// ============================================================
// output_data — output from full-image sample buffer (multi-pass)
// ============================================================

/// Output some data from the full-image sample buffer in the multi-pass case.
///
/// Always attempts to emit one fully interleaved MCU row ("iMCU" row).
/// Return value is [jpegRowCompleted], [jpegScanCompleted], or [jpegSuspended].
///
/// [outputBuf] contains a plane for each component in image.
int outputData(JpegDecompress cinfo, JSampImage outputBuf) {
  final diff = cinfo.coef as DDiffController;
  final lastImcuRow = cinfo.totalImcuRows - 1;

  // Force some input to be done if we are getting ahead of the input.
  while (cinfo.inputScanNumber < cinfo.outputScanNumber ||
      (cinfo.inputScanNumber == cinfo.outputScanNumber &&
          cinfo.inputImcuRow <= cinfo.outputImcuRow)) {
    if (cinfo.inputctl!.consumeInput!(cinfo) == jpegSuspended) {
      return jpegSuspended;
    }
  }

  // OK, output from the virtual arrays.
  for (var ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    // Align the virtual buffer for this component.
    final buffer = cinfo.mem!.accessVirtSarray!(
      cinfo,
      diff.wholeImage[ci]!,
      cinfo.outputImcuRow * compptr.vSampFactor,
      compptr.vSampFactor,
      false,
    );

    int sampRows;
    if (cinfo.outputImcuRow < lastImcuRow) {
      sampRows = compptr.vSampFactor;
    } else {
      // NB: can't use last_row_height here; it is input-side-dependent!
      sampRows = compptr.heightInBlocks % compptr.vSampFactor;
      if (sampRows == 0) sampRows = compptr.vSampFactor;
    }

    for (var row = 0; row < sampRows; row++) {
      // Copy from buffer to output (memcpy equivalent).
      for (var x = 0; x < compptr.widthInBlocks; x++) {
        outputBuf[ci][row][x] = buffer[row][x];
      }
    }
  }

  cinfo.outputImcuRow++;
  if (cinfo.outputImcuRow < cinfo.totalImcuRows) {
    return jpegRowCompleted;
  }
  return jpegScanCompleted;
}

// ============================================================
// jinit_d_diff_controller — initialize difference buffer controller
// ============================================================

/// Initialize the difference buffer controller for decompression.
///
/// [needFullBuffer] — true if a full-image virtual sample array is needed
/// (for multi-scan files).
void jinitDDiffController(JpegDecompress cinfo, bool needFullBuffer) {
  // Validate data precision.
  if (cinfo.dataPrecision > 16 || cinfo.dataPrecision < 2) {
    throw JpegError(
      'Bad precision: ${cinfo.dataPrecision}',
      JMessageCode.jerrBadPrecision,
    );
  }

  final diff = DDiffController();
  cinfo.coef = diff;
  cinfo.coef!.startInputPass = startInputPass;
  cinfo.coef!.startOutputPass = startOutputPass;

  // Create the [un]difference buffers.
  for (var ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final width = jroundUp(compptr.widthInBlocks, compptr.hSampFactor);
    diff.diffBuf[ci] = List<List<int>>.generate(
      compptr.vSampFactor,
      (_) => Int32List(width),
    );
    diff.undiffBuf[ci] = List<List<int>>.generate(
      compptr.vSampFactor,
      (_) => Int32List(width),
    );
  }

  if (needFullBuffer) {
    // Allocate a full-image virtual array for each component.
    for (var ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      final accessRows = compptr.vSampFactor;
      diff.wholeImage[ci] = cinfo.mem!.requestVirtSarray!(
        cinfo,
        jpoolImage,
        false,
        jroundUp(compptr.widthInBlocks, compptr.hSampFactor),
        jroundUp(compptr.heightInBlocks, compptr.vSampFactor),
        accessRows,
      );
    }
    cinfo.coef!.consumeData = consumeData;
    cinfo.coef!.decompressData = outputData;
  } else {
    cinfo.coef!.consumeData = dummyConsumeData;
    cinfo.coef!.decompressData = decompressData;
    diff.wholeImage[0] = null; // flag for no virtual arrays
  }
}
