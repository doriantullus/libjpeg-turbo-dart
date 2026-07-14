/*
 * jdcoefct.dart
 *
 * Dart port of jdcoefct.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1997, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright 2009 Pierre Ossman <ossman@cendio.se> for Cendio AB
 * Copyright (C) 2010, 2015-2016, 2019-2020, 2022-2026, D. R. Commander.
 * Copyright (C) 2015, 2020, Google, Inc.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains the coefficient buffer controller for decompression.
 * This controller is the top level of the lossy JPEG decompressor proper.
 * The coefficient buffer lies between entropy decoding and inverse-DCT steps.
 *
 * In buffered-image mode, this controller is the interface between
 * input-oriented processing and output-oriented processing.
 * Also, the input side (only) is used when reading a file for transcoding.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jutils.dart';

// ============================================================
// Constants for block smoothing
// ============================================================

const int savedCoefs = 10;

/// All-zero block used to clear MCU buffers via typed setRange (memmove).
final Int16List _zeroBlock = Int16List(dctSize2);

// Natural-order array positions of the first 9 zigzag-order coefficients
const int q01Pos = 1;
const int q10Pos = 8;
const int q20Pos = 16;
const int q11Pos = 9;
const int q02Pos = 2;
const int q03Pos = 3;
const int q12Pos = 10;
const int q21Pos = 17;
const int q30Pos = 24;

// ============================================================
// Private coefficient controller state (mirrors my_coef_controller)
// ============================================================

class MyCoefController extends JpegDCoefController {
  // MCU buffer: pointers to blocks for current MCU
  List<JBlock?> mcuBuffer = List<JBlock?>.filled(dMaxBlocksInMcu, null);

  // Temporary workspace for one MCU
  late List<int> workspace;

  // In multi-pass modes, virtual block array for each component
  List<JvirtBarrayPtr?> wholeImage = List<JvirtBarrayPtr?>.filled(
    maxComponents,
    null,
  );

  // When doing block smoothing, we latch coefficient Al values here
  List<int>? coefBitsLatch;

  // Persistent one-block rows handed to decode_mcu; row i wraps
  // mcuBuffer[i].  Reused across MCUs to avoid per-MCU list allocations.
  final List<JBlockRow> mcuRows = List<JBlockRow>.generate(
    dMaxBlocksInMcu,
    (_) => List<JBlock>.filled(1, const []),
  );
}

// ============================================================
// start_iMCU_row — reset within-iMCU-row counters for a new row
// ============================================================

void _startImcuRow(JpegDecompress cinfo) {
  final coef = cinfo.coef as MyCoefController;

  // In an interleaved scan, an MCU row is the same as an iMCU row.
  // In a noninterleaved scan, an iMCU row has v_samp_factor MCU rows.
  // But at the bottom of the image, process only what's left.
  if (cinfo.compsInScan > 1) {
    coef.mcuRowsPerImcuRow = 1;
  } else {
    if (cinfo.inputImcuRow < cinfo.totalImcuRows - 1) {
      coef.mcuRowsPerImcuRow = cinfo.curCompInfo[0].vSampFactor;
    } else {
      coef.mcuRowsPerImcuRow = cinfo.curCompInfo[0].lastRowHeight;
    }
  }

  coef.mcuCtr = 0;
  coef.mcuVertOffset = 0;
}

/// Public wrapper for [_startImcuRow]: in C this lives in jdcoefct.h and is
/// also called from jpeg_skip_scanlines() (jdapistd.c).
void startImcuRow(JpegDecompress cinfo) => _startImcuRow(cinfo);

// ============================================================
// start_input_pass
// ============================================================

/// Initialize for an input processing pass.
void startInputPass(JpegDecompress cinfo) {
  cinfo.inputImcuRow = 0;
  _startImcuRow(cinfo);
}

// ============================================================
// start_output_pass
// ============================================================

/// Initialize for an output processing pass.
void startOutputPass(JpegDecompress cinfo) {
  // If multipass, check to see whether to use block smoothing on this pass
  if (cinfo.coef!.coefArrays != null) {
    if (cinfo.doBlockSmoothing && _smoothingOk(cinfo)) {
      cinfo.coef!.decompressData = _decompressSmoothData;
    } else {
      cinfo.coef!.decompressData = _decompressData;
    }
  }
  cinfo.outputImcuRow = 0;
}

// ============================================================
// decompress_onepass — single-pass decompression
// ============================================================

/// Decompress and return some data in the single-pass case.
/// Returns [jpegRowCompleted], [jpegScanCompleted], or [jpegSuspended].
int decompressOnepass(JpegDecompress cinfo, JSampImage outputBuf) {
  final coef = cinfo.coef as MyCoefController;
  final lastMcuCol = cinfo.mcusPerRow - 1;
  final lastImcuRow = cinfo.totalImcuRows - 1;
  final Int16List zeroBlock = _zeroBlock;

  // Loop to process as much as one whole iMCU row
  for (
    int yoffset = coef.mcuVertOffset;
    yoffset < coef.mcuRowsPerImcuRow;
    yoffset++
  ) {
    for (int mcuColNum = coef.mcuCtr; mcuColNum <= lastMcuCol; mcuColNum++) {
      // Try to fetch an MCU. Entropy decoder expects buffer to be zeroed.
      // Typed-to-typed setRange is a memmove; fillRange is a generic
      // element loop.
      for (int i = 0; i < cinfo.blocksInMcu; i++) {
        final blk = coef.mcuBuffer[i];
        if (blk == null) {
          coef.mcuBuffer[i] = Int16List(dctSize2); // fresh list is zeroed
        } else {
          (blk as Int16List).setRange(0, dctSize2, zeroBlock);
        }
      }

      if (!cinfo.entropy!.insufficientData) {
        cinfo.master!.lastGoodImcuRow = cinfo.inputImcuRow;
      }

      // Try to fetch an MCU; entropy decoder expects buffer to be zeroed.
      // If data ran out, decode_mcu itself leaves the blocks zeroed
      // (returning uniform gray for the rest of the segment), exactly as
      // the C library does.  A false return means suspension was forced.
      for (int i = 0; i < cinfo.blocksInMcu; i++) {
        coef.mcuRows[i][0] = coef.mcuBuffer[i]!;
      }
      if (!cinfo.entropy!.decodeMcu!(cinfo, coef.mcuRows)) {
        // Suspension forced; update state counters and exit.
        coef.mcuVertOffset = yoffset;
        coef.mcuCtr = mcuColNum;
        return jpegSuspended;
      }

      // Only perform the IDCT on blocks within the desired cropping region
      if (mcuColNum >= cinfo.master!.firstImcuCol &&
          mcuColNum <= cinfo.master!.lastImcuCol) {
        int blkn = 0;
        for (int ci = 0; ci < cinfo.compsInScan; ci++) {
          final compptr = cinfo.curCompInfo[ci];

          // Don't bother to IDCT an uninteresting component
          if (!compptr.componentNeeded) {
            blkn += compptr.mcuBlocks;
            continue;
          }

          final inverseDct = cinfo.idct!.inverseDct[compptr.componentIndex]!;
          final usefulWidth = (mcuColNum < lastMcuCol)
              ? compptr.mcuWidth
              : compptr.lastColWidth;
          var outputPtr = outputBuf[compptr.componentIndex];
          final startCol =
              (mcuColNum - cinfo.master!.firstImcuCol) * compptr.mcuSampleWidth;

          for (int yindex = 0; yindex < compptr.mcuHeight; yindex++) {
            if (cinfo.inputImcuRow < lastImcuRow ||
                yoffset + yindex < compptr.lastRowHeight) {
              int outputCol = startCol;
              // The IDCT writes to outputBuf[ctr] for ctr=0..dctSize-1; we
              // need outputBuf[ctr] to be outputPtr[rowOffset + ctr], so
              // pass a list of row references.  It depends only on yindex —
              // build it once per block row, not per block.
              final rowOffset =
                  (yoffset * compptr.mcuHeight + yindex) *
                  compptr.dctVScaledSize;
              final rowView = List<JSampRow>.generate(
                compptr.dctVScaledSize,
                (r) => outputPtr[rowOffset + r],
                growable: false,
              );
              for (int xindex = 0; xindex < usefulWidth; xindex++) {
                inverseDct(
                  cinfo,
                  compptr,
                  coef.mcuBuffer[blkn + xindex]!,
                  rowView,
                  outputCol,
                );
                outputCol += compptr.dctVScaledSize;
              }
            }
            blkn += compptr.mcuWidth;
          }
        }
      }
    }
    // Completed an MCU row, but perhaps not an iMCU row
    coef.mcuCtr = 0;
  }

  // Completed the iMCU row, advance counters for next one
  cinfo.outputImcuRow++;
  if (++cinfo.inputImcuRow < cinfo.totalImcuRows) {
    _startImcuRow(cinfo);
    return jpegRowCompleted;
  }

  // Completed the scan
  cinfo.inputctl!.finishInputPass!(cinfo);
  return jpegScanCompleted;
}

// ============================================================
// dummy_consume_data
// ============================================================

/// Dummy consume-input routine for single-pass operation.
int _dummyConsumeData(JpegDecompress cinfo) {
  return jpegSuspended;
}

// ============================================================
// consume_data — multi-pass input consumption
// ============================================================

/// Consume input data and store it in the full-image coefficient buffer.
/// Returns [jpegRowCompleted], [jpegScanCompleted], or [jpegSuspended].
int consumeData(JpegDecompress cinfo) {
  final coef = cinfo.coef as MyCoefController;

  // Align the virtual buffers for the components used in this scan
  final buffer = List<JBlockArray>.filled(maxCompsInScan, []);
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    buffer[ci] = cinfo.mem!.accessVirtBarray!(
      cinfo,
      coef.wholeImage[compptr.componentIndex]!,
      cinfo.inputImcuRow * compptr.vSampFactor,
      compptr.vSampFactor,
      true,
    );
  }

  // Loop to process one whole iMCU row
  for (
    int yoffset = coef.mcuVertOffset;
    yoffset < coef.mcuRowsPerImcuRow;
    yoffset++
  ) {
    for (
      int mcuColNum = coef.mcuCtr;
      mcuColNum < cinfo.mcusPerRow;
      mcuColNum++
    ) {
      // Construct list of pointers to DCT blocks belonging to this MCU
      int blkn = 0;
      for (int ci = 0; ci < cinfo.compsInScan; ci++) {
        final compptr = cinfo.curCompInfo[ci];
        final startCol = mcuColNum * compptr.mcuWidth;
        for (int yindex = 0; yindex < compptr.mcuHeight; yindex++) {
          for (int xindex = 0; xindex < compptr.mcuWidth; xindex++) {
            coef.mcuBuffer[blkn] =
                buffer[ci][yindex + yoffset][startCol + xindex];
            blkn++;
          }
        }
      }
      // Zero-fill any remaining blocks in mcuBuffer.
      for (int i = blkn; i < cinfo.blocksInMcu; i++) {
        if (coef.mcuBuffer[i] == null) {
          coef.mcuBuffer[i] = Int16List(dctSize2);
        }
      }

      if (!cinfo.entropy!.insufficientData) {
        cinfo.master!.lastGoodImcuRow = cinfo.inputImcuRow;
      }

      // Try to fetch the MCU
      for (int i = 0; i < cinfo.blocksInMcu; i++) {
        coef.mcuRows[i][0] = coef.mcuBuffer[i] ?? Int16List(dctSize2);
      }
      if (!cinfo.entropy!.decodeMcu!(cinfo, coef.mcuRows)) {
        // Suspension forced; update state counters and exit
        coef.mcuVertOffset = yoffset;
        coef.mcuCtr = mcuColNum;
        return jpegSuspended;
      }
    }
    // Completed an MCU row, but perhaps not an iMCU row
    coef.mcuCtr = 0;
  }

  // Completed the iMCU row, advance counters for next one
  if (++cinfo.inputImcuRow < cinfo.totalImcuRows) {
    _startImcuRow(cinfo);
    return jpegRowCompleted;
  }

  // Completed the scan
  cinfo.inputctl!.finishInputPass!(cinfo);
  return jpegScanCompleted;
}

// ============================================================
// decompress_data — multi-pass output decompression
// ============================================================

/// Decompress and return some data in the multi-pass case.
/// Returns [jpegRowCompleted], [jpegScanCompleted], or [jpegSuspended].
int _decompressData(JpegDecompress cinfo, JSampImage outputBuf) {
  final coef = cinfo.coef as MyCoefController;
  final lastImcuRow = cinfo.totalImcuRows - 1;

  // Force some input to be done if we are getting ahead of the input
  while (cinfo.inputScanNumber < cinfo.outputScanNumber ||
      (cinfo.inputScanNumber == cinfo.outputScanNumber &&
          cinfo.inputImcuRow <= cinfo.outputImcuRow)) {
    if (cinfo.inputctl!.consumeInput!(cinfo) == jpegSuspended) {
      return jpegSuspended;
    }
  }

  // OK, output from the virtual arrays
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];

    // Don't bother to IDCT an uninteresting component
    if (!compptr.componentNeeded) continue;

    // Align the virtual buffer for this component
    final buffer = cinfo.mem!.accessVirtBarray!(
      cinfo,
      coef.wholeImage[ci]!,
      cinfo.outputImcuRow * compptr.vSampFactor,
      compptr.vSampFactor,
      false,
    );

    // Count non-dummy DCT block rows in this iMCU row
    int blockRows;
    if (cinfo.outputImcuRow < lastImcuRow) {
      blockRows = compptr.vSampFactor;
    } else {
      blockRows = compptr.heightInBlocks % compptr.vSampFactor;
      if (blockRows == 0) blockRows = compptr.vSampFactor;
    }

    final inverseDct = cinfo.idct!.inverseDct[ci]!;
    final outputPtr = outputBuf[ci];

    // Loop over all DCT blocks to be processed
    for (int blockRow = 0; blockRow < blockRows; blockRow++) {
      var bufferPtr = buffer[blockRow];
      int outputCol = 0;
      final firstMcuCol = cinfo.master!.firstMcuCol[ci];
      final lastMcuCol = cinfo.master!.lastMcuCol[ci];

      // The IDCT writes to outputBuf[ctr] for ctr=0..dctSize-1.
      // We need outputBuf[ctr] to be outputPtr[rowOffset + ctr].
      // Since Dart sublist creates a copy, create a list of row references.
      final rowOffset = blockRow * compptr.dctVScaledSize;
      final outputRows = <JSampRow>[
        for (int r = 0; r < compptr.dctVScaledSize; r++)
          outputPtr[rowOffset + r],
      ];

      for (int blockNum = firstMcuCol; blockNum <= lastMcuCol; blockNum++) {
        inverseDct(cinfo, compptr, bufferPtr[blockNum], outputRows, outputCol);
        outputCol += compptr.dctVScaledSize;
      }
    }
  }

  if (++cinfo.outputImcuRow < cinfo.totalImcuRows) {
    return jpegRowCompleted;
  }
  return jpegScanCompleted;
}

// ============================================================
// smoothing_ok — determine whether block smoothing is applicable
// ============================================================

/// Determine whether block smoothing is applicable and safe.
bool _smoothingOk(JpegDecompress cinfo) {
  final coef = cinfo.coef as MyCoefController;
  bool smoothingUseful = false;

  if (!cinfo.progressiveMode || cinfo.coefBits == null) {
    return false;
  }

  // Allocate latch area if not already done
  if (coef.coefBitsLatch == null) {
    coef.coefBitsLatch = List<int>.filled(
      cinfo.numComponents * 2 * savedCoefs,
      0,
    );
  }
  final coefBitsLatch = coef.coefBitsLatch!;
  var latchOffset = 0;
  var prevLatchOffset = cinfo.numComponents * savedCoefs;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];

    // All components' quantization values must already be latched
    final qtable = compptr.quantTable;
    if (qtable == null) return false;

    // Verify DC & first 9 AC quantizers are nonzero to avoid zero-divide
    if (qtable.quantval[0] == 0 ||
        qtable.quantval[q01Pos] == 0 ||
        qtable.quantval[q10Pos] == 0 ||
        qtable.quantval[q20Pos] == 0 ||
        qtable.quantval[q11Pos] == 0 ||
        qtable.quantval[q02Pos] == 0 ||
        qtable.quantval[q03Pos] == 0 ||
        qtable.quantval[q12Pos] == 0 ||
        qtable.quantval[q21Pos] == 0 ||
        qtable.quantval[q30Pos] == 0) {
      return false;
    }

    // DC values must be at least partly known for all components
    final coefBits = cinfo.coefBits![ci];
    final prevCoefBits = cinfo.coefBits![ci + cinfo.numComponents];
    if (coefBits[0] < 0) return false;

    coefBitsLatch[latchOffset] = coefBits[0];

    // Block smoothing is helpful if some AC coefficients remain inaccurate
    for (int coefi = 1; coefi < savedCoefs; coefi++) {
      if (cinfo.inputScanNumber > 1) {
        coefBitsLatch[prevLatchOffset + coefi] = prevCoefBits[coefi];
      } else {
        coefBitsLatch[prevLatchOffset + coefi] = -1;
      }
      coefBitsLatch[latchOffset + coefi] = coefBits[coefi];
      if (coefBits[coefi] != 0) {
        smoothingUseful = true;
      }
    }

    latchOffset += savedCoefs;
    prevLatchOffset += savedCoefs;
  }

  return smoothingUseful;
}

// ============================================================
// decompress_smooth_data — block smoothing variant
// ============================================================

/// Variant of decompress_data for use when doing block smoothing.
int _decompressSmoothData(JpegDecompress cinfo, JSampImage outputBuf) {
  final coef = cinfo.coef as MyCoefController;
  final lastImcuRow = cinfo.totalImcuRows - 1;

  // Force some input to be done if we are getting ahead of the input
  while (cinfo.inputScanNumber <= cinfo.outputScanNumber &&
      !cinfo.inputctl!.eoiReached) {
    if (cinfo.inputScanNumber == cinfo.outputScanNumber) {
      final delta = (cinfo.ss == 0) ? 2 : 0;
      if (cinfo.inputImcuRow > cinfo.outputImcuRow + delta) break;
    }
    if (cinfo.inputctl!.consumeInput!(cinfo) == jpegSuspended) {
      return jpegSuspended;
    }
  }

  // OK, output from the virtual arrays.
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    if (!compptr.componentNeeded) continue;

    // Count non-dummy DCT block rows in this iMCU row
    int blockRows;
    int accessRows;
    if (cinfo.outputImcuRow + 1 < lastImcuRow) {
      blockRows = compptr.vSampFactor;
      accessRows = blockRows * 3;
    } else if (cinfo.outputImcuRow < lastImcuRow) {
      blockRows = compptr.vSampFactor;
      accessRows = blockRows * 2;
    } else {
      blockRows = compptr.heightInBlocks % compptr.vSampFactor;
      if (blockRows == 0) blockRows = compptr.vSampFactor;
      accessRows = blockRows;
    }

    // Align the virtual buffer for this component.
    // In C the buffer pointer is advanced past the prior iMCU rows so that
    // negative indices reach them; Dart lists can't be indexed negatively,
    // so we keep the full strip and track the current iMCU row's base index.
    JBlockArray buffer;
    int bufBase = 0;
    if (cinfo.outputImcuRow > 1) {
      accessRows += 2 * compptr.vSampFactor; // prior two iMCU rows too
      buffer = cinfo.mem!.accessVirtBarray!(
        cinfo,
        coef.wholeImage[ci]!,
        (cinfo.outputImcuRow - 2) * compptr.vSampFactor,
        accessRows,
        false,
      );
      bufBase = 2 * compptr.vSampFactor; // point to current iMCU row
    } else if (cinfo.outputImcuRow > 0) {
      accessRows += compptr.vSampFactor; // prior iMCU row too
      buffer = cinfo.mem!.accessVirtBarray!(
        cinfo,
        coef.wholeImage[ci]!,
        (cinfo.outputImcuRow - 1) * compptr.vSampFactor,
        accessRows,
        false,
      );
      bufBase = compptr.vSampFactor; // point to current iMCU row
    } else {
      buffer = cinfo.mem!.accessVirtBarray!(
        cinfo,
        coef.wholeImage[ci]!,
        0,
        accessRows,
        false,
      );
    }

    // Fetch component-dependent info
    final coefBits = (cinfo.outputImcuRow > cinfo.master!.lastGoodImcuRow)
        ? coef.coefBitsLatch!.sublist((ci + cinfo.numComponents) * savedCoefs)
        : coef.coefBitsLatch!.sublist(ci * savedCoefs);

    // We only do DC interpolation if no AC coefficient data is available
    final changeDc =
        coefBits[1] == -1 &&
        coefBits[2] == -1 &&
        coefBits[3] == -1 &&
        coefBits[4] == -1 &&
        coefBits[5] == -1 &&
        coefBits[6] == -1 &&
        coefBits[7] == -1 &&
        coefBits[8] == -1 &&
        coefBits[9] == -1;

    final quanttbl = compptr.quantTable!;
    final q00 = quanttbl.quantval[0];
    final q01 = quanttbl.quantval[q01Pos];
    final q10 = quanttbl.quantval[q10Pos];
    final q20 = quanttbl.quantval[q20Pos];
    final q11 = quanttbl.quantval[q11Pos];
    final q02 = quanttbl.quantval[q02Pos];

    final inverseDct = cinfo.idct!.inverseDct[ci]!;
    var outputPtr = outputBuf[ci];
    final workspace = coef.workspace;
    final firstMcuCol = cinfo.master!.firstMcuCol[ci];
    final lastMcuCol = cinfo.master!.lastMcuCol[ci];
    final lastBlockColumn = compptr.widthInBlocks - 1;
    final imageBlockRows = blockRows * cinfo.totalImcuRows;

    for (int blockRow = 0; blockRow < blockRows; blockRow++) {
      final imageBlockRow = cinfo.outputImcuRow * blockRows + blockRow;
      var bufferPtr = buffer[bufBase + blockRow];

      // Rows of the output buffer this block row writes to
      // (C: output_ptr advances by _DCT_scaled_size per block row).
      final rowOffset = blockRow * compptr.dctVScaledSize;
      final outputRows = <JSampRow>[
        for (int r = 0; r < compptr.dctVScaledSize; r++)
          outputPtr[rowOffset + r],
      ];

      JBlockRow? prevBlockRow;
      JBlockRow? prevPrevBlockRow;
      JBlockRow? nextBlockRow;
      JBlockRow? nextNextBlockRow;

      if (imageBlockRow > 0) {
        prevBlockRow = buffer[bufBase + blockRow - 1];
      } else {
        prevBlockRow = bufferPtr;
      }
      if (imageBlockRow > 1) {
        prevPrevBlockRow = buffer[bufBase + blockRow - 2];
      } else {
        prevPrevBlockRow = prevBlockRow;
      }
      if (imageBlockRow < imageBlockRows - 1) {
        nextBlockRow = buffer[bufBase + blockRow + 1];
      } else {
        nextBlockRow = bufferPtr;
      }
      if (imageBlockRow < imageBlockRows - 2) {
        nextNextBlockRow = buffer[bufBase + blockRow + 2];
      } else {
        nextNextBlockRow = nextBlockRow;
      }

      // Initialize DC values for sliding-register approach
      int dc01 = prevPrevBlockRow[firstMcuCol][0];
      int dc02 = dc01, dc03 = dc01, dc04 = dc01, dc05 = dc01;
      int dc06 = prevBlockRow[firstMcuCol][0];
      int dc07 = dc06, dc08 = dc06, dc09 = dc06, dc10 = dc06;
      int dc11 = bufferPtr[firstMcuCol][0];
      int dc12 = dc11, dc13 = dc11, dc14 = dc11, dc15 = dc11;
      int dc16 = nextBlockRow[firstMcuCol][0];
      int dc17 = dc16, dc18 = dc16, dc19 = dc16, dc20 = dc16;
      int dc21 = nextNextBlockRow[firstMcuCol][0];
      int dc22 = dc21, dc23 = dc21, dc24 = dc21, dc25 = dc21;

      int outputCol = 0;

      for (int blockNum = firstMcuCol; blockNum <= lastMcuCol; blockNum++) {
        // Fetch current DCT block into workspace
        for (int i = 0; i < dctSize2; i++) {
          workspace[i] = bufferPtr[blockNum][i];
        }

        // Update DC values for sliding register
        if (blockNum == firstMcuCol && blockNum < lastBlockColumn) {
          dc04 = dc05 = prevPrevBlockRow[blockNum + 1][0];
          dc09 = dc10 = prevBlockRow[blockNum + 1][0];
          dc14 = dc15 = bufferPtr[blockNum + 1][0];
          dc19 = dc20 = nextBlockRow[blockNum + 1][0];
          dc24 = dc25 = nextNextBlockRow[blockNum + 1][0];
        }
        if (blockNum + 1 < lastBlockColumn) {
          dc05 = prevPrevBlockRow[blockNum + 2][0];
          dc10 = prevBlockRow[blockNum + 2][0];
          dc15 = bufferPtr[blockNum + 2][0];
          dc20 = nextBlockRow[blockNum + 2][0];
          dc25 = nextNextBlockRow[blockNum + 2][0];
        }

        // AC01 smoothing
        int al = coefBits[1];
        if (al != 0 && workspace[1] == 0) {
          int num =
              q00 *
              (changeDc
                  ? (-dc01 -
                        dc02 +
                        dc04 +
                        dc05 -
                        3 * dc06 +
                        13 * dc07 -
                        13 * dc09 +
                        3 * dc10 -
                        3 * dc11 +
                        38 * dc12 -
                        38 * dc14 +
                        3 * dc15 -
                        3 * dc16 +
                        13 * dc17 -
                        13 * dc19 +
                        3 * dc20 -
                        dc21 -
                        dc22 +
                        dc24 +
                        dc25)
                  : (-7 * dc11 + 50 * dc12 - 50 * dc14 + 7 * dc15));
          int pred;
          if (num >= 0) {
            pred = ((q01 << 7) + num) ~/ (q01 << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
          } else {
            pred = ((q01 << 7) - num) ~/ (q01 << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
            pred = -pred;
          }
          workspace[1] = pred;
        }

        // AC10 smoothing
        al = coefBits[2];
        if (al != 0 && workspace[8] == 0) {
          int num =
              q00 *
              (changeDc
                  ? (-dc01 -
                        3 * dc02 -
                        3 * dc03 -
                        3 * dc04 -
                        dc05 -
                        dc06 +
                        13 * dc07 +
                        38 * dc08 +
                        13 * dc09 -
                        dc10 +
                        dc16 -
                        13 * dc17 -
                        38 * dc18 -
                        13 * dc19 +
                        dc20 +
                        dc21 +
                        3 * dc22 +
                        3 * dc23 +
                        3 * dc24 +
                        dc25)
                  : (-7 * dc03 + 50 * dc08 - 50 * dc18 + 7 * dc23));
          int pred;
          if (num >= 0) {
            pred = ((q10 << 7) + num) ~/ (q10 << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
          } else {
            pred = ((q10 << 7) - num) ~/ (q10 << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
            pred = -pred;
          }
          workspace[8] = pred;
        }

        // AC20 smoothing
        al = coefBits[3];
        if (al != 0 && workspace[16] == 0) {
          int num =
              q00 *
              (changeDc
                  ? (dc03 +
                        2 * dc07 +
                        7 * dc08 +
                        2 * dc09 -
                        5 * dc12 -
                        14 * dc13 -
                        5 * dc14 +
                        2 * dc17 +
                        7 * dc18 +
                        2 * dc19 +
                        dc23)
                  : (-dc03 + 13 * dc08 - 24 * dc13 + 13 * dc18 - dc23));
          int pred;
          final q20val = q20;
          if (num >= 0) {
            pred = ((q20val << 7) + num) ~/ (q20val << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
          } else {
            pred = ((q20val << 7) - num) ~/ (q20val << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
            pred = -pred;
          }
          workspace[16] = pred;
        }

        // AC11 smoothing
        al = coefBits[4];
        if (al != 0 && workspace[9] == 0) {
          int num =
              q00 *
              (changeDc
                  ? (-dc01 +
                        dc05 +
                        9 * dc07 -
                        9 * dc09 -
                        9 * dc17 +
                        9 * dc19 +
                        dc21 -
                        dc25)
                  : (dc10 +
                        dc16 -
                        10 * dc17 +
                        10 * dc19 -
                        dc02 -
                        dc20 +
                        dc22 -
                        dc24 +
                        dc04 -
                        dc06 +
                        10 * dc07 -
                        10 * dc09));
          int pred;
          if (num >= 0) {
            pred = ((q11 << 7) + num) ~/ (q11 << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
          } else {
            pred = ((q11 << 7) - num) ~/ (q11 << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
            pred = -pred;
          }
          workspace[9] = pred;
        }

        // AC02 smoothing
        al = coefBits[5];
        if (al != 0 && workspace[2] == 0) {
          int num =
              q00 *
              (changeDc
                  ? (2 * dc07 -
                        5 * dc08 +
                        2 * dc09 +
                        dc11 +
                        7 * dc12 -
                        14 * dc13 +
                        7 * dc14 +
                        dc15 +
                        2 * dc17 -
                        5 * dc18 +
                        2 * dc19)
                  : (-dc11 + 13 * dc12 - 24 * dc13 + 13 * dc14 - dc15));
          int pred;
          if (num >= 0) {
            pred = ((q02 << 7) + num) ~/ (q02 << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
          } else {
            pred = ((q02 << 7) - num) ~/ (q02 << 8);
            if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
            pred = -pred;
          }
          workspace[2] = pred;
        }

        if (changeDc) {
          // AC03, AC12, AC21, AC30, and DC smoothing
          // (Full implementation as in the C code)
          final q03 = quanttbl.quantval[q03Pos];
          final q12 = quanttbl.quantval[q12Pos];
          final q21 = quanttbl.quantval[q21Pos];
          final q30 = quanttbl.quantval[q30Pos];

          // AC03
          al = coefBits[6];
          if (al != 0 && workspace[3] == 0) {
            int num = q00 * (dc07 - dc09 + 2 * dc12 - 2 * dc14 + dc17 - dc19);
            int pred;
            if (num >= 0) {
              pred = ((q03 << 7) + num) ~/ (q03 << 8);
              if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
            } else {
              pred = ((q03 << 7) - num) ~/ (q03 << 8);
              if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
              pred = -pred;
            }
            workspace[3] = pred;
          }

          // AC12
          al = coefBits[7];
          if (al != 0 && workspace[10] == 0) {
            int num = q00 * (dc07 - 3 * dc08 + dc09 - dc17 + 3 * dc18 - dc19);
            int pred;
            if (num >= 0) {
              pred = ((q12 << 7) + num) ~/ (q12 << 8);
              if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
            } else {
              pred = ((q12 << 7) - num) ~/ (q12 << 8);
              if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
              pred = -pred;
            }
            workspace[10] = pred;
          }

          // AC21
          al = coefBits[8];
          if (al != 0 && workspace[17] == 0) {
            int num = q00 * (dc07 - dc09 - 3 * dc12 + 3 * dc14 + dc17 - dc19);
            int pred;
            if (num >= 0) {
              pred = ((q21 << 7) + num) ~/ (q21 << 8);
              if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
            } else {
              pred = ((q21 << 7) - num) ~/ (q21 << 8);
              if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
              pred = -pred;
            }
            workspace[17] = pred;
          }

          // AC30
          al = coefBits[9];
          if (al != 0 && workspace[24] == 0) {
            int num = q00 * (dc07 + 2 * dc08 + dc09 - dc17 - 2 * dc18 - dc19);
            int pred;
            if (num >= 0) {
              pred = ((q30 << 7) + num) ~/ (q30 << 8);
              if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
            } else {
              pred = ((q30 << 7) - num) ~/ (q30 << 8);
              if (al > 0 && pred >= (1 << al)) pred = (1 << al) - 1;
              pred = -pred;
            }
            workspace[24] = pred;
          }

          // DC smoothing
          int num =
              q00 *
              (-2 * dc01 -
                  6 * dc02 -
                  8 * dc03 -
                  6 * dc04 -
                  2 * dc05 -
                  6 * dc06 +
                  6 * dc07 +
                  42 * dc08 +
                  6 * dc09 -
                  6 * dc10 -
                  8 * dc11 +
                  42 * dc12 +
                  152 * dc13 +
                  42 * dc14 -
                  8 * dc15 -
                  6 * dc16 +
                  6 * dc17 +
                  42 * dc18 +
                  6 * dc19 -
                  6 * dc20 -
                  2 * dc21 -
                  6 * dc22 -
                  8 * dc23 -
                  6 * dc24 -
                  2 * dc25);
          int pred;
          if (num >= 0) {
            pred = ((q00 << 7) + num) ~/ (q00 << 8);
          } else {
            pred = ((q00 << 7) - num) ~/ (q00 << 8);
            pred = -pred;
          }
          workspace[0] = pred;
        }

        // OK, do the IDCT — write to this block row's rows of the output
        inverseDct(cinfo, compptr, workspace, outputRows, outputCol);

        // Advance for next column — shift DC values
        dc01 = dc02;
        dc02 = dc03;
        dc03 = dc04;
        dc04 = dc05;
        dc06 = dc07;
        dc07 = dc08;
        dc08 = dc09;
        dc09 = dc10;
        dc11 = dc12;
        dc12 = dc13;
        dc13 = dc14;
        dc14 = dc15;
        dc16 = dc17;
        dc17 = dc18;
        dc18 = dc19;
        dc19 = dc20;
        dc21 = dc22;
        dc22 = dc23;
        dc23 = dc24;
        dc24 = dc25;

        outputCol += compptr.dctVScaledSize;
      }
    }
  }

  if (++cinfo.outputImcuRow < cinfo.totalImcuRows) {
    return jpegRowCompleted;
  }
  return jpegScanCompleted;
}

// ============================================================
// jinit_d_coef_controller
// ============================================================

/// Initialize coefficient buffer controller.
void jinitDCoefController(JpegDecompress cinfo, bool needFullBuffer) {
  if (cinfo.dataPrecision != 8 && cinfo.dataPrecision != 12) {
    errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  final coef = MyCoefController();
  cinfo.coef = coef;
  coef.startInputPass = startInputPass;
  coef.startOutputPass = startOutputPass;
  coef.coefBitsLatch = null;

  if (needFullBuffer) {
    // Allocate a full-image virtual array for each component
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      int accessRows = compptr.vSampFactor;
      // If block smoothing could be used, need a bigger window
      if (cinfo.progressiveMode) {
        accessRows *= 5;
      }
      coef.wholeImage[ci] = cinfo.mem!.requestVirtBarray!(
        cinfo,
        jpoolImage,
        true, // pre-zero
        jroundUp(compptr.widthInBlocks, compptr.hSampFactor),
        jroundUp(compptr.heightInBlocks, compptr.vSampFactor),
        accessRows,
      );
    }
    coef.consumeData = consumeData;
    coef.decompressData = _decompressData;
    coef.coefArrays = coef.wholeImage;
  } else {
    // We only need a single-MCU buffer
    for (int i = 0; i < dMaxBlocksInMcu; i++) {
      coef.mcuBuffer[i] = Int16List(dctSize2);
    }
    coef.consumeData = _dummyConsumeData;
    coef.decompressData = decompressOnepass;
    coef.coefArrays = null;
  }

  // Allocate the workspace buffer
  // Int16List: matches JCOEF wrap semantics and lets the IDCT kernels
  // treat all coefficient blocks monomorphically.
  coef.workspace = Int16List(dctSize2);
}
