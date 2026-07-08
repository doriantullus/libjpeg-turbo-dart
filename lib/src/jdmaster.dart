/*
 * jdmaster.dart
 *
 * Dart port of jdmaster.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1997, Thomas G. Lane.
 * Modified 2002-2009 by Guido Vollbeding.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2009-2011, 2016, 2019, 2022-2024, 2026, D. R. Commander.
 * Copyright (C) 2013, Linaro Limited.
 * Copyright (C) 2015, Google, Inc.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains master control logic for the JPEG decompressor.
 * These routines are concerned with selecting the modules to be executed
 * and with determining the number of passes and the work to be done in each
 * pass.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jutils.dart';
import 'jdcoefct.dart';
import 'jddctmgr.dart';
import 'jdmainct.dart';
import 'jdpostct.dart';
import 'jdmerge.dart';
import 'jdcolor.dart';
import 'jdsample.dart';
import 'jdphuff.dart';
import 'jdarith.dart';
import 'jdhuff.dart';
import 'jdlossls.dart';
import 'jdlhuff.dart';
import 'jddiffct.dart' show jinitDDiffController;
import 'jquant1.dart' show jinit1passQuantizer;
import 'jquant2.dart' show jinit2passQuantizer;

// ============================================================
// Private master state (extends MyDecompMaster from jdapimin.dart)
// ============================================================

// MyDecompMaster is defined in jdapimin.dart. We use it here as well.

// ============================================================
// use_merged_upsample — determine whether merged upsample/cc should be used
// ============================================================

bool _useMergedUpsample(JpegDecompress cinfo) {
  // Colorspace conversion is not supported with lossless JPEG images
  if (cinfo.master!.lossless) return false;

  // Merging is the equivalent of plain box-filter upsampling
  if (cinfo.doFancyUpsampling || cinfo.ccir601Sampling) return false;

  // jdmerge only supports YCC=>RGB and YCC=>RGB565 color conversion
  if (cinfo.jpegColorSpace != JColorSpace.yCbCr || cinfo.numComponents != 3) {
    return false;
  }

  // Check output color space is one of the supported RGB variants
  final ocs = cinfo.outColorSpace;
  if (ocs != JColorSpace.rgb &&
      ocs != JColorSpace.rgb565 &&
      ocs != JColorSpace.extRgb &&
      ocs != JColorSpace.extRgbx &&
      ocs != JColorSpace.extBgr &&
      ocs != JColorSpace.extBgrx &&
      ocs != JColorSpace.extXbgr &&
      ocs != JColorSpace.extXrgb &&
      ocs != JColorSpace.extRgba &&
      ocs != JColorSpace.extBgra &&
      ocs != JColorSpace.extAbgr &&
      ocs != JColorSpace.extArgb) {
    return false;
  }

  // Check pixel size matches
  if (ocs == JColorSpace.rgb565) {
    if (cinfo.outColorComponents != 3) return false;
  } else {
    final pixsize = rgbPixelSizeTable[ocs.index];
    if (cinfo.outColorComponents != pixsize) return false;
  }

  // Only handles 2h1v or 2h2v sampling ratios
  if (cinfo.compInfo[0].hSampFactor != 2 ||
      cinfo.compInfo[1].hSampFactor != 1 ||
      cinfo.compInfo[2].hSampFactor != 1 ||
      cinfo.compInfo[0].vSampFactor > 2 ||
      cinfo.compInfo[1].vSampFactor != 1 ||
      cinfo.compInfo[2].vSampFactor != 1) {
    return false;
  }

  // Doesn't work if we've scaled the IDCTs differently
  if (cinfo.compInfo[0].dctHScaledSize != cinfo.minDctHScaledSize ||
      cinfo.compInfo[1].dctHScaledSize != cinfo.minDctHScaledSize ||
      cinfo.compInfo[2].dctHScaledSize != cinfo.minDctHScaledSize) {
    return false;
  }

  return true; // by golly, it'll work...
}

// ============================================================
// jpeg_core_output_dimensions
// ============================================================

/// Compute core output image dimensions and DCT scaling choices.
/// Used for transcoding and full decompression.
void jpegCoreOutputDimensions(JpegDecompress cinfo) {
  // IDCT_SCALING_SUPPORTED is always true in this port
  if (!cinfo.master!.lossless) {
    // Compute actual output image dimensions and DCT scaling choices.
    final sNum = cinfo.scaleNum;
    final sDen = cinfo.scaleDenom;

    if (sNum * dctSize <= sDen) {
      // 1/block_size scaling
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight, dctSize);
      cinfo.minDctHScaledSize = 1;
      cinfo.minDctVScaledSize = 1;
    } else if (sNum * dctSize <= sDen * 2) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 2, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 2, dctSize);
      cinfo.minDctHScaledSize = 2;
      cinfo.minDctVScaledSize = 2;
    } else if (sNum * dctSize <= sDen * 3) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 3, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 3, dctSize);
      cinfo.minDctHScaledSize = 3;
      cinfo.minDctVScaledSize = 3;
    } else if (sNum * dctSize <= sDen * 4) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 4, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 4, dctSize);
      cinfo.minDctHScaledSize = 4;
      cinfo.minDctVScaledSize = 4;
    } else if (sNum * dctSize <= sDen * 5) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 5, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 5, dctSize);
      cinfo.minDctHScaledSize = 5;
      cinfo.minDctVScaledSize = 5;
    } else if (sNum * dctSize <= sDen * 6) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 6, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 6, dctSize);
      cinfo.minDctHScaledSize = 6;
      cinfo.minDctVScaledSize = 6;
    } else if (sNum * dctSize <= sDen * 7) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 7, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 7, dctSize);
      cinfo.minDctHScaledSize = 7;
      cinfo.minDctVScaledSize = 7;
    } else if (sNum * dctSize <= sDen * 8) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 8, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 8, dctSize);
      cinfo.minDctHScaledSize = 8;
      cinfo.minDctVScaledSize = 8;
    } else if (sNum * dctSize <= sDen * 9) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 9, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 9, dctSize);
      cinfo.minDctHScaledSize = 9;
      cinfo.minDctVScaledSize = 9;
    } else if (sNum * dctSize <= sDen * 10) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 10, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 10, dctSize);
      cinfo.minDctHScaledSize = 10;
      cinfo.minDctVScaledSize = 10;
    } else if (sNum * dctSize <= sDen * 11) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 11, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 11, dctSize);
      cinfo.minDctHScaledSize = 11;
      cinfo.minDctVScaledSize = 11;
    } else if (sNum * dctSize <= sDen * 12) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 12, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 12, dctSize);
      cinfo.minDctHScaledSize = 12;
      cinfo.minDctVScaledSize = 12;
    } else if (sNum * dctSize <= sDen * 13) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 13, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 13, dctSize);
      cinfo.minDctHScaledSize = 13;
      cinfo.minDctVScaledSize = 13;
    } else if (sNum * dctSize <= sDen * 14) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 14, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 14, dctSize);
      cinfo.minDctHScaledSize = 14;
      cinfo.minDctVScaledSize = 14;
    } else if (sNum * dctSize <= sDen * 15) {
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 15, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 15, dctSize);
      cinfo.minDctHScaledSize = 15;
      cinfo.minDctVScaledSize = 15;
    } else {
      // 16/block_size scaling
      cinfo.outputWidth = jdivRoundUp(cinfo.imageWidth * 16, dctSize);
      cinfo.outputHeight = jdivRoundUp(cinfo.imageHeight * 16, dctSize);
      cinfo.minDctHScaledSize = 16;
      cinfo.minDctVScaledSize = 16;
    }

    // Recompute dimensions of components
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      cinfo.compInfo[ci].dctHScaledSize = cinfo.minDctHScaledSize;
      cinfo.compInfo[ci].dctVScaledSize = cinfo.minDctVScaledSize;
    }
  } else {
    // Lossless: hardwire to "no scaling"
    cinfo.outputWidth = cinfo.imageWidth;
    cinfo.outputHeight = cinfo.imageHeight;
  }
}

// ============================================================
// jpeg_calc_output_dimensions
// ============================================================

/// Compute output image dimensions and related values.
void jpegCalcOutputDimensions(JpegDecompress cinfo) {

  // Prevent application from calling me at wrong times
  if (cinfo.globalState != dStateReady) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Compute core output image dimensions and DCT scaling choices
  jpegCoreOutputDimensions(cinfo);

  if (!cinfo.master!.lossless) {
    // In selecting the actual DCT scaling for each component, we try to
    // scale up the chroma components via IDCT scaling rather than upsampling.
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      int ssize = cinfo.minDctHScaledSize;
      while (ssize < dctSize &&
          ((cinfo.maxHSampFactor * cinfo.minDctHScaledSize) %
                  (compptr.hSampFactor * ssize * 2) ==
              0) &&
          ((cinfo.maxVSampFactor * cinfo.minDctVScaledSize) %
                  (compptr.vSampFactor * ssize * 2) ==
              0)) {
        ssize = ssize * 2;
      }
      compptr.dctHScaledSize = ssize;
      compptr.dctVScaledSize = ssize;
    }

    // Recompute downsampled dimensions of components
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      compptr.downsampledWidth = jdivRoundUp(
          cinfo.imageWidth *
              (compptr.hSampFactor * compptr.dctHScaledSize),
          cinfo.maxHSampFactor * dctSize);
      compptr.downsampledHeight = jdivRoundUp(
          cinfo.imageHeight *
              (compptr.vSampFactor * compptr.dctVScaledSize),
          cinfo.maxVSampFactor * dctSize);
    }
  } else {
    // Lossless: hardwire to "no scaling"
    cinfo.outputWidth = cinfo.imageWidth;
    cinfo.outputHeight = cinfo.imageHeight;
  }

  // Report number of components in selected colorspace
  switch (cinfo.outColorSpace) {
    case JColorSpace.grayscale:
      cinfo.outColorComponents = 1;
      break;
    case JColorSpace.rgb:
    case JColorSpace.extRgb:
    case JColorSpace.extRgbx:
    case JColorSpace.extBgr:
    case JColorSpace.extBgrx:
    case JColorSpace.extXbgr:
    case JColorSpace.extXrgb:
    case JColorSpace.extRgba:
    case JColorSpace.extBgra:
    case JColorSpace.extAbgr:
    case JColorSpace.extArgb:
      cinfo.outColorComponents =
          rgbPixelSizeTable[cinfo.outColorSpace.index];
      break;
    case JColorSpace.yCbCr:
    case JColorSpace.rgb565:
      cinfo.outColorComponents = 3;
      break;
    case JColorSpace.cmyk:
    case JColorSpace.yCck:
      cinfo.outColorComponents = 4;
      break;
    default:
      cinfo.outColorComponents = cinfo.numComponents;
      break;
  }
  cinfo.outputComponents =
      cinfo.quantizeColors ? 1 : cinfo.outColorComponents;

  // See if upsampler will want to emit more than one row at a time
  if (_useMergedUpsample(cinfo)) {
    cinfo.recOutbufHeight = cinfo.maxVSampFactor;
  } else {
    cinfo.recOutbufHeight = 1;
  }
}

// ============================================================
// prepare_range_limit_table
// ============================================================

/// Allocate and fill in the sample_range_limit table.
///
/// Mirrors C jdmaster.c prepare_range_limit_table (lines 428-500): the table
/// is built per data precision (dataPrecision <= 8, <= 12, else 16) with the
/// same fill pattern and per-precision MAX/CENTER.  It stays Int32List at
/// every precision — existing hard casts in jdcolor/jdmerge depend on it.
///
/// Callers access it via sampleRangeLimit![x + cinfo.sampleRangeLimitBase]
/// where sampleRangeLimitBase = maxSample + 1, matching C's pointer advance
/// that allows negative subscripts of the simple table.
void prepareRangeLimitTable(JpegDecompress cinfo) {
  final int maxSample;
  final int centerSample;
  if (cinfo.dataPrecision <= 8) {
    maxSample = maxJsample;
    centerSample = centerJsample;
  } else if (cinfo.dataPrecision <= 12) {
    maxSample = maxJ12sample;
    centerSample = centerJ12sample;
  } else {
    maxSample = maxJ16sample;
    centerSample = centerJ16sample;
  }

  final table = Int32List(5 * (maxSample + 1) + centerSample);

  // Allow negative subscripts via offset
  final baseIndex = maxSample + 1;

  // First segment of "simple" table: limit[x] = 0 for x < 0
  // (already zero from initialization)

  // Main part of "simple" table: limit[x] = x
  for (int i = 0; i <= maxSample; i++) {
    table[baseIndex + i] = i;
  }

  // Point to where post-IDCT table starts
  var idx = baseIndex + centerSample;

  // End of simple table, rest of first half of post-IDCT table
  for (int i = centerSample; i < 2 * (maxSample + 1); i++) {
    table[idx + i] = maxSample;
  }

  // Second half of post-IDCT table
  final zeroStart = idx + 2 * (maxSample + 1);
  for (int i = 0; i < 2 * (maxSample + 1) - centerSample; i++) {
    table[zeroStart + i] = 0;
  }

  // Copy CENTERJSAMPLE entries from start of simple table
  final copyStart = idx + 4 * (maxSample + 1) - centerSample;
  for (int i = 0; i < centerSample; i++) {
    table[copyStart + i] = table[baseIndex + i];
  }

  cinfo.sampleRangeLimit = table;
  cinfo.sampleRangeLimitBase = baseIndex;
}

// ============================================================
// Master selection of decompression modules
// ============================================================

void _masterSelection(JpegDecompress cinfo) {
  final master = cinfo.master as dynamic;

  // Check data precision
  if (master.jpegDataPrecision != 0 &&
      cinfo.dataPrecision != master.jpegDataPrecision &&
      (master.lossless || cinfo.dataPrecision != 12)) {
    errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  // Disable IDCT scaling and raw data output in lossless mode
  if (master.lossless) {
    cinfo.rawDataOut = false;
    cinfo.scaleNum = 1;
    cinfo.scaleDenom = 1;
  }

  // Initialize dimensions and other stuff
  jpegCalcOutputDimensions(cinfo);
  prepareRangeLimitTable(cinfo);

  // Width of an output scanline must be representable as JDIMENSION
  final _ = cinfo.outputWidth * cinfo.outColorComponents;

  // Initialize my private state
  master.passNumber = 0;
  master.usingMergedUpsample = _useMergedUpsample(cinfo);

  // Color quantizer selection
  master.quantizer1pass = null;
  master.quantizer2pass = null;

  // No mode changes if not using buffered-image mode
  if (!cinfo.quantizeColors || !cinfo.bufferedImage) {
    cinfo.enable1passQuant = false;
    cinfo.enableExternalQuant = false;
    cinfo.enable2passQuant = false;
  }

  if (cinfo.quantizeColors) {
    if (cinfo.rawDataOut) {
      errexit(cinfo, JMessageCode.jerrNotimpl);
    }
    // 2-pass quantizer only works in 3-component color space
    if (cinfo.outColorComponents != 3 ||
        cinfo.outColorSpace == JColorSpace.rgb565) {
      cinfo.enable1passQuant = true;
      cinfo.enableExternalQuant = false;
      cinfo.enable2passQuant = false;
      cinfo.colormap = null;
    } else if (cinfo.colormap != null) {
      cinfo.enableExternalQuant = true;
    } else if (cinfo.twoPassQuantize) {
      cinfo.enable2passQuant = true;
    } else {
      cinfo.enable1passQuant = true;
    }

    if (cinfo.enable1passQuant) {
      jinit1passQuantizer(cinfo);
      master.quantizer1pass = cinfo.cquantize;
    }
    // We use the 2-pass code to map to external colormaps.
    if (cinfo.enable2passQuant || cinfo.enableExternalQuant) {
      jinit2passQuantizer(cinfo);
      master.quantizer2pass = cinfo.cquantize;
    }
    // If both quantizers are initialized, the 2-pass one is left active;
    // this is necessary for starting with quantization to an external map.
  }

  // Post-processing: color conversion first
  if (!cinfo.rawDataOut) {
    if (master.usingMergedUpsample) {
      jinitMergedUpsampler(cinfo);
    } else {
      // Color deconverter and upsampler
      jinitColorDeconverter(cinfo);
      jinitUpsampler(cinfo);
    }
    jinitDPostController(cinfo, cinfo.enable2passQuant);
  }

  if (master.lossless) {
    // Prediction, sample undifferencing, point transform, and sample size
    // scaling
    jinitLosslessDecompressor(cinfo);
    // Entropy decoding: arithmetic coding is not supported for lossless
    if (cinfo.arithCode) {
      errexit(cinfo, JMessageCode.jerrNotimpl);
    }
    jinitLhuffDecoder(cinfo);

    // Initialize principal buffer controllers
    final useCBuffer =
        cinfo.inputctl!.hasMultipleScans || cinfo.bufferedImage;
    jinitDDiffController(cinfo, useCBuffer);
  } else {
    // Inverse DCT
    jinitInverseDct(cinfo);

    // Entropy decoding: Huffman or arithmetic
    if (cinfo.arithCode) {
      jinitArithDecoder(cinfo);
    } else if (cinfo.progressiveMode) {
      jinitPhuffDecoder(cinfo);
    } else {
      jinitHuffDecoder(cinfo);
    }

    // Initialize principal buffer controllers
    final useCBuffer =
        cinfo.inputctl!.hasMultipleScans || cinfo.bufferedImage;
    jinitDCoefController(cinfo, useCBuffer);
  }

  if (!cinfo.rawDataOut) {
    jinitDMainController(cinfo, false);
  }

  // We can now tell the memory manager to allocate virtual arrays
  cinfo.mem!.realizeVirtArrays!(cinfo);

  // Initialize input side of decompressor to consume first scan
  cinfo.inputctl!.startInputPass!(cinfo);

  // Set the first and last iMCU columns to decompress
  cinfo.master!.firstImcuCol = 0;
  cinfo.master!.lastImcuCol = cinfo.mcusPerRow - 1;
  cinfo.master!.lastGoodImcuRow = 0;

  // Progress monitoring for multi-scan files
  if (cinfo.progress != null &&
      !cinfo.bufferedImage &&
      cinfo.inputctl!.hasMultipleScans) {
    int nscans;
    if (cinfo.progressiveMode) {
      nscans = 2 + 3 * cinfo.numComponents;
    } else {
      nscans = cinfo.numComponents;
    }
    final prog = cinfo.progress as JpegProgressMgr;
    prog.passCounter = 0;
    prog.passLimit = cinfo.totalImcuRows * nscans;
    prog.completedPasses = 0;
    prog.totalPasses = cinfo.enable2passQuant ? 3 : 2;
    master.passNumber++;
  }
}

// ============================================================
// prepare_for_output_pass
// ============================================================

/// Per-pass setup, called at the beginning of each output pass.
void prepareForOutputPass(JpegDecompress cinfo) {
  final master = cinfo.master as dynamic;

  if (cinfo.master!.isDummyPass) {
    // Final pass of 2-pass quantization
    cinfo.master!.isDummyPass = false;
    cinfo.cquantize!.startPass!(cinfo, false);
    cinfo.post!.startPass!(cinfo, JBufMode.crankDest);
    cinfo.main!.startPass!(cinfo, JBufMode.crankDest);
  } else {
    if (cinfo.quantizeColors && cinfo.colormap == null) {
      // Select new quantization method
      if (cinfo.twoPassQuantize && cinfo.enable2passQuant) {
        cinfo.cquantize = master.quantizer2pass;
        cinfo.master!.isDummyPass = true;
      } else if (cinfo.enable1passQuant) {
        cinfo.cquantize = master.quantizer1pass;
      } else {
        errexit(cinfo, JMessageCode.jerrModeChange);
      }
    }

    cinfo.idct!.startPass!(cinfo);
    cinfo.coef!.startOutputPass!(cinfo);

    if (!cinfo.rawDataOut) {
      if (!master.usingMergedUpsample) {
        // cinfo.cconvert!.startPass!(cinfo);
      }
      cinfo.upsample!.startPass!(cinfo);
      if (cinfo.quantizeColors) {
        cinfo.cquantize!.startPass!(cinfo, cinfo.master!.isDummyPass);
      }
      cinfo.post!.startPass!(cinfo,
          cinfo.master!.isDummyPass ? JBufMode.saveAndPass : JBufMode.passThru);
      cinfo.main!.startPass!(cinfo, JBufMode.passThru);
    }
  }

  // Set up progress monitor's pass info if present
  if (cinfo.progress != null) {
    final prog = cinfo.progress as JpegProgressMgr;
    prog.completedPasses = master.passNumber;
    prog.totalPasses =
        master.passNumber + (cinfo.master!.isDummyPass ? 2 : 1);
    if (cinfo.bufferedImage && !cinfo.inputctl!.eoiReached) {
      prog.totalPasses += cinfo.enable2passQuant ? 2 : 1;
    }
  }
}

// ============================================================
// finish_output_pass
// ============================================================

/// Finish up at end of an output pass.
void finishOutputPass(JpegDecompress cinfo) {
  final master = cinfo.master as dynamic;

  if (cinfo.quantizeColors) {
    cinfo.cquantize!.finishPass!(cinfo);
  }
  master.passNumber++;
}

// ============================================================
// jpeg_new_colormap
// ============================================================

/// Switch to a new external colormap between output passes.
void jpegNewColormap(JpegDecompress cinfo) {
  final master = cinfo.master as dynamic;

  if (cinfo.globalState != dStateBufimage) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  if (cinfo.quantizeColors &&
      cinfo.enableExternalQuant &&
      cinfo.colormap != null) {
    // Select 2-pass quantizer for external colormap use
    cinfo.cquantize = master.quantizer2pass;
    // Notify quantizer of colormap change
    cinfo.cquantize!.newColorMap!(cinfo);
    cinfo.master!.isDummyPass = false; // just in case
  } else {
    errexit(cinfo, JMessageCode.jerrModeChange);
  }
}

// ============================================================
// jinit_master_decompress
// ============================================================

/// Compute per-component block dimensions, total iMCU rows, and per-scan
/// MCU structure for the current (first) scan.
///
/// These are needed by the coefficient controller, upsampler, and main
/// controller.  In the C code this is done in initial_setup /
/// per_scan_setup (jdinput.c); here it is shared between the normal
/// decompression path (jinitMasterDecompress) and the transcoding path
/// (jpegReadCoefficients).
void jdecompCalcFrameGeometry(JpegDecompress cinfo) {
  // Data units are 8x8 DCT blocks in lossy mode, single samples in
  // lossless mode.
  final dataUnit = cinfo.master!.lossless ? 1 : dctSize;

  // Initialize DCT scaled sizes to the data unit size.  For lossy
  // decompression these are overridden by jpegCalcOutputDimensions.
  cinfo.minDctHScaledSize = dataUnit;
  cinfo.minDctVScaledSize = dataUnit;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    compptr.dctHScaledSize = dataUnit;
    compptr.dctVScaledSize = dataUnit;
    // Size in data units
    compptr.widthInBlocks = jdivRoundUp(
        cinfo.imageWidth * compptr.hSampFactor,
        cinfo.maxHSampFactor * dataUnit);
    compptr.heightInBlocks = jdivRoundUp(
        cinfo.imageHeight * compptr.vSampFactor,
        cinfo.maxVSampFactor * dataUnit);
    // Size in samples (overridden by jpegCalcOutputDimensions for lossy)
    compptr.downsampledWidth = jdivRoundUp(
        cinfo.imageWidth * compptr.hSampFactor, cinfo.maxHSampFactor);
    compptr.downsampledHeight = jdivRoundUp(
        cinfo.imageHeight * compptr.vSampFactor, cinfo.maxVSampFactor);
    // Initialize per-component MCU column ranges for decompress_data.
    cinfo.master!.firstMcuCol[ci] = 0;
    cinfo.master!.lastMcuCol[ci] = compptr.widthInBlocks - 1;
    // Mark component needed, until color conversion says otherwise
    compptr.componentNeeded = true;
  }

  // Compute number of fully interleaved MCU rows.
  cinfo.totalImcuRows = jdivRoundUp(
      cinfo.imageHeight, cinfo.maxVSampFactor * dataUnit);

  // Decide whether file contains multiple scans (as in C initial_setup;
  // compsInScan reflects the first SOS marker at this point).
  cinfo.inputctl!.hasMultipleScans =
      cinfo.compsInScan < cinfo.numComponents || cinfo.progressiveMode;

  // Note: the per-scan MCU structure (per_scan_setup) is computed by the
  // input controller's startInputPass, which runs before any scan data is
  // consumed.
}

/// Initialize master decompression control and select active modules.
void jinitMasterDecompress(JpegDecompress cinfo) {
  cinfo.master!.prepareForOutputPass = prepareForOutputPass;
  cinfo.master!.finishOutputPass = finishOutputPass;
  cinfo.master!.isDummyPass = false;
  (cinfo.master as dynamic).jinitUpsamplerNoAlloc = false;

  jdecompCalcFrameGeometry(cinfo);

  _masterSelection(cinfo);
}