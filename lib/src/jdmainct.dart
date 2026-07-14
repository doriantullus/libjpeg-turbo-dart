/*
 * jdmainct.dart
 *
 * Dart port of jdmainct.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2010, 2016, 2022, 2024, 2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains the main buffer controller for decompression.
 * The main buffer lies between the JPEG decompressor proper and the
 * post-processor; it holds downsampled data in the JPEG colorspace.
 *
 * Note that this code is bypassed in raw-data mode, since the application
 * supplies the equivalent of the main buffer in that case.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';

// ============================================================
// Context state values
// ============================================================

const int ctxPrepareForImcu = 0;
const int ctxProcessImcu = 1;
const int ctxPostponedRow = 2;

// ============================================================
// Private main controller state (mirrors my_main_controller)
// ============================================================

class MyMainController extends JpegDMainController {
  /// Pointer to allocated workspace (M or M+2 row groups)
  List<JSampArray> buffer = List<JSampArray>.filled(maxComponents, []);

  /// Have we gotten an iMCU row from decoder?
  bool bufferFull = false;

  /// Counts row groups output to postprocessor
  int rowgroupCtr = 0;

  // Remaining fields are only used in the context case.

  /// Pointers to weird pointer lists (two sets)
  List<List<JSampArray>> xbuffer = List.generate(2, (_) => []);

  /// Indicates which pointer set is now in use
  int whichptr = 0;

  /// Process_data state machine status
  int contextState = ctxPrepareForImcu;

  /// Row groups available to postprocessor
  int rowgroupsAvail = 0;

  /// Counts iMCU rows to detect image top/bot
  int imcuRowCtr = 0;
}

// ============================================================
// alloc_funny_pointers
// ============================================================

// NOTE on indexing: the C code offsets each xbuffer pointer list by one row
// group so that context rows live at negative indices (-rgroup .. -1) and
// index 0 is the first real data row.  Dart lists cannot be indexed
// negatively, so here index 0 is the first context row and index rgroup is
// the first real data row.  In other words:  dartIndex = cIndex + rgroup.
// Consumers that use C data-relative indexing (the coefficient controller's
// decompress_data, which writes rows starting at data row 0) are handed a
// per-call sublist view starting at index rgroup; the upsampler receives the
// full list and applies the row-group offset itself (see sepUpsample).

void _allocFunnyPointers(JpegDecompress cinfo) {
  final mainPtr = cinfo.main as MyMainController;
  final m = cinfo.minDctHScaledSize;

  // Get top-level space for component array pointers.
  mainPtr.xbuffer[0] = List<JSampArray>.filled(cinfo.numComponents, []);
  mainPtr.xbuffer[1] = List<JSampArray>.filled(cinfo.numComponents, []);

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final rgroup =
        (compptr.vSampFactor * compptr.dctVScaledSize) ~/
        cinfo.minDctVScaledSize;

    // Get space for pointer lists — M+4 row groups in each list
    // (1 leading context row group + M+2 data row groups + 1 trailing).
    mainPtr.xbuffer[0][ci] = List<JSampRow>.filled(rgroup * (m + 4), []);
    mainPtr.xbuffer[1][ci] = List<JSampRow>.filled(rgroup * (m + 4), []);
  }
}

// ============================================================
// make_funny_pointers
// ============================================================

void _makeFunnyPointers(JpegDecompress cinfo) {
  final mainPtr = cinfo.main as MyMainController;
  final m = cinfo.minDctHScaledSize;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final rgroup =
        (compptr.vSampFactor * compptr.dctVScaledSize) ~/
        cinfo.minDctVScaledSize;
    final xbuf0 = mainPtr.xbuffer[0][ci];
    final xbuf1 = mainPtr.xbuffer[1][ci];
    final buf = mainPtr.buffer[ci];

    // First copy the workspace pointers as-is.
    // (Data rows start at index rgroup; see indexing note above.)
    for (int i = 0; i < rgroup * (m + 2); i++) {
      xbuf0[rgroup + i] = buf[i];
      xbuf1[rgroup + i] = buf[i];
    }

    // In the second list, put the last four row groups in swapped order
    for (int i = 0; i < rgroup * 2; i++) {
      xbuf1[rgroup + rgroup * (m - 2) + i] = buf[rgroup * m + i];
      xbuf1[rgroup + rgroup * m + i] = buf[rgroup * (m - 2) + i];
    }

    // The wraparound pointers at top and bottom will be filled later
    // (see _setWraparoundPointers).  Initially we want the "above" pointers
    // to duplicate the first actual data line.  This only needs to happen
    // in xbuffer[0].
    for (int i = 0; i < rgroup; i++) {
      xbuf0[i] = xbuf0[rgroup];
    }
  }
}

// ============================================================
// set_wraparound_pointers
// ============================================================

void _setWraparoundPointers(JpegDecompress cinfo) {
  final mainPtr = cinfo.main as MyMainController;
  final m = cinfo.minDctHScaledSize;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final rgroup =
        (compptr.vSampFactor * compptr.dctVScaledSize) ~/
        cinfo.minDctVScaledSize;
    final xbuf0 = mainPtr.xbuffer[0][ci];
    final xbuf1 = mainPtr.xbuffer[1][ci];

    for (int i = 0; i < rgroup; i++) {
      // "Above" context rows point at the last data row group
      // (C: xbuf[i - rgroup] = xbuf[rgroup * (M + 1) + i]).
      xbuf0[i] = xbuf0[rgroup + rgroup * (m + 1) + i];
      xbuf1[i] = xbuf1[rgroup + rgroup * (m + 1) + i];
      // "Below" context rows point at the first data row group
      // (C: xbuf[rgroup * (M + 2) + i] = xbuf[i]).
      xbuf0[rgroup + rgroup * (m + 2) + i] = xbuf0[rgroup + i];
      xbuf1[rgroup + rgroup * (m + 2) + i] = xbuf1[rgroup + i];
    }
  }
}

/// Public wrapper for [_setWraparoundPointers]: jpeg_skip_scanlines()
/// (jdapistd.c) adjusts the context-mode buffer pointers directly.
void setWraparoundPointers(JpegDecompress cinfo) =>
    _setWraparoundPointers(cinfo);

// ============================================================
// set_bottom_pointers
// ============================================================

void _setBottomPointers(JpegDecompress cinfo) {
  final mainPtr = cinfo.main as MyMainController;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final imcuHeight = compptr.vSampFactor * compptr.dctVScaledSize;
    final rgroup = imcuHeight ~/ cinfo.minDctVScaledSize;

    // Count nondummy sample rows remaining for this component
    int rowsLeft = compptr.downsampledHeight % imcuHeight;
    if (rowsLeft == 0) rowsLeft = imcuHeight;

    // Count nondummy row groups
    if (ci == 0) {
      mainPtr.rowgroupsAvail = (rowsLeft - 1) ~/ rgroup + 1;
    }

    // Duplicate the last real sample row rgroup*2 times; this pads out the
    // last partial rowgroup and ensures at least one full rowgroup of
    // context.  (Data rows start at index rgroup; see indexing note above.)
    final xbuf = mainPtr.xbuffer[mainPtr.whichptr][ci];
    for (int i = 0; i < rgroup * 2; i++) {
      xbuf[rgroup + rowsLeft + i] = xbuf[rgroup + rowsLeft - 1];
    }
  }
}

// ============================================================
// start_pass_main
// ============================================================

/// Initialize for a processing pass.
void _startPassMain(JpegDecompress cinfo, JBufMode passMode) {
  final mainPtr = cinfo.main as MyMainController;

  switch (passMode) {
    case JBufMode.passThru:
      if (cinfo.upsample!.needContextRows) {
        mainPtr.processData = _processDataContextMain;
        _makeFunnyPointers(cinfo);
        mainPtr.whichptr = 0;
        mainPtr.contextState = ctxPrepareForImcu;
        mainPtr.imcuRowCtr = 0;
      } else {
        mainPtr.processData = _processDataSimpleMain;
      }
      mainPtr.bufferFull = false;
      mainPtr.rowgroupCtr = 0;
      break;
    case JBufMode.crankDest:
      // For last pass of 2-pass quantization, just crank the postprocessor
      mainPtr.processData = _processDataCrankPost;
      break;
    default:
      errexit(cinfo, JMessageCode.jerrBadBufferMode);
  }
}

// ============================================================
// process_data_simple_main
// ============================================================

/// Process some data — simple case with no context needed.
void _processDataSimpleMain(
  JpegDecompress cinfo,
  JSampArray outputBuf,
  List<int> outRowCtr,
  int outRowsAvail,
) {
  final mainPtr = cinfo.main as MyMainController;

  // Read input data if we haven't filled the main buffer yet
  if (!mainPtr.bufferFull) {
    if (cinfo.coef!.decompressData!(cinfo, mainPtr.buffer) == jpegSuspended) {
      return; // suspension forced, can do nothing more
    }
    mainPtr.bufferFull = true;
  }

  // There are always min_DCT_scaled_size row groups in an iMCU row.
  final rowgroupsAvail = cinfo.minDctHScaledSize;

  // Feed the postprocessor
  final rowgroupCtr = [mainPtr.rowgroupCtr];
  cinfo.post!.postData!(
    cinfo,
    mainPtr.buffer,
    rowgroupCtr,
    rowgroupsAvail,
    outputBuf,
    outRowCtr,
    outRowsAvail,
  );

  // Update rowgroup counter from the list
  mainPtr.rowgroupCtr = rowgroupCtr[0];

  // Has postprocessor consumed all the data yet?
  if (mainPtr.rowgroupCtr >= rowgroupsAvail) {
    mainPtr.bufferFull = false;
    mainPtr.rowgroupCtr = 0;
  }
}

// ============================================================
// process_data_context_main
// ============================================================

/// Process some data — case where context rows must be provided.
void _processDataContextMain(
  JpegDecompress cinfo,
  JSampArray outputBuf,
  List<int> outRowCtr,
  int outRowsAvail,
) {
  final mainPtr = cinfo.main as MyMainController;

  // Read input data if we haven't filled the main buffer yet.
  // The coefficient controller writes rows using data-relative indexing,
  // so give it views that skip the leading context row group.
  if (!mainPtr.bufferFull) {
    final dataView = <JSampArray>[
      for (int ci = 0; ci < cinfo.numComponents; ci++)
        mainPtr.xbuffer[mainPtr.whichptr][ci].sublist(
          (cinfo.compInfo[ci].vSampFactor *
                  cinfo.compInfo[ci].dctVScaledSize) ~/
              cinfo.minDctVScaledSize,
        ),
    ];
    if (cinfo.coef!.decompressData!(cinfo, dataView) == jpegSuspended) {
      return; // suspension forced, can do nothing more
    }
    mainPtr.bufferFull = true;
    mainPtr.imcuRowCtr++;
  }

  switch (mainPtr.contextState) {
    case ctxPostponedRow:
      // Call postprocessor using previously set pointers for postponed row
      final postponedCtr = [mainPtr.rowgroupCtr];
      cinfo.post!.postData!(
        cinfo,
        mainPtr.xbuffer[mainPtr.whichptr],
        postponedCtr,
        mainPtr.rowgroupsAvail,
        outputBuf,
        outRowCtr,
        outRowsAvail,
      );
      mainPtr.rowgroupCtr = postponedCtr[0];
      if (mainPtr.rowgroupCtr < mainPtr.rowgroupsAvail) return;
      mainPtr.contextState = ctxPrepareForImcu;
      if (outRowCtr[0] >= outRowsAvail) return;
      continue ctxPrepareForImcu;

    ctxPrepareForImcu:
    case ctxPrepareForImcu:
      // Prepare to process first M-1 row groups of this iMCU row
      mainPtr.rowgroupCtr = 0;
      mainPtr.rowgroupsAvail = cinfo.minDctHScaledSize - 1;
      // Check for bottom of image
      if (mainPtr.imcuRowCtr == cinfo.totalImcuRows) {
        _setBottomPointers(cinfo);
      }
      mainPtr.contextState = ctxProcessImcu;
      continue ctxProcessImcu;

    ctxProcessImcu:
    case ctxProcessImcu:
      // Call postprocessor using previously set pointers
      final processCtr = [mainPtr.rowgroupCtr];
      cinfo.post!.postData!(
        cinfo,
        mainPtr.xbuffer[mainPtr.whichptr],
        processCtr,
        mainPtr.rowgroupsAvail,
        outputBuf,
        outRowCtr,
        outRowsAvail,
      );
      mainPtr.rowgroupCtr = processCtr[0];
      if (mainPtr.rowgroupCtr < mainPtr.rowgroupsAvail) return;
      // After the first iMCU, change wraparound pointers to normal state
      if (mainPtr.imcuRowCtr == 1) {
        _setWraparoundPointers(cinfo);
      }
      // Prepare to load new iMCU row using other xbuffer list
      mainPtr.whichptr ^= 1; // 0=>1 or 1=>0
      mainPtr.bufferFull = false;
      // Still need to process last row group of this iMCU row
      mainPtr.rowgroupCtr = cinfo.minDctHScaledSize + 1;
      mainPtr.rowgroupsAvail = cinfo.minDctHScaledSize + 2;
      mainPtr.contextState = ctxPostponedRow;
      break;
  }
}

// ============================================================
// process_data_crank_post
// ============================================================

/// Final pass of two-pass quantization: just call the postprocessor.
void _processDataCrankPost(
  JpegDecompress cinfo,
  JSampArray outputBuf,
  List<int> outRowCtr,
  int outRowsAvail,
) {
  cinfo.post!.postData!(cinfo, [], [0], 0, outputBuf, outRowCtr, outRowsAvail);
}

// ============================================================
// jinit_d_main_controller
// ============================================================

/// Initialize main buffer controller.
void jinitDMainController(JpegDecompress cinfo, bool needFullBuffer) {
  if (cinfo.dataPrecision != 8 &&
      cinfo.dataPrecision != 12 &&
      !cinfo.master!.lossless) {
    errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  final mainPtr = MyMainController();
  cinfo.main = mainPtr;
  mainPtr.startPass = _startPassMain;

  if (needFullBuffer) {
    errexit(cinfo, JMessageCode.jerrBadBufferMode);
  }

  // Allocate the workspace.
  int ngroups;
  if (cinfo.upsample!.needContextRows) {
    if (cinfo.minDctHScaledSize < 2) {
      errexit(cinfo, JMessageCode.jerrNotimpl);
    }
    _allocFunnyPointers(cinfo);
    ngroups = cinfo.minDctHScaledSize + 2;
  } else {
    ngroups = cinfo.minDctHScaledSize;
  }

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final rgroup =
        (compptr.vSampFactor * compptr.dctVScaledSize) ~/
        cinfo.minDctVScaledSize;
    mainPtr.buffer[ci] = cinfo.mem!.allocSarray!(
      cinfo,
      jpoolImage,
      compptr.widthInBlocks * compptr.dctVScaledSize,
      rgroup * ngroups,
    );
  }
}
