/*
 * jdpostct.dart
 *
 * Dart port of jdpostct.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2022-2024, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains the decompression postprocessing controller.
 * This controller manages the upsampling, color conversion, and color
 * quantization/reduction steps; specifically, it controls the buffering
 * between upsample/color conversion and color quantization/reduction.
 *
 * If no color quantization/reduction is required, then this module has no
 * work to do, and it just hands off to the upsample/color conversion code.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jutils.dart';

// ============================================================
// Private post controller state (mirrors my_post_controller)
// ============================================================

class MyPostController extends JpegDPostController {
  /// Virtual array, or null if one-pass
  JvirtSarrayPtr? wholeImage;

  /// Strip buffer, or current strip of virtual
  JSampArray? buffer;

  /// Buffer size in rows
  int stripHeight = 0;

  // For two-pass mode only:
  /// Row # of first row in current strip
  int startingRow = 0;

  /// Index of next row to fill/empty in strip
  int nextRow = 0;
}

// ============================================================
// start_pass_dpost
// ============================================================

/// Initialize for a processing pass.
void _startPassDpost(JpegDecompress cinfo, JBufMode passMode) {
  final post = cinfo.post as MyPostController;

  switch (passMode) {
    case JBufMode.passThru:
      if (cinfo.quantizeColors) {
        // Single-pass processing with color quantization.
        post.postData = _postProcess1pass;
        // We could be doing buffered-image output before starting a 2-pass
        // color quantization; in that case, jinit_d_post_controller did not
        // allocate a strip buffer. Use the virtual-array buffer as workspace.
        if (post.buffer == null) {
          post.buffer = cinfo.mem!.accessVirtSarray!(
            cinfo,
            post.wholeImage!,
            0,
            post.stripHeight,
            true,
          );
        }
      } else {
        // For single-pass processing without color quantization,
        // I have no work to do; just call the upsampler directly.
        post.postData = cinfo.upsample!.upsample;
      }
      break;
    case JBufMode.saveAndPass:
      // First pass of 2-pass quantization
      if (post.wholeImage == null) {
        errexit(cinfo, JMessageCode.jerrBadBufferMode);
      }
      post.postData = _postProcessPrepass;
      break;
    case JBufMode.crankDest:
      // Second pass of 2-pass quantization
      if (post.wholeImage == null) {
        errexit(cinfo, JMessageCode.jerrBadBufferMode);
      }
      post.postData = _postProcess2pass;
      break;
    default:
      errexit(cinfo, JMessageCode.jerrBadBufferMode);
  }
  post.startingRow = 0;
  post.nextRow = 0;
}

// ============================================================
// post_process_1pass
// ============================================================

/// Process some data in the one-pass (strip buffer) case.
void _postProcess1pass(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  List<int> inRowGroupCtr,
  int inRowGroupsAvail,
  JSampArray outputBuf,
  List<int> outRowCtr,
  int outRowsAvail,
) {
  final post = cinfo.post as MyPostController;

  // Fill the buffer, but not more than what we can dump out in one go.
  int maxRows = outRowsAvail - outRowCtr[0];
  if (maxRows > post.stripHeight) {
    maxRows = post.stripHeight;
  }

  final numRows = [0];
  cinfo.upsample!.upsample!(
    cinfo,
    inputBuf,
    inRowGroupCtr,
    inRowGroupsAvail,
    post.buffer!,
    numRows,
    maxRows,
  );

  // Quantize and emit data.
  cinfo.cquantize!.colorQuantize!(cinfo, post.buffer!, [
    outputBuf[outRowCtr[0]],
  ], numRows[0]);
  outRowCtr[0] += numRows[0];
}

// ============================================================
// post_process_prepass
// ============================================================

/// Process some data in the first pass of 2-pass quantization.
void _postProcessPrepass(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  List<int> inRowGroupCtr,
  int inRowGroupsAvail,
  JSampArray outputBuf,
  List<int> outRowCtr,
  int outRowsAvail,
) {
  final post = cinfo.post as MyPostController;

  // Reposition virtual buffer if at start of strip.
  if (post.nextRow == 0) {
    post.buffer = cinfo.mem!.accessVirtSarray!(
      cinfo,
      post.wholeImage!,
      post.startingRow,
      post.stripHeight,
      true,
    );
  }

  // Upsample some data (up to a strip height's worth).
  final oldNextRow = post.nextRow;
  final nextRowCtr = [post.nextRow];
  cinfo.upsample!.upsample!(
    cinfo,
    inputBuf,
    inRowGroupCtr,
    inRowGroupsAvail,
    post.buffer!,
    nextRowCtr,
    post.stripHeight,
  );
  post.nextRow = nextRowCtr[0];

  // Allow quantizer to scan new data. No data is emitted.
  if (post.nextRow > oldNextRow) {
    final numRows = post.nextRow - oldNextRow;
    cinfo.cquantize!.colorQuantize!(
      cinfo,
      post.buffer!.sublist(oldNextRow),
      [],
      numRows,
    );
    outRowCtr[0] += numRows;
  }

  // Advance if we filled the strip.
  if (post.nextRow >= post.stripHeight) {
    post.startingRow += post.stripHeight;
    post.nextRow = 0;
  }
}

// ============================================================
// post_process_2pass
// ============================================================

/// Process some data in the second pass of 2-pass quantization.
void _postProcess2pass(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  List<int> inRowGroupCtr,
  int inRowGroupsAvail,
  JSampArray outputBuf,
  List<int> outRowCtr,
  int outRowsAvail,
) {
  final post = cinfo.post as MyPostController;

  // Reposition virtual buffer if at start of strip.
  if (post.nextRow == 0) {
    post.buffer = cinfo.mem!.accessVirtSarray!(
      cinfo,
      post.wholeImage!,
      post.startingRow,
      post.stripHeight,
      false,
    );
  }

  // Determine number of rows to emit.
  int numRows = post.stripHeight - post.nextRow; // available in strip
  int maxRows = outRowsAvail - outRowCtr[0]; // available in output area
  if (numRows > maxRows) numRows = maxRows;
  // Check bottom of image
  maxRows = cinfo.outputHeight - post.startingRow;
  if (numRows > maxRows) numRows = maxRows;

  // Quantize and emit data.
  cinfo.cquantize!.colorQuantize!(cinfo, post.buffer!.sublist(post.nextRow), [
    outputBuf[outRowCtr[0]],
  ], numRows);
  outRowCtr[0] += numRows;

  // Advance if we filled the strip.
  post.nextRow += numRows;
  if (post.nextRow >= post.stripHeight) {
    post.startingRow += post.stripHeight;
    post.nextRow = 0;
  }
}

// ============================================================
// jinit_d_post_controller
// ============================================================

/// Initialize postprocessing controller.
void jinitDPostController(JpegDecompress cinfo, bool needFullBuffer) {
  if (cinfo.dataPrecision != 8 &&
      cinfo.dataPrecision != 12 &&
      !cinfo.master!.lossless) {
    errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  final post = MyPostController();
  cinfo.post = post;
  post.startPass = _startPassDpost;
  post.wholeImage = null;
  post.buffer = null;

  // Create the quantization buffer, if needed
  if (cinfo.quantizeColors) {
    // The buffer strip height is max_v_samp_factor
    post.stripHeight = cinfo.maxVSampFactor;
    if (needFullBuffer) {
      // Two-pass color quantization: need full-image storage.
      post.wholeImage = cinfo.mem!.requestVirtSarray!(
        cinfo,
        jpoolImage,
        false,
        cinfo.outputWidth * cinfo.outColorComponents,
        jroundUp(cinfo.outputHeight, post.stripHeight),
        post.stripHeight,
      );
    } else {
      // One-pass color quantization: just make a strip buffer.
      post.buffer = cinfo.mem!.allocSarray!(
        cinfo,
        jpoolImage,
        cinfo.outputWidth * cinfo.outColorComponents,
        post.stripHeight,
      );
    }
  }
}
