/*
 * jcmainct.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2022, 2024, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains the main buffer controller for compression.
 * The main buffer lies between the pre-processor and the JPEG
 * compressor proper; it holds downsampled data in the JPEG colorspace.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';

// ============================================================
// Private buffer controller object
// ============================================================

class _MyMainController extends JpegCMainController {
  /// number of current iMCU row
  int curImcuRow = 0;

  /// counts row groups received in iMCU row
  int rowgroupCtr = 0;

  /// remember if we suspended output
  bool suspended = false;

  /// current operating mode
  JBufMode? passMode;

  /// If using just a strip buffer, this points to the entire set of buffers
  /// (we allocate one for each component).  In the full-image case, this
  /// points to the currently accessible strips of the virtual arrays.
  List<JSampArray> buffer = List<JSampArray>.filled(maxComponents, []);
}

_MyMainController _getMain(JpegCompress cinfo) =>
    cinfo.main as _MyMainController;

// ============================================================
// start_pass_main — initialize for a processing pass
// ============================================================

void _startPassMain(JpegCompress cinfo, JBufMode passMode) {
  final mainPtr = _getMain(cinfo);

  // Do nothing in raw-data mode.
  if (cinfo.rawDataIn) return;

  if (passMode != JBufMode.passThru) {
    errexit(cinfo, JMessageCode.jerrBadBufferMode);
  }

  mainPtr.curImcuRow = 0; // initialize counters
  mainPtr.rowgroupCtr = 0;
  mainPtr.suspended = false;
  mainPtr.passMode = passMode; // save mode for use by process_data
  mainPtr.processData = _processDataSimpleMain;
}

// ============================================================
// process_data_simple_main — process some data (simple pass-through)
// ============================================================

/// Process some data.
/// This routine handles the simple pass-through mode,
/// where we have only a strip buffer.
void _processDataSimpleMain(
  JpegCompress cinfo,
  JSampArray inputBuf,
  List<int> inRowCtr,
  int inRowsAvail,
) {
  final mainPtr = _getMain(cinfo);
  int dataUnit = cinfo.master!.lossless ? 1 : dctSize;

  while (mainPtr.curImcuRow < cinfo.totalImcuRows) {
    // Read input data if we haven't filled the main buffer yet
    if (mainPtr.rowgroupCtr < dataUnit) {
      final rgCtr = [mainPtr.rowgroupCtr];
      cinfo.prep!.preProcessData!(
        cinfo,
        inputBuf,
        inRowCtr,
        inRowsAvail,
        mainPtr.buffer,
        rgCtr,
        dataUnit,
      );
      mainPtr.rowgroupCtr = rgCtr[0];
    }

    // If we don't have a full iMCU row buffered, return to application for
    // more data.  Note that preprocessor will always pad to fill the iMCU row
    // at the bottom of the image.
    if (mainPtr.rowgroupCtr != dataUnit) return;

    // Send the completed row to the compressor
    if (!cinfo.coef!.compressData!(cinfo, mainPtr.buffer)) {
      // If compressor did not consume the whole row, then we must need to
      // suspend processing and return to the application.  In this situation
      // we pretend we didn't yet consume the last input row; otherwise, if
      // it happened to be the last row of the image, the application would
      // think we were done.
      if (!mainPtr.suspended) {
        inRowCtr[0]--;
        mainPtr.suspended = true;
      }
      return;
    }

    // We did finish the row.  Undo our little suspension hack if a previous
    // call suspended; then mark the main buffer empty.
    if (mainPtr.suspended) {
      inRowCtr[0]++;
      mainPtr.suspended = false;
    }
    mainPtr.rowgroupCtr = 0;
    mainPtr.curImcuRow++;
  }
}

// ============================================================
// Initialize main buffer controller.
// ============================================================

void jinitCMainController(JpegCompress cinfo, bool needFullBuffer) {
  final mainPtr = _MyMainController();
  cinfo.main = mainPtr;
  mainPtr.startPass = _startPassMain;

  // We don't need to create a buffer in raw-data mode.
  if (cinfo.rawDataIn) return;

  // Create the buffer.  It holds downsampled data, so each component
  // may be of a different size.
  if (needFullBuffer) {
    errexit(cinfo, JMessageCode.jerrBadBufferMode);
  } else {
    // Allocate a strip buffer for each component
    int dataUnit = cinfo.master!.lossless ? 1 : dctSize;
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      mainPtr.buffer[ci] = cinfo.mem!.allocSarray!(
        cinfo,
        jpoolImage,
        compptr.widthInBlocks * dataUnit,
        compptr.vSampFactor * dataUnit,
      );
    }
  }
}
