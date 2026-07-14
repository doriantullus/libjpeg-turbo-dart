/*
 * jcmaster.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1997, Thomas G. Lane.
 * Modified 2003-2010 by Guido Vollbeding.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2010, 2016, 2018, 2022-2024, 2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains master control logic for the JPEG compressor.
 * These routines are concerned with parameter validation, initial setup,
 * and inter-pass control (determining the number of passes and the work
 * to be done in each pass).
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jutils.dart';
import 'jcparam.dart';
import 'jstdhuff.dart';

// ============================================================
// Pass type constants
// ============================================================

const int _mainPass = 0;
const int _huffOptPass = 1;
const int _outputPass = 2;

// ============================================================
// Extended master struct (mirrors my_comp_master in jcmaster.c)
// ============================================================

/// Extended master control for compression.
/// This extends [JpegCompMaster] with private fields used by the master
/// control module for pass scheduling.
class MyCompMaster extends JpegCompMaster {
  int passType = _mainPass;
  int passNumber = 0;
  int totalPasses = 1;
  int scanNumber = 0;
  String jpegVersion = '';
}

/// Convenience accessor.
MyCompMaster _getMaster(JpegCompress cinfo) => cinfo.master as MyCompMaster;

// ============================================================
// using_std_huff_tables — check if standard Huffman tables are in use
// ============================================================

/// Check whether the compressor is using the standard Huffman tables.
bool _usingStdHuffTables(JpegCompress cinfo) {
  if (cinfo.dcHuffTblPtrs[0] == null ||
      cinfo.acHuffTblPtrs[0] == null ||
      cinfo.dcHuffTblPtrs[1] == null ||
      cinfo.acHuffTblPtrs[1] == null) {
    return false;
  }

  for (int i = 2; i < numHuffTbls; i++) {
    if (cinfo.dcHuffTblPtrs[i] != null || cinfo.acHuffTblPtrs[i] != null) {
      return false;
    }
  }

  // Compare DC luminance table
  if (!_bitsEqual(cinfo.dcHuffTblPtrs[0]!.bits, bitsDcLuminance) ||
      !_valsEqual(cinfo.dcHuffTblPtrs[0]!.huffval, valDcLuminance) ||
      !_bitsEqual(cinfo.acHuffTblPtrs[0]!.bits, bitsAcLuminance) ||
      !_valsEqual(cinfo.acHuffTblPtrs[0]!.huffval, valAcLuminance) ||
      !_bitsEqual(cinfo.dcHuffTblPtrs[1]!.bits, bitsDcChrominance) ||
      !_valsEqual(cinfo.dcHuffTblPtrs[1]!.huffval, valDcChrominance) ||
      !_bitsEqual(cinfo.acHuffTblPtrs[1]!.bits, bitsAcChrominance) ||
      !_valsEqual(cinfo.acHuffTblPtrs[1]!.huffval, valAcChrominance)) {
    return false;
  }

  return true;
}

bool _bitsEqual(List<int> a, List<int> b) {
  for (int i = 0; i < 17; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _valsEqual(List<int> a, List<int> b) {
  final len = b.length;
  for (int i = 0; i < len; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// ============================================================
// initial_setup — computations needed before master selection phase
// ============================================================

void _initialSetup(JpegCompress cinfo, bool transcodeOnly) {
  int dataUnit = cinfo.master!.lossless ? 1 : dctSize;

  if (!transcodeOnly) {
    jpegCalcJpegDimensions(cinfo);
  }

  // Sanity check on image dimensions
  if (cinfo.jpegHeight <= 0 ||
      cinfo.jpegWidth <= 0 ||
      cinfo.numComponents <= 0 ||
      cinfo.inputComponents <= 0) {
    errexit(cinfo, JMessageCode.jerrEmptyImage);
  }

  // Make sure image isn't bigger than I can handle
  if (cinfo.jpegHeight > jpegMaxDimension ||
      cinfo.jpegWidth > jpegMaxDimension) {
    errexit1(cinfo, JMessageCode.jerrImageTooBig, jpegMaxDimension);
  }

  // Width of an input scanline must be representable as JDIMENSION.
  final samplesPerRow = cinfo.imageWidth * cinfo.inputComponents;
  if (samplesPerRow > 0x7FFFFFFF) {
    errexit(cinfo, JMessageCode.jerrWidthOverflow);
  }

  // Lossy JPEG images must have 8 or 12 bits per sample.
  // Lossless JPEG images can have 2 to 16 bits per sample.
  if (cinfo.master!.lossless) {
    if (cinfo.dataPrecision < 2 || cinfo.dataPrecision > 16) {
      errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
    }
  } else {
    if (cinfo.dataPrecision != 8 && cinfo.dataPrecision != 12) {
      errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
    }
  }

  // Check that number of components won't exceed internal array sizes
  if (cinfo.numComponents > maxComponents) {
    errexit2(
      cinfo,
      JMessageCode.jerrComponentCount,
      cinfo.numComponents,
      maxComponents,
    );
  }

  // Compute maximum sampling factors; check factor validity
  cinfo.maxHSampFactor = 1;
  cinfo.maxVSampFactor = 1;
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    if (compptr.hSampFactor <= 0 ||
        compptr.hSampFactor > maxSampFactor ||
        compptr.vSampFactor <= 0 ||
        compptr.vSampFactor > maxSampFactor) {
      errexit(cinfo, JMessageCode.jerrBadSampling);
    }
    cinfo.maxHSampFactor = cinfo.maxHSampFactor > compptr.hSampFactor
        ? cinfo.maxHSampFactor
        : compptr.hSampFactor;
    cinfo.maxVSampFactor = cinfo.maxVSampFactor > compptr.vSampFactor
        ? cinfo.maxVSampFactor
        : compptr.vSampFactor;
  }

  // Compute dimensions of components
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    // Fill in the correct component_index value; don't rely on application
    compptr.componentIndex = ci;
    // For compression, we never do DCT scaling.
    compptr.dctHScaledSize = dataUnit;
    compptr.dctVScaledSize = dataUnit;
    // Size in data units
    compptr.widthInBlocks = jdivRoundUp(
      cinfo.jpegWidth * compptr.hSampFactor,
      cinfo.maxHSampFactor * dataUnit,
    );
    compptr.heightInBlocks = jdivRoundUp(
      cinfo.jpegHeight * compptr.vSampFactor,
      cinfo.maxVSampFactor * dataUnit,
    );
    // Size in samples
    compptr.downsampledWidth = jdivRoundUp(
      cinfo.jpegWidth * compptr.hSampFactor,
      cinfo.maxHSampFactor,
    );
    compptr.downsampledHeight = jdivRoundUp(
      cinfo.jpegHeight * compptr.vSampFactor,
      cinfo.maxVSampFactor,
    );
    // Mark component needed
    compptr.componentNeeded = true;
  }

  // Compute number of fully interleaved MCU rows
  cinfo.totalImcuRows = jdivRoundUp(
    cinfo.jpegHeight,
    cinfo.maxVSampFactor * dataUnit,
  );
}

// ============================================================
// validate_script — verify scan script
// ============================================================

void _validateScript(JpegCompress cinfo) {
  List<bool> componentSent = List<bool>.filled(maxComponents, false);
  // last_bitpos[ci][coefi] — -1 until that coefficient has been seen
  List<List<int>> lastBitpos = List<List<int>>.generate(
    maxComponents,
    (_) => List<int>.filled(dctSize2, -1),
  );

  if (cinfo.numScans <= 0) {
    errexit1(cinfo, JMessageCode.jerrBadScanScript, 0);
  }

  final scanptr = cinfo.scanInfo[0];
  if (scanptr.ss != 0 && scanptr.se == 0) {
    // Lossless mode
    cinfo.master!.lossless = true;
    cinfo.progressiveMode = false;
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      componentSent[ci] = false;
    }
  } else if (scanptr.ss != 0 || scanptr.se != dctSize2 - 1) {
    // Progressive mode
    cinfo.progressiveMode = true;
    cinfo.master!.lossless = false;
  } else {
    // Sequential mode
    cinfo.progressiveMode = false;
    cinfo.master!.lossless = false;
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      componentSent[ci] = false;
    }
  }

  for (int scanno = 1; scanno <= cinfo.numScans; scanno++) {
    final scan = cinfo.scanInfo[scanno - 1];
    int ncomps = scan.compsInScan;
    if (ncomps <= 0 || ncomps > maxCompsInScan) {
      errexit2(cinfo, JMessageCode.jerrComponentCount, ncomps, maxCompsInScan);
    }

    // Validate component indexes
    for (int ci = 0; ci < ncomps; ci++) {
      int thisi = scan.componentIndex[ci];
      if (thisi < 0 || thisi >= cinfo.numComponents) {
        errexit1(cinfo, JMessageCode.jerrBadScanScript, scanno);
      }
      // Components must appear in SOF order within each scan
      if (ci > 0 && thisi <= scan.componentIndex[ci - 1]) {
        errexit1(cinfo, JMessageCode.jerrBadScanScript, scanno);
      }
    }

    // Validate progression parameters
    int ss = scan.ss;
    int se = scan.se;
    int ah = scan.ah;
    int al = scan.al;

    if (cinfo.progressiveMode) {
      int maxAhAl = cinfo.dataPrecision == 12 ? 13 : 10;

      if (ss < 0 ||
          ss >= dctSize2 ||
          se < ss ||
          se >= dctSize2 ||
          ah < 0 ||
          ah > maxAhAl ||
          al < 0 ||
          al > maxAhAl) {
        errexit1(cinfo, JMessageCode.jerrBadProgScript, scanno);
      }
      if (ss == 0) {
        if (se != 0) {
          // DC and AC together not OK
          errexit1(cinfo, JMessageCode.jerrBadProgScript, scanno);
        }
      } else {
        if (ncomps != 1) {
          // AC scans must be for only one component
          errexit1(cinfo, JMessageCode.jerrBadProgScript, scanno);
        }
      }

      for (int ci = 0; ci < ncomps; ci++) {
        int compIdx = scan.componentIndex[ci];
        List<int> lastBitposPtr = lastBitpos[compIdx];
        if (ss != 0 && lastBitposPtr[0] < 0) {
          // AC without prior DC scan
          errexit1(cinfo, JMessageCode.jerrBadProgScript, scanno);
        }
        for (int coefi = ss; coefi <= se; coefi++) {
          if (lastBitposPtr[coefi] < 0) {
            // first scan of this coefficient
            if (ah != 0) {
              errexit1(cinfo, JMessageCode.jerrBadProgScript, scanno);
            }
          } else {
            // not first scan
            if (ah != lastBitposPtr[coefi] || al != ah - 1) {
              errexit1(cinfo, JMessageCode.jerrBadProgScript, scanno);
            }
          }
          lastBitposPtr[coefi] = al;
        }
      }
    } else if (cinfo.master!.lossless) {
      // Lossless validation
      if (ss < 1 ||
          ss > 7 ||
          se != 0 ||
          ah != 0 ||
          al < 0 ||
          al >= cinfo.dataPrecision) {
        errexit1(cinfo, JMessageCode.jerrBadProgScript, scanno);
      }
      // Make sure components are not sent twice
      for (int ci = 0; ci < ncomps; ci++) {
        int thisi = scan.componentIndex[ci];
        if (componentSent[thisi]) {
          errexit1(cinfo, JMessageCode.jerrBadScanScript, scanno);
        }
        componentSent[thisi] = true;
      }
    } else {
      // Sequential JPEG
      if (ss != 0 || se != dctSize2 - 1 || ah != 0 || al != 0) {
        errexit1(cinfo, JMessageCode.jerrBadProgScript, scanno);
      }
      // Make sure components are not sent twice
      for (int ci = 0; ci < ncomps; ci++) {
        int thisi = scan.componentIndex[ci];
        if (componentSent[thisi]) {
          errexit1(cinfo, JMessageCode.jerrBadScanScript, scanno);
        }
        componentSent[thisi] = true;
      }
    }
  }

  // Now verify that everything got sent.
  if (cinfo.progressiveMode) {
    // For progressive mode, we only check that at least some DC data
    // got sent for each component.
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      if (lastBitpos[ci][0] < 0) {
        errexit(cinfo, JMessageCode.jerrMissingData);
      }
    }
  } else {
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      if (!componentSent[ci]) {
        errexit(cinfo, JMessageCode.jerrMissingData);
      }
    }
  }
}

// ============================================================
// select_scan_parameters
// ============================================================

void _selectScanParameters(JpegCompress cinfo) {
  if (cinfo.scanInfo.isNotEmpty) {
    // Prepare for current scan --- the script is already validated
    final master = _getMaster(cinfo);
    final scanptr = cinfo.scanInfo[master.scanNumber];

    cinfo.compsInScan = scanptr.compsInScan;
    for (int ci = 0; ci < scanptr.compsInScan; ci++) {
      cinfo.curCompInfo[ci] = cinfo.compInfo[scanptr.componentIndex[ci]];
    }
    cinfo.ss = scanptr.ss;
    cinfo.se = scanptr.se;
    cinfo.ah = scanptr.ah;
    cinfo.al = scanptr.al;
  } else {
    // Prepare for single sequential-JPEG scan containing all components
    if (cinfo.numComponents > maxCompsInScan) {
      errexit2(
        cinfo,
        JMessageCode.jerrComponentCount,
        cinfo.numComponents,
        maxCompsInScan,
      );
    }
    cinfo.compsInScan = cinfo.numComponents;
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      cinfo.curCompInfo[ci] = cinfo.compInfo[ci];
    }
    if (!cinfo.master!.lossless) {
      cinfo.ss = 0;
      cinfo.se = dctSize2 - 1;
      cinfo.ah = 0;
      cinfo.al = 0;
    }
  }
}

// ============================================================
// per_scan_setup
// ============================================================

void _perScanSetup(JpegCompress cinfo) {
  int dataUnit = cinfo.master!.lossless ? 1 : dctSize;

  if (cinfo.compsInScan == 1) {
    // Noninterleaved (single-component) scan
    final compptr = cinfo.curCompInfo[0];

    // Overall image size in MCUs
    cinfo.mcusPerRow = compptr.widthInBlocks;
    cinfo.mcuRowsInScan = compptr.heightInBlocks;

    // For noninterleaved scan, always one block per MCU
    compptr.mcuWidth = 1;
    compptr.mcuHeight = 1;
    compptr.mcuBlocks = 1;
    compptr.mcuSampleWidth = dataUnit;
    compptr.lastColWidth = 1;
    // For noninterleaved scans, it is convenient to define last_row_height
    // as the number of block rows present in the last iMCU row.
    int tmp = compptr.heightInBlocks % compptr.vSampFactor;
    if (tmp == 0) tmp = compptr.vSampFactor;
    compptr.lastRowHeight = tmp;

    // Prepare array describing MCU composition
    cinfo.blocksInMcu = 1;
    cinfo.mcuMembership[0] = 0;
  } else {
    // Interleaved (multi-component) scan
    if (cinfo.compsInScan <= 0 || cinfo.compsInScan > maxCompsInScan) {
      errexit2(
        cinfo,
        JMessageCode.jerrComponentCount,
        cinfo.compsInScan,
        maxCompsInScan,
      );
    }

    // Overall image size in MCUs
    cinfo.mcusPerRow = jdivRoundUp(
      cinfo.jpegWidth,
      cinfo.maxHSampFactor * dataUnit,
    );
    cinfo.mcuRowsInScan = jdivRoundUp(
      cinfo.jpegHeight,
      cinfo.maxVSampFactor * dataUnit,
    );

    cinfo.blocksInMcu = 0;

    for (int ci = 0; ci < cinfo.compsInScan; ci++) {
      final compptr = cinfo.curCompInfo[ci];
      // Sampling factors give # of blocks of component in each MCU
      compptr.mcuWidth = compptr.hSampFactor;
      compptr.mcuHeight = compptr.vSampFactor;
      compptr.mcuBlocks = compptr.mcuWidth * compptr.mcuHeight;
      compptr.mcuSampleWidth = compptr.mcuWidth * dataUnit;
      // Figure number of non-dummy blocks in last MCU column & row
      int tmp = compptr.widthInBlocks % compptr.mcuWidth;
      if (tmp == 0) tmp = compptr.mcuWidth;
      compptr.lastColWidth = tmp;
      tmp = compptr.heightInBlocks % compptr.mcuHeight;
      if (tmp == 0) tmp = compptr.mcuHeight;
      compptr.lastRowHeight = tmp;
      // Prepare array describing MCU composition
      int mcublks = compptr.mcuBlocks;
      if (cinfo.blocksInMcu + mcublks > cMaxBlocksInMcu) {
        errexit(cinfo, JMessageCode.jerrBadMcuSize);
      }
      while (mcublks-- > 0) {
        cinfo.mcuMembership[cinfo.blocksInMcu++] = ci;
      }
    }
  }

  // Convert restart specified in rows to actual MCU count.
  // Note that count must fit in 16 bits, so we provide limiting.
  if (cinfo.restartInRows > 0) {
    int nominal = cinfo.restartInRows * cinfo.mcusPerRow;
    if (nominal > 65535) nominal = 65535;
    cinfo.restartInterval = nominal;
  }
}

// ============================================================
// prepare_for_pass
// ============================================================

void _prepareForPass(JpegCompress cinfo) {
  final master = _getMaster(cinfo);

  switch (master.passType) {
    case _mainPass:
      // Initial pass: will collect input data, and do either Huffman
      // optimization or data output for the first scan.
      _selectScanParameters(cinfo);
      _perScanSetup(cinfo);
      if (!cinfo.rawDataIn) {
        cinfo.cconvert!.startPass!(cinfo);
        cinfo.downsample!.startPass!(cinfo);
        cinfo.prep!.startPass!(cinfo, JBufMode.passThru);
      }
      cinfo.fdct!.startPass!(cinfo);
      cinfo.entropy!.startPass!(cinfo, cinfo.optimizeCoding);
      cinfo.coef!.startPass!(
        cinfo,
        master.totalPasses > 1 ? JBufMode.saveAndPass : JBufMode.passThru,
      );
      cinfo.main!.startPass!(cinfo, JBufMode.passThru);
      if (cinfo.optimizeCoding) {
        // No immediate data output; postpone writing frame/scan headers
        master.callPassStartup = false;
      } else {
        // Will write frame/scan headers at first jpeg_write_scanlines call
        master.callPassStartup = true;
      }
      break;

    case _huffOptPass:
      // Do Huffman optimization for a scan after the first one.
      _selectScanParameters(cinfo);
      _perScanSetup(cinfo);
      if (cinfo.ss != 0 ||
          cinfo.ah == 0 ||
          cinfo.arithCode ||
          cinfo.master!.lossless) {
        cinfo.entropy!.startPass!(cinfo, true);
        cinfo.coef!.startPass!(cinfo, JBufMode.crankDest);
        master.callPassStartup = false;
        break;
      }
      // Special case: Huffman DC refinement scans need no Huffman table
      // and therefore we can skip the optimization pass for them.
      master.passType = _outputPass;
      master.passNumber++;
      // Fall through to output_pass
      // Do a data-output pass.
      // We need not repeat per-scan setup if prior optimization pass did it.
      if (!cinfo.optimizeCoding) {
        _selectScanParameters(cinfo);
        _perScanSetup(cinfo);
      }
      cinfo.entropy!.startPass!(cinfo, false);
      cinfo.coef!.startPass!(cinfo, JBufMode.crankDest);
      // We emit frame/scan headers now
      if (master.scanNumber == 0) {
        cinfo.marker!.writeFrameHeader!(cinfo);
      }
      cinfo.marker!.writeScanHeader!(cinfo);
      master.callPassStartup = false;
      break;

    case _outputPass:
      // Do a data-output pass.
      // We need not repeat per-scan setup if prior optimization pass did it.
      if (!cinfo.optimizeCoding) {
        _selectScanParameters(cinfo);
        _perScanSetup(cinfo);
      }
      cinfo.entropy!.startPass!(cinfo, false);
      cinfo.coef!.startPass!(cinfo, JBufMode.crankDest);
      // We emit frame/scan headers now
      if (master.scanNumber == 0) {
        cinfo.marker!.writeFrameHeader!(cinfo);
      }
      cinfo.marker!.writeScanHeader!(cinfo);
      master.callPassStartup = false;
      break;

    default:
      errexit(cinfo, JMessageCode.jerrNotCompiled);
  }

  master.isLastPass = (master.passNumber == master.totalPasses - 1);

  // Set up progress monitor's pass info if present
  if (cinfo.progress != null) {
    cinfo.progress!.completedPasses = master.passNumber;
    cinfo.progress!.totalPasses = master.totalPasses;
  }
}

// ============================================================
// pass_startup
// ============================================================

void _passStartup(JpegCompress cinfo) {
  cinfo.master!.callPassStartup = false; // reset flag so call only once

  cinfo.marker!.writeFrameHeader!(cinfo);
  cinfo.marker!.writeScanHeader!(cinfo);
}

// ============================================================
// finish_pass_master
// ============================================================

void _finishPassMaster(JpegCompress cinfo) {
  final master = _getMaster(cinfo);

  // The entropy coder always needs an end-of-pass call,
  // either to analyze statistics or to flush its output buffer.
  cinfo.entropy!.finishPass!(cinfo);

  // Update state for next pass
  switch (master.passType) {
    case _mainPass:
      // next pass is either output of scan 0 (after optimization)
      // or output of scan 1 (if no optimization).
      master.passType = _outputPass;
      if (!cinfo.optimizeCoding) {
        master.scanNumber++;
      }
      break;
    case _huffOptPass:
      // next pass is always output of current scan
      master.passType = _outputPass;
      break;
    case _outputPass:
      // next pass is either optimization or output of next scan
      if (cinfo.optimizeCoding) {
        master.passType = _huffOptPass;
      }
      master.scanNumber++;
      break;
  }

  master.passNumber++;
}

// ============================================================
// jinit_c_master_control
// ============================================================

/// Initialize master compression control.
void jinitCMasterControl(JpegCompress cinfo, bool transcodeOnly) {
  final master = MyCompMaster();
  // The base master struct was allocated by jpegCreateCompress and may
  // already carry extension parameters (e.g. the lossless flag set by
  // jpegEnableLossless); preserve them when installing the full master.
  master.lossless = cinfo.master!.lossless;
  cinfo.master = master;

  bool emptyHuffTables = true;

  master.prepareForPass = _prepareForPass;
  master.passStartup = _passStartup;
  master.finishPass = _finishPassMaster;
  master.isLastPass = false;

  if (cinfo.scanInfo.isNotEmpty) {
    _validateScript(cinfo);
  } else {
    cinfo.progressiveMode = false;
    cinfo.numScans = 1;
  }

  // Disable smoothing and subsampling in lossless mode, since those are lossy
  // algorithms.  Set the JPEG colorspace to the input colorspace.  Disable raw
  // (downsampled) data input, because it isn't particularly useful without
  // subsampling and has not been tested in lossless mode.
  if (cinfo.master!.lossless) {
    cinfo.rawDataIn = false;
    cinfo.smoothingFactor = 0;
    jpegDefaultColorspace(cinfo);
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      compptr.hSampFactor = 1;
      compptr.vSampFactor = 1;
    }
  }

  // Validate parameters, determine derived values
  _initialSetup(cinfo, transcodeOnly);

  if (cinfo.arithCode) {
    cinfo.optimizeCoding = false;
  } else {
    if (cinfo.master!.lossless || cinfo.progressiveMode) {
      cinfo.optimizeCoding = true; // assume default tables no good for
      // progressive mode or lossless mode
    }
    for (int i = 0; i < numHuffTbls; i++) {
      if (cinfo.dcHuffTblPtrs[i] != null || cinfo.acHuffTblPtrs[i] != null) {
        emptyHuffTables = false;
        break;
      }
    }
    if (cinfo.dataPrecision == 12 &&
        !cinfo.optimizeCoding &&
        (emptyHuffTables || _usingStdHuffTables(cinfo))) {
      cinfo.optimizeCoding = true; // assume default tables no good for
      // 12-bit data precision
    }
  }

  // Initialize my private state
  if (transcodeOnly) {
    // no main pass in transcoding
    if (cinfo.optimizeCoding) {
      master.passType = _huffOptPass;
    } else {
      master.passType = _outputPass;
    }
  } else {
    // for normal compression, first pass is always this type:
    master.passType = _mainPass;
  }
  master.scanNumber = 0;
  master.passNumber = 0;
  if (cinfo.optimizeCoding) {
    master.totalPasses = cinfo.numScans * 2;
  } else {
    master.totalPasses = cinfo.numScans;
  }

  master.jpegVersion = 'libjpeg-turbo-dart';
}
