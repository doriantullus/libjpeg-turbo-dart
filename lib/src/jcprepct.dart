/*
 * jcprepct.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2022, 2024-2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains the compression preprocessing controller.
 * This controller manages the color conversion, downsampling,
 * and edge expansion steps.
 *
 * Most of the complexity here is associated with buffering input rows
 * as required by the downsampler.  See the comments at the head of
 * jcsample.dart for the downsampler's needs.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jutils.dart';

// ============================================================
// Private buffer controller object
// ============================================================

class _MyPrepController extends JpegCPrepController {
  /// Downsampling input buffer.  This buffer holds color-converted data
  /// until we have enough to do a downsample step.
  List<JSampArray> colorBuf = List<JSampArray>.filled(maxComponents, []);

  /// counts rows remaining in source image
  int rowsToGo = 0;

  /// index of next row to store in color_buf
  int nextBufRow = 0;

  // Context rows mode (only needed for smoothing)
  /// starting row index of group to process
  int thisRowGroup = 0;

  /// downsample when we reach this index
  int nextBufStop = 0;

  /// Row index of true buffer row 0 within colorBuf.  In context mode the
  /// colorBuf row-pointer arrays carry one wraparound row group above and
  /// below the 3 real row groups (mirroring C's "fake buffer"), so all row
  /// indices into colorBuf must be offset by this amount.  Zero in
  /// non-context mode.
  int colorBufBase = 0;
}

_MyPrepController _getPrep(JpegCompress cinfo) =>
    cinfo.prep as _MyPrepController;

// ============================================================
// start_pass_prep — initialize for a processing pass
// ============================================================

void _startPassPrep(JpegCompress cinfo, JBufMode passMode) {
  final prep = _getPrep(cinfo);

  if (passMode != JBufMode.passThru) {
    errexit(cinfo, JMessageCode.jerrBadBufferMode);
  }

  // Initialize total-height counter for detecting bottom of image
  prep.rowsToGo = cinfo.imageHeight;
  // Mark the conversion buffer empty
  prep.nextBufRow = 0;

  // Preset additional state variables for context mode.
  // These aren't used in non-context mode, so we needn't test which mode.
  prep.thisRowGroup = 0;
  // Set next_buf_stop to stop after two row groups have been read in.
  prep.nextBufStop = 2 * cinfo.maxVSampFactor;
}

// ============================================================
// expand_bottom_edge — expand image vertically by duplicating bottom row
// ============================================================

void _expandBottomEdge(
  JSampArray imageData,
  int numCols,
  int inputRows,
  int outputRows,
) {
  for (int row = inputRows; row < outputRows; row++) {
    jcopySampleRows(imageData, inputRows - 1, imageData, row, 1, numCols);
  }
}

// ============================================================
// pre_process_data — simple no-context case
// ============================================================

/// Process some data in the simple no-context case.
///
/// Preprocessor output data is counted in "row groups".  A row group
/// is defined to be v_samp_factor sample rows of each component.
/// Downsampling will produce this much data from each max_v_samp_factor
/// input rows.
void _preProcessData(
  JpegCompress cinfo,
  JSampArray inputBuf,
  List<int> inRowCtr,
  int inRowsAvail,
  JSampImage outputBuf,
  List<int> outRowGroupCtr,
  int outRowGroupsAvail,
) {
  final prep = _getPrep(cinfo);
  int dataUnit = cinfo.master!.lossless ? 1 : dctSize;

  while (inRowCtr[0] < inRowsAvail && outRowGroupCtr[0] < outRowGroupsAvail) {
    // Do color conversion to fill the conversion buffer.
    int inrows = inRowsAvail - inRowCtr[0];
    int numrows = cinfo.maxVSampFactor - prep.nextBufRow;
    if (numrows > inrows) numrows = inrows;

    cinfo.cconvert!.colorConvert!(
      cinfo,
      inputBuf.sublist(inRowCtr[0]),
      prep.colorBuf,
      prep.nextBufRow,
      numrows,
    );

    inRowCtr[0] += numrows;
    prep.nextBufRow += numrows;
    prep.rowsToGo -= numrows;

    // If at bottom of image, pad to fill the conversion buffer.
    if (prep.rowsToGo == 0 && prep.nextBufRow < cinfo.maxVSampFactor) {
      for (int ci = 0; ci < cinfo.numComponents; ci++) {
        _expandBottomEdge(
          prep.colorBuf[ci],
          cinfo.imageWidth,
          prep.nextBufRow,
          cinfo.maxVSampFactor,
        );
      }
      prep.nextBufRow = cinfo.maxVSampFactor;
    }

    // If we've filled the conversion buffer, empty it.
    if (prep.nextBufRow == cinfo.maxVSampFactor) {
      cinfo.downsample!.downsample!(
        cinfo,
        prep.colorBuf,
        0,
        outputBuf,
        outRowGroupCtr[0],
      );
      prep.nextBufRow = 0;
      outRowGroupCtr[0]++;
    }

    // If at bottom of image, pad the output to a full iMCU height.
    // Note we assume the caller is providing a one-iMCU-height output buffer!
    if (prep.rowsToGo == 0 && outRowGroupCtr[0] < outRowGroupsAvail) {
      for (int ci = 0; ci < cinfo.numComponents; ci++) {
        final compptr = cinfo.compInfo[ci];
        _expandBottomEdge(
          outputBuf[ci],
          compptr.widthInBlocks * dataUnit,
          outRowGroupCtr[0] * compptr.vSampFactor,
          outRowGroupsAvail * compptr.vSampFactor,
        );
      }
      outRowGroupCtr[0] = outRowGroupsAvail;
      break; // can exit outer loop without test
    }
  }
}

// ============================================================
// pre_process_context — context case (for smoothing)
// ============================================================

/// Process some data in the context case.
void _preProcessContext(
  JpegCompress cinfo,
  JSampArray inputBuf,
  List<int> inRowCtr,
  int inRowsAvail,
  JSampImage outputBuf,
  List<int> outRowGroupCtr,
  int outRowGroupsAvail,
) {
  final prep = _getPrep(cinfo);
  int bufHeight = cinfo.maxVSampFactor * 3;
  final int base = prep.colorBufBase;

  while (outRowGroupCtr[0] < outRowGroupsAvail) {
    if (inRowCtr[0] < inRowsAvail) {
      // Do color conversion to fill the conversion buffer.
      int inrows = inRowsAvail - inRowCtr[0];
      int numrows = prep.nextBufStop - prep.nextBufRow;
      if (numrows > inrows) numrows = inrows;

      cinfo.cconvert!.colorConvert!(
        cinfo,
        inputBuf.sublist(inRowCtr[0]),
        prep.colorBuf,
        base + prep.nextBufRow,
        numrows,
      );

      // Pad at top of image, if first time through
      if (prep.rowsToGo == cinfo.imageHeight) {
        for (int ci = 0; ci < cinfo.numComponents; ci++) {
          for (int row = 1; row <= cinfo.maxVSampFactor; row++) {
            jcopySampleRows(
              prep.colorBuf[ci],
              base,
              prep.colorBuf[ci],
              base - row,
              1,
              cinfo.imageWidth,
            );
          }
        }
      }

      inRowCtr[0] += numrows;
      prep.nextBufRow += numrows;
      prep.rowsToGo -= numrows;
    } else {
      // Return for more data, unless we are at the bottom of the image.
      if (prep.rowsToGo != 0) break;
      // When at bottom of image, pad to fill the conversion buffer.
      if (prep.nextBufRow < prep.nextBufStop) {
        for (int ci = 0; ci < cinfo.numComponents; ci++) {
          _expandBottomEdge(
            prep.colorBuf[ci],
            cinfo.imageWidth,
            base + prep.nextBufRow,
            base + prep.nextBufStop,
          );
        }
        prep.nextBufRow = prep.nextBufStop;
      }
    }

    // If we've gotten enough data, downsample a row group.
    if (prep.nextBufRow == prep.nextBufStop) {
      cinfo.downsample!.downsample!(
        cinfo,
        prep.colorBuf,
        base + prep.thisRowGroup,
        outputBuf,
        outRowGroupCtr[0],
      );
      outRowGroupCtr[0]++;
      // Advance pointers with wraparound as necessary.
      prep.thisRowGroup += cinfo.maxVSampFactor;
      if (prep.thisRowGroup >= bufHeight) {
        prep.thisRowGroup = 0;
      }
      if (prep.nextBufRow >= bufHeight) {
        prep.nextBufRow = 0;
      }
      prep.nextBufStop = prep.nextBufRow + cinfo.maxVSampFactor;
    }
  }
}

// ============================================================
// create_context_buffer — create wrapped-around downsampling buffer
// ============================================================

void _createContextBuffer(JpegCompress cinfo) {
  final prep = _getPrep(cinfo);
  int rgroupHeight = cinfo.maxVSampFactor;
  int dataUnit = cinfo.master!.lossless ? 1 : dctSize;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    // Allocate the actual buffer space (3 row groups) for this component.
    final trueBuffer = cinfo.mem!.allocSarray!(
      cinfo,
      jpoolImage,
      ((compptr.widthInBlocks * dataUnit * cinfo.maxHSampFactor) ~/
          compptr.hSampFactor),
      3 * rgroupHeight,
    );
    // Mirror C's "fake buffer" of row pointers: one wraparound row group
    // above (aliasing group 2) and one below (aliasing group 0), so the
    // downsampler can read context rows across the circular-buffer wrap.
    // True buffer row k lives at index colorBufBase + k; the row objects
    // are shared references, not copies.
    prep.colorBuf[ci] = List<JSampRow>.generate(5 * rgroupHeight, (i) {
      if (i < rgroupHeight) return trueBuffer[2 * rgroupHeight + i];
      if (i < 4 * rgroupHeight) return trueBuffer[i - rgroupHeight];
      return trueBuffer[i - 4 * rgroupHeight];
    });
  }
  prep.colorBufBase = rgroupHeight;
}

// ============================================================
// Initialize preprocessing controller.
// ============================================================

void jinitCPrepController(JpegCompress cinfo, bool needFullBuffer) {
  final prep = _MyPrepController();
  cinfo.prep = prep;
  prep.startPass = _startPassPrep;

  if (needFullBuffer) {
    // safety check
    errexit(cinfo, JMessageCode.jerrBadBufferMode);
  }

  // Allocate the color conversion buffer.
  // We make the buffer wide enough to allow the downsampler to edge-expand
  // horizontally within the buffer, if it so chooses.
  if (cinfo.downsample!.needContextRows) {
    // Set up to provide context rows
    prep.preProcessData = _preProcessContext;
    _createContextBuffer(cinfo);
  } else {
    // No context, just make it tall enough for one row group
    prep.preProcessData = _preProcessData;
    int dataUnit = cinfo.master!.lossless ? 1 : dctSize;
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      prep.colorBuf[ci] = cinfo.mem!.allocSarray!(
        cinfo,
        jpoolImage,
        ((compptr.widthInBlocks * dataUnit * cinfo.maxHSampFactor) ~/
            compptr.hSampFactor),
        cinfo.maxVSampFactor,
      );
    }
  }
}
