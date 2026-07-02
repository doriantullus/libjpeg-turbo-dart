/*
 * jdapistd.dart
 *
 * Dart port of jdapistd.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2010, 2015-2020, 2022-2026, D. R. Commander.
 * Copyright (C) 2015, Google, Inc.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains application interface code for the decompression half
 * of the JPEG library.  These are the "standard" API routines that are
 * used in the normal full-decompression case.  They are not used by a
 * transcoding-only application.  Note that if an application links in
 * jpeg_start_decompress, it will end up linking in the entire decompressor.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jutils.dart';
import 'jdmaster.dart';

// ============================================================
// Forward declarations
// ============================================================


// ============================================================
// jpeg_start_decompress
// ============================================================

/// Decompression initialization.
/// Returns false if suspended.
bool jpegStartDecompress(JpegDecompress cinfo) {
  final err = cinfo.err as JpegErrorMgr;

  if (cinfo.globalState == dStateReady) {
    // First call: initialize master control, select active modules
    jinitMasterDecompress(cinfo);
    if (cinfo.bufferedImage) {
      // No more work here; expecting jpeg_start_output next
      cinfo.globalState = dStateBufimage;
      return true;
    }
    cinfo.globalState = dStatePreload;
    // Note: the first scan's input pass was already started by
    // jinitMasterDecompress (master selection), matching the C library.
  }

  if (cinfo.globalState == dStatePreload) {
    // If file has multiple scans, absorb them all into the coef buffer
    if (cinfo.inputctl!.hasMultipleScans) {
      for (;;) {
        // Call progress monitor hook if present
        if (cinfo.progress != null) {
          (cinfo.progress as JpegProgressMgr).progressMonitor!(cinfo);
        }
        // Absorb some more input
        final retcode = cinfo.inputctl!.consumeInput!(cinfo);
        if (retcode == jpegSuspended) return false;
        if (retcode == jpegReachedEoi) break;
        // Advance progress counter if appropriate
        if (cinfo.progress != null &&
            (retcode == jpegRowCompleted ||
                retcode == jpegReachedSos)) {
          final prog = cinfo.progress as JpegProgressMgr;
          prog.passCounter++;
          if (prog.passCounter >= prog.passLimit) {
            // jdmaster underestimated number of scans; ratchet up one scan
            prog.passLimit += cinfo.totalImcuRows;
          }
        }
      }
    }
    cinfo.outputScanNumber = cinfo.inputScanNumber;
  } else if (cinfo.globalState != dStatePrescan) {
    errexit1(err, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Perform any dummy output passes, and set up for the final pass
  return _outputPassSetup(cinfo);
}

// ============================================================
// output_pass_setup
// ============================================================

/// Set up for an output pass, and perform any dummy pass(es) needed.
bool _outputPassSetup(JpegDecompress cinfo) {
  if (cinfo.globalState != dStatePrescan) {
    // First call: do pass setup
    cinfo.master!.prepareForOutputPass!(cinfo);
    cinfo.outputScanline = 0;
    cinfo.globalState = dStatePrescan;
  }

  // Loop over any required dummy passes
  while (cinfo.master!.isDummyPass) {
    // Crank through the dummy pass
    while (cinfo.outputScanline < cinfo.outputHeight) {
      // Call progress monitor hook if present
      if (cinfo.progress != null) {
        final prog = cinfo.progress as JpegProgressMgr;
        prog.passCounter = cinfo.outputScanline;
        prog.passLimit = cinfo.outputHeight;
        prog.progressMonitor!(cinfo);
      }
      // Process some data.
      // C passes &cinfo->output_scanline as the row counter; emulate that
      // by copying the counter in and back out.
      final lastScanline = cinfo.outputScanline;
      final rowCtr = [cinfo.outputScanline];
      cinfo.main!.processData!(cinfo, [], rowCtr, 0);
      cinfo.outputScanline = rowCtr[0];
      if (cinfo.outputScanline == lastScanline) {
        return false; // No progress made, must suspend
      }
    }
    // Finish up dummy pass, and set up for another one
    cinfo.master!.finishOutputPass!(cinfo);
    cinfo.master!.prepareForOutputPass!(cinfo);
    cinfo.outputScanline = 0;
  }

  // Ready for application to drive output pass through
  // jpeg_read_scanlines or jpeg_read_raw_data.
  cinfo.globalState = cinfo.rawDataOut ? dStateRawOk : dStateScanning;
  return true;
}

// ============================================================
// jpeg_read_scanlines
// ============================================================

/// Read some scanlines of data from the JPEG decompressor.
/// Returns the number of lines actually read.
int jpegReadScanlines(JpegDecompress cinfo, JSampArray scanlines, int maxLines) {
  final err = cinfo.err as JpegErrorMgr;

  // Lossless images may carry 2..16-bit samples; the int-based sample
  // pipeline of this port handles them in one code path (C uses the
  // jpeg12_/jpeg16_ entry points for this).
  if (cinfo.dataPrecision != 8 && !cinfo.master!.lossless) {
    errexit1(err, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  if (cinfo.globalState != dStateScanning) {
    errexit1(err, JMessageCode.jerrBadState, cinfo.globalState);
  }
  if (cinfo.outputScanline >= cinfo.outputHeight) {
    warnms(err, JMessageCode.jwrnTooMuchData);
    return 0;
  }

  // Call progress monitor hook if present
  if (cinfo.progress != null) {
    final prog = cinfo.progress as JpegProgressMgr;
    prog.passCounter = cinfo.outputScanline;
    prog.passLimit = cinfo.outputHeight;
    prog.progressMonitor!(cinfo);
  }

  // Process some data
  final rowCtr = [0];
  cinfo.main!.processData!(cinfo, scanlines, rowCtr, maxLines);
  cinfo.outputScanline += rowCtr[0];
  return rowCtr[0];
}

// ============================================================
// jpeg_skip_scanlines
// ============================================================

/// Skip some scanlines of data from the JPEG decompressor.
/// Returns the number of lines actually skipped.
int jpegSkipScanlines(JpegDecompress cinfo, int numLines) {
  final err = cinfo.err as JpegErrorMgr;

  if (cinfo.dataPrecision != 8) {
    errexit1(err, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  // Two-pass color quantization is not supported
  if (cinfo.quantizeColors && cinfo.twoPassQuantize) {
    errexit(err, JMessageCode.jerrNotimpl);
  }

  if (cinfo.globalState != dStateScanning) {
    errexit1(err, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Do not skip past the bottom of the image
  if (cinfo.outputScanline + numLines >= cinfo.outputHeight) {
    numLines = cinfo.outputHeight - cinfo.outputScanline;
    cinfo.outputScanline = cinfo.outputHeight;
    cinfo.inputctl!.finishInputPass!(cinfo);
    cinfo.inputctl!.eoiReached = true;
    return numLines;
  }

  if (numLines == 0) return 0;

  final linesPerImcuRow = cinfo.minDctHScaledSize * cinfo.maxVSampFactor;
  final linesLeftInImcuRow = (linesPerImcuRow -
          (cinfo.outputScanline % linesPerImcuRow)) %
      linesPerImcuRow;
  final linesAfterImcuRow = numLines - linesLeftInImcuRow;

  // For images requiring multiple scans, skipping is easy
  if (cinfo.inputctl!.hasMultipleScans || cinfo.bufferedImage) {
    cinfo.outputScanline += numLines;
    cinfo.outputImcuRow += numLines ~/ linesPerImcuRow;
    return numLines;
  }

  // Skip the iMCU rows that we can safely skip
  int linesToSkip = (linesAfterImcuRow ~/ linesPerImcuRow) * linesPerImcuRow;
  for (int i = 0; i < linesToSkip; i += linesPerImcuRow) {
    cinfo.inputImcuRow++;
    cinfo.outputImcuRow++;
    if (cinfo.inputImcuRow < cinfo.totalImcuRows) {
      // start_iMCU_row would be called here
    } else {
      cinfo.inputctl!.finishInputPass!(cinfo);
    }
  }
  cinfo.outputScanline += linesToSkip;

  // Read and discard the remaining lines
  final linesToRead = numLines - linesToSkip - linesLeftInImcuRow;
  for (int n = 0; n < linesToRead + linesLeftInImcuRow; n++) {
    final dummy = [List<int>.filled(cinfo.outputWidth * cinfo.outColorComponents, 0)];
    jpegReadScanlines(cinfo, dummy, 1);
  }

  return numLines;
}

// ============================================================
// jpeg_crop_scanline
// ============================================================

/// Enable partial scanline decompression.
void jpegCropScanline(JpegDecompress cinfo, List<int> xoffset, List<int> width) {
  final err = cinfo.err as JpegErrorMgr;

  if (cinfo.dataPrecision != 8) {
    errexit1(err, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  if (cinfo.master!.lossless || cinfo.rawDataOut) {
    errexit(err, JMessageCode.jerrNotimpl);
  }

  if ((cinfo.globalState != dStateScanning &&
          cinfo.globalState != dStateBufimage) ||
      cinfo.outputScanline != 0) {
    errexit1(err, JMessageCode.jerrBadState, cinfo.globalState);
  }

  if (xoffset.isEmpty || width.isEmpty) {
    errexit(err, JMessageCode.jerrBadCropSpec);
  }

  // xoffset and width must fall within the output image dimensions
  if (width[0] == 0 || xoffset[0] + width[0] > cinfo.outputWidth) {
    errexit(err, JMessageCode.jerrWidthOverflow);
  }

  // No need to do anything if the caller wants the entire width
  if (width[0] == cinfo.outputWidth) return;

  // Alignment to iMCU boundary
  int align;
  if (cinfo.compsInScan == 1 && cinfo.numComponents == 1) {
    align = cinfo.minDctHScaledSize;
  } else {
    align = cinfo.minDctHScaledSize * cinfo.maxHSampFactor;
  }

  // Adjust xoffset to the nearest iMCU boundary <= the requested value
  final inputXoffset = xoffset[0];
  xoffset[0] = (inputXoffset ~/ align) * align;

  // Adjust the width so that the right edge is as requested
  width[0] = width[0] + inputXoffset - xoffset[0];
  cinfo.outputWidth = width[0];

  // Set the first and last iMCU columns
  cinfo.master!.firstImcuCol = xoffset[0] ~/ align;
  cinfo.master!.lastImcuCol =
      jdivRoundUp(xoffset[0] + cinfo.outputWidth, align) - 1;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final hsf = (cinfo.compsInScan == 1 && cinfo.numComponents == 1)
        ? 1
        : compptr.hSampFactor;

    // Set downsampled_width to the new output width
    compptr.downsampledWidth = jdivRoundUp(
        cinfo.outputWidth * (compptr.hSampFactor * compptr.dctHScaledSize),
        cinfo.maxHSampFactor * cinfo.minDctHScaledSize);

    // Set the first and last iMCU columns for multi-scan
    cinfo.master!.firstMcuCol[ci] =
        (xoffset[0] * hsf) ~/ align;
    cinfo.master!.lastMcuCol[ci] =
        jdivRoundUp((xoffset[0] + cinfo.outputWidth) * hsf, align) - 1;
  }
}

// ============================================================
// jpeg_read_raw_data
// ============================================================

/// Alternate entry point to read raw data.
/// Processes exactly one iMCU row per call, unless suspended.
int jpegReadRawData(JpegDecompress cinfo, JSampImage data, int maxLines) {
  final err = cinfo.err as JpegErrorMgr;

  if (cinfo.dataPrecision != 8) {
    errexit1(err, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  if (cinfo.globalState != dStateRawOk) {
    errexit1(err, JMessageCode.jerrBadState, cinfo.globalState);
  }
  if (cinfo.outputScanline >= cinfo.outputHeight) {
    warnms(err, JMessageCode.jwrnTooMuchData);
    return 0;
  }

  // Call progress monitor hook if present
  if (cinfo.progress != null) {
    final prog = cinfo.progress as JpegProgressMgr;
    prog.passCounter = cinfo.outputScanline;
    prog.passLimit = cinfo.outputHeight;
    prog.progressMonitor!(cinfo);
  }

  // Verify that at least one iMCU row can be returned.
  final linesPerImcuRow = cinfo.maxVSampFactor * cinfo.minDctHScaledSize;
  if (maxLines < linesPerImcuRow) {
    errexit(err, JMessageCode.jerrBufferSize);
  }

  // Decompress directly into user's buffer.
  if (cinfo.coef!.decompressData == null) {
    errexit1(err, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }
  if (cinfo.coef!.decompressData!(cinfo, data) == jpegSuspended) {
    return 0; // suspension forced
  }

  // OK, we processed one iMCU row.
  cinfo.outputScanline += linesPerImcuRow;
  return linesPerImcuRow;
}

// ============================================================
// jpeg_start_output (buffered-image mode)
// ============================================================

/// Initialize for an output pass in buffered-image mode.
bool jpegStartOutput(JpegDecompress cinfo, int scanNumber) {
  final err = cinfo.err as JpegErrorMgr;

  if (cinfo.globalState != dStateBufimage &&
      cinfo.globalState != dStatePrescan) {
    errexit1(err, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Limit scan number to valid range
  int sn = scanNumber;
  if (sn <= 0) sn = 1;
  if (cinfo.inputctl!.eoiReached && sn > cinfo.inputScanNumber) {
    sn = cinfo.inputScanNumber;
  }
  cinfo.outputScanNumber = sn;

  // Perform any dummy output passes, and set up for the real pass
  return _outputPassSetup(cinfo);
}

// ============================================================
// jpeg_finish_output (buffered-image mode)
// ============================================================

/// Finish up after an output pass in buffered-image mode.
/// Returns false if suspended.
bool jpegFinishOutput(JpegDecompress cinfo) {
  final err = cinfo.err as JpegErrorMgr;

  if ((cinfo.globalState == dStateScanning ||
          cinfo.globalState == dStateRawOk) &&
      cinfo.bufferedImage) {
    // Terminate this pass
    cinfo.master!.finishOutputPass!(cinfo);
    cinfo.globalState = dStateBufpost;
  } else if (cinfo.globalState != dStateBufpost) {
    errexit1(err, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Read markers looking for SOS or EOI
  while (cinfo.inputScanNumber <= cinfo.outputScanNumber &&
      !cinfo.inputctl!.eoiReached) {
    if (cinfo.inputctl!.consumeInput!(cinfo) == jpegSuspended) {
      return false; // Suspend
    }
  }

  cinfo.globalState = dStateBufimage;
  return true;
}