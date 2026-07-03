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

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jutils.dart';
import 'jdapimin.dart' show MyDecompMaster;
import 'jdcoefct.dart' show MyCoefController, startImcuRow;
import 'jdmainct.dart' show MyMainController, ctxPrepareForImcu,
    setWraparoundPointers;
import 'jdmaster.dart';
import 'jdmerge.dart' show MyMergedUpsampler;
import 'jdsample.dart' show jinitUpsampler, skipResetUpsampler,
    skipSetRowsToGo;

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

/// Dummy color convert function used by [jpegSkipScanlines].
void _noopConvert(JpegDecompress cinfo, JSampImage inputBuf, int inputRow,
    JSampArray outputBuf, int numRows) {}

/// Dummy quantize function used by [jpegSkipScanlines].
void _noopQuantize(JpegDecompress cinfo, JSampArray inputBuf,
    JSampArray outputBuf, int numRows) {}

/// In some cases, it is best to call jpegReadScanlines() and discard the
/// output, rather than skipping the scanlines, because this allows us to
/// maintain the internal state of the context-based upsampler.  In these
/// cases, we set up and tear down a dummy color converter in order to
/// achieve the best possible performance.
void _readAndDiscardScanlines(JpegDecompress cinfo, int numLines) {
  final master = cinfo.master as MyDecompMaster;
  JSampArray scanlines = const [];
  void Function(JpegDecompress, JSampImage, int, JSampArray, int)?
      colorConvert;
  void Function(JpegDecompress, JSampArray, JSampArray, int)? colorQuantize;

  if (cinfo.cconvert != null &&
      !master.usingMergedUpsample &&
      cinfo.cconvert!.colorConvert != null) {
    colorConvert = cinfo.cconvert!.colorConvert;
    cinfo.cconvert!.colorConvert = _noopConvert;
    // The row is never written through the no-op converter; it only has to
    // exist (C uses a one-sample dummy row for the same reason).
    scanlines = [List<int>.filled(1, 0)];
  }

  if (cinfo.quantizeColors &&
      cinfo.cquantize != null &&
      cinfo.cquantize!.colorQuantize != null) {
    colorQuantize = cinfo.cquantize!.colorQuantize;
    cinfo.cquantize!.colorQuantize = _noopQuantize;
  }

  if (master.usingMergedUpsample && cinfo.maxVSampFactor == 2) {
    final upsample = cinfo.upsample as MyMergedUpsampler;
    scanlines = [upsample.spareRow!];
  }

  for (int n = 0; n < numLines; n++) {
    jpegReadScanlines(cinfo, scanlines, 1);
  }

  if (colorConvert != null) {
    cinfo.cconvert!.colorConvert = colorConvert;
  }

  if (colorQuantize != null) {
    cinfo.cquantize!.colorQuantize = colorQuantize;
  }
}

/// Called by [jpegSkipScanlines].  This partially skips a decompress block
/// by incrementing the rowgroup counter.
void _incrementSimpleRowgroupCtr(JpegDecompress cinfo, int rows) {
  final mainPtr = cinfo.main as MyMainController;
  final master = cinfo.master as MyDecompMaster;

  if (master.usingMergedUpsample && cinfo.maxVSampFactor == 2) {
    _readAndDiscardScanlines(cinfo, rows);
    return;
  }

  // Increment the counter to the next row group after the skipped rows.
  mainPtr.rowgroupCtr += rows ~/ cinfo.maxVSampFactor;

  // Partially skipping a row group would involve modifying the internal
  // state of the upsampler, so read the remaining rows into a dummy buffer
  // instead.
  final rowsLeft = rows % cinfo.maxVSampFactor;
  cinfo.outputScanline += rows - rowsLeft;

  _readAndDiscardScanlines(cinfo, rowsLeft);
}

/// Skip some scanlines of data from the JPEG decompressor.
///
/// The return value will be the number of lines actually skipped.  If
/// skipping numLines would move beyond the end of the image, then the
/// actual number of lines remaining in the image is returned.
int jpegSkipScanlines(JpegDecompress cinfo, int numLines) {
  final err = cinfo.err as JpegErrorMgr;
  final mainPtr = cinfo.main as MyMainController;
  final coef = cinfo.coef as MyCoefController;
  final master = cinfo.master as MyDecompMaster;

  if (cinfo.dataPrecision != 8) {
    errexit1(err, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  if (cinfo.master!.lossless) {
    errexit(err, JMessageCode.jerrNotimpl);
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
  var linesAfterImcuRow = numLines - linesLeftInImcuRow;

  // Skip the lines remaining in the current iMCU row.  When upsampling
  // requires context rows, we need the previous and next rows in order to
  // read the current row.  This adds some complexity.
  if (cinfo.upsample!.needContextRows) {
    // If the skipped lines would not move us past the current iMCU row, we
    // read the lines and ignore them.  There might be a faster way of doing
    // this, but we are facing increasing complexity for diminishing returns.
    // The increasing complexity would be a by-product of meddling with the
    // state machine used to skip context rows.  Near the end of an iMCU row,
    // the next iMCU row may have already been entropy-decoded.  In this
    // unique case, we will read the next iMCU row if we cannot skip past it
    // as well.
    if ((numLines < linesLeftInImcuRow + 1) ||
        (linesLeftInImcuRow <= 1 &&
            mainPtr.bufferFull &&
            linesAfterImcuRow < linesPerImcuRow + 1)) {
      _readAndDiscardScanlines(cinfo, numLines);
      return numLines;
    }

    // If the next iMCU row has already been entropy-decoded, make sure
    // that we do not skip too far.
    if (linesLeftInImcuRow <= 1 && mainPtr.bufferFull) {
      cinfo.outputScanline += linesLeftInImcuRow + linesPerImcuRow;
      linesAfterImcuRow -= linesPerImcuRow;
    } else {
      cinfo.outputScanline += linesLeftInImcuRow;
    }

    // If we have just completed the first block, adjust the buffer pointers
    if (mainPtr.imcuRowCtr == 0 ||
        (mainPtr.imcuRowCtr == 1 && linesLeftInImcuRow > 2)) {
      setWraparoundPointers(cinfo);
    }
    mainPtr.bufferFull = false;
    mainPtr.rowgroupCtr = 0;
    mainPtr.contextState = ctxPrepareForImcu;
    if (!master.usingMergedUpsample) {
      skipResetUpsampler(cinfo);
    }
  }

  // Skipping is much simpler when context rows are not required.
  else {
    if (numLines < linesLeftInImcuRow) {
      _incrementSimpleRowgroupCtr(cinfo, numLines);
      return numLines;
    } else {
      cinfo.outputScanline += linesLeftInImcuRow;
      mainPtr.bufferFull = false;
      mainPtr.rowgroupCtr = 0;
      if (!master.usingMergedUpsample) {
        skipResetUpsampler(cinfo);
      }
    }
  }

  // Calculate how many full iMCU rows we can skip.
  int linesToSkip;
  if (cinfo.upsample!.needContextRows) {
    linesToSkip =
        ((linesAfterImcuRow - 1) ~/ linesPerImcuRow) * linesPerImcuRow;
  } else {
    linesToSkip = (linesAfterImcuRow ~/ linesPerImcuRow) * linesPerImcuRow;
  }
  // Calculate the number of lines that remain to be skipped after skipping
  // all of the full iMCU rows that we can.  We will not read these lines
  // unless we have to.
  final linesToRead = linesAfterImcuRow - linesToSkip;

  // For images requiring multiple scans (progressive, non-interleaved,
  // etc.), all of the entropy decoding occurs in jpegStartDecompress(),
  // assuming that the input data source is non-suspending.  This makes
  // skipping easy.
  if (cinfo.inputctl!.hasMultipleScans || cinfo.bufferedImage) {
    if (cinfo.upsample!.needContextRows) {
      cinfo.outputScanline += linesToSkip;
      cinfo.outputImcuRow += linesToSkip ~/ linesPerImcuRow;
      mainPtr.imcuRowCtr += linesToSkip ~/ linesPerImcuRow;
      // It is complex to properly move to the middle of a context block,
      // so read the remaining lines instead of skipping them.
      _readAndDiscardScanlines(cinfo, linesToRead);
    } else {
      cinfo.outputScanline += linesToSkip;
      cinfo.outputImcuRow += linesToSkip ~/ linesPerImcuRow;
      _incrementSimpleRowgroupCtr(cinfo, linesToRead);
    }
    if (!master.usingMergedUpsample) {
      skipSetRowsToGo(cinfo);
    }
    return numLines;
  }

  // Skip the iMCU rows that we can safely skip.  The C library passes a
  // NULL pointer to decode_mcu so it discards the decoded coefficients;
  // decoding into a scratch MCU is behaviorally identical (the NULL path
  // is only a minor speed optimization).
  if (linesToSkip > 0) {
    final dummyData = List<JBlockRow>.generate(
        cinfo.blocksInMcu, (_) => [Int16List(dctSize2)]);
    for (int i = 0; i < linesToSkip; i += linesPerImcuRow) {
      for (int y = 0; y < coef.mcuRowsPerImcuRow; y++) {
        for (int x = 0; x < cinfo.mcusPerRow; x++) {
          if (!cinfo.entropy!.insufficientData) {
            cinfo.master!.lastGoodImcuRow = cinfo.inputImcuRow;
          }
          cinfo.entropy!.decodeMcu!(cinfo, dummyData);
        }
      }
      cinfo.inputImcuRow++;
      cinfo.outputImcuRow++;
      if (cinfo.inputImcuRow < cinfo.totalImcuRows) {
        startImcuRow(cinfo);
      } else {
        cinfo.inputctl!.finishInputPass!(cinfo);
      }
    }
  }
  cinfo.outputScanline += linesToSkip;

  if (cinfo.upsample!.needContextRows) {
    // Context-based upsampling keeps track of iMCU rows.
    mainPtr.imcuRowCtr += linesToSkip ~/ linesPerImcuRow;

    // It is complex to properly move to the middle of a context block, so
    // read the remaining lines instead of skipping them.
    _readAndDiscardScanlines(cinfo, linesToRead);
  } else {
    _incrementSimpleRowgroupCtr(cinfo, linesToRead);
  }

  // Since skipping lines involves skipping the upsampling step, the value
  // of "rows_to_go" will become invalid unless we set it here.
  if (!master.usingMergedUpsample) {
    skipSetRowsToGo(cinfo);
  }

  // Always skip the requested number of lines.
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
  final master = cinfo.master as MyDecompMaster;
  if (master.usingMergedUpsample && cinfo.maxVSampFactor == 2) {
    final upsample = cinfo.upsample as MyMergedUpsampler;
    upsample.outRowWidth = cinfo.outputWidth * cinfo.outColorComponents;
  }

  // Set the first and last iMCU columns
  cinfo.master!.firstImcuCol = xoffset[0] ~/ align;
  cinfo.master!.lastImcuCol =
      jdivRoundUp(xoffset[0] + cinfo.outputWidth, align) - 1;

  bool reinitUpsampler = false;
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    final hsf = (cinfo.compsInScan == 1 && cinfo.numComponents == 1)
        ? 1
        : compptr.hSampFactor;

    // Set downsampled_width to the new output width
    final origDownsampledWidth = compptr.downsampledWidth;
    compptr.downsampledWidth = jdivRoundUp(
        cinfo.outputWidth * (compptr.hSampFactor * compptr.dctHScaledSize),
        cinfo.maxHSampFactor * cinfo.minDctHScaledSize);
    if (compptr.downsampledWidth < 2 && origDownsampledWidth >= 2) {
      reinitUpsampler = true;
    }

    // Set the first and last iMCU columns for multi-scan
    cinfo.master!.firstMcuCol[ci] =
        (xoffset[0] * hsf) ~/ align;
    cinfo.master!.lastMcuCol[ci] =
        jdivRoundUp((xoffset[0] + cinfo.outputWidth) * hsf, align) - 1;
  }

  if (reinitUpsampler) {
    // A fancy upsampler needs at least two columns; re-select the
    // per-component upsample methods for the narrower width (the no-alloc
    // flag makes jinitUpsampler reuse the existing buffers, as in C).
    cinfo.master!.jinitUpsamplerNoAlloc = true;
    jinitUpsampler(cinfo);
    cinfo.master!.jinitUpsamplerNoAlloc = false;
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