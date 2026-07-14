/*
 * jccoefct.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1997, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2022, 2024-2025, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains the coefficient buffer controller for compression.
 * This controller is the top level of the lossy JPEG compressor proper.
 * The coefficient buffer lies between forward-DCT and entropy encoding steps.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jutils.dart';

// ============================================================
// Private buffer controller object
// ============================================================

class _MyCoefController extends JpegCCoefController {
  /// iMCU row # within image
  int imcuRowNum = 0;

  /// counts MCUs processed in current row
  int mcuCtr = 0;

  /// counts MCU rows within iMCU row
  int mcuVertOffset = 0;

  /// number of such rows needed
  int mcuRowsPerImcuRow = 0;

  /// For single-pass compression, it's sufficient to buffer just one MCU.
  /// In multi-pass modes, this array points to the current MCU's blocks
  /// within the virtual arrays.
  List<JBlockRow> mcuBuffer = List<JBlockRow>.filled(cMaxBlocksInMcu, []);

  /// In multi-pass modes, we need a virtual block array for each component.
  List<JvirtBarrayPtr?> wholeImage = List<JvirtBarrayPtr?>.filled(
    maxComponents,
    null,
  );
}

_MyCoefController _getCoef(JpegCompress cinfo) =>
    cinfo.coef as _MyCoefController;

// ============================================================
// start_iMCU_row — reset within-iMCU-row counters for a new row
// ============================================================

void _startImcuRow(JpegCompress cinfo) {
  final coef = _getCoef(cinfo);

  // In an interleaved scan, an MCU row is the same as an iMCU row.
  // In a noninterleaved scan, an iMCU row has v_samp_factor MCU rows.
  // But at the bottom of the image, process only what's left.
  if (cinfo.compsInScan > 1) {
    coef.mcuRowsPerImcuRow = 1;
  } else {
    if (coef.imcuRowNum < (cinfo.totalImcuRows - 1)) {
      coef.mcuRowsPerImcuRow = cinfo.curCompInfo[0].vSampFactor;
    } else {
      coef.mcuRowsPerImcuRow = cinfo.curCompInfo[0].lastRowHeight;
    }
  }

  coef.mcuCtr = 0;
  coef.mcuVertOffset = 0;
}

// ============================================================
// start_pass_coef — initialize for a processing pass
// ============================================================

void _startPassCoef(JpegCompress cinfo, JBufMode passMode) {
  final coef = _getCoef(cinfo);

  coef.imcuRowNum = 0;
  _startImcuRow(cinfo);

  switch (passMode) {
    case JBufMode.passThru:
      if (coef.wholeImage[0] != null) {
        errexit(cinfo, JMessageCode.jerrBadBufferMode);
      }
      coef.compressData = _compressData;
      break;
    case JBufMode.saveAndPass:
      if (coef.wholeImage[0] == null) {
        errexit(cinfo, JMessageCode.jerrBadBufferMode);
      }
      coef.compressData = _compressFirstPass;
      break;
    case JBufMode.crankDest:
      if (coef.wholeImage[0] == null) {
        errexit(cinfo, JMessageCode.jerrBadBufferMode);
      }
      coef.compressData = _compressOutput;
      break;
    default:
      errexit(cinfo, JMessageCode.jerrBadBufferMode);
  }
}

// ============================================================
// compress_data — single-pass case
// ============================================================

/// Process some data in the single-pass case.
/// We process the equivalent of one fully interleaved MCU row ("iMCU" row)
/// per call, ie, v_samp_factor block rows for each component in the image.
/// Returns true if the iMCU row is completed, false if suspended.
///
/// NB: input_buf contains a plane for each component in image,
/// which we index according to the component's SOF position.
bool _compressData(JpegCompress cinfo, JSampImage? inputBuf) {
  final coef = _getCoef(cinfo);
  int mcuColNum; // index of current MCU within row
  final lastMcuCol = cinfo.mcusPerRow - 1;
  final lastImcuRow = cinfo.totalImcuRows - 1;

  // Loop to write as much as one whole iMCU row
  for (
    int yoffset = coef.mcuVertOffset;
    yoffset < coef.mcuRowsPerImcuRow;
    yoffset++
  ) {
    for (mcuColNum = coef.mcuCtr; mcuColNum <= lastMcuCol; mcuColNum++) {
      // Determine where data comes from in input_buf and do the DCT thing.
      // Each call on forward_DCT processes a horizontal row of DCT blocks
      // as wide as an MCU; we rely on having allocated the MCU_buffer[] blocks
      // sequentially.  Dummy blocks at the right or bottom edge are filled in
      // specially.  The data in them does not matter for image reconstruction,
      // so we fill them with values that will encode to the smallest amount of
      // data, viz: all zeroes in the AC entries, DC entries equal to previous
      // block's DC value.
      int blkn = 0;
      for (int ci = 0; ci < cinfo.compsInScan; ci++) {
        final compptr = cinfo.curCompInfo[ci];
        int blockcnt = (mcuColNum < lastMcuCol)
            ? compptr.mcuWidth
            : compptr.lastColWidth;
        int xpos = mcuColNum * compptr.mcuSampleWidth;
        int ypos = yoffset * dctSize; // ypos == (yoffset+yindex) * DCTSIZE
        for (int yindex = 0; yindex < compptr.mcuHeight; yindex++) {
          if (coef.imcuRowNum < lastImcuRow ||
              yoffset + yindex < compptr.lastRowHeight) {
            cinfo.fdct!.forwardDct!(
              cinfo,
              compptr,
              inputBuf![compptr.componentIndex],
              coef.mcuBuffer[blkn],
              ypos,
              xpos,
              blockcnt,
            );
            if (blockcnt < compptr.mcuWidth) {
              // Create some dummy blocks at the right edge of the image.
              for (int bi = blockcnt; bi < compptr.mcuWidth; bi++) {
                // Zero the dummy block
                for (int j = 0; j < dctSize2; j++) {
                  coef.mcuBuffer[blkn + bi][0][j] = 0;
                }
                // Copy DC from previous block
                if (bi > 0) {
                  coef.mcuBuffer[blkn + bi][0][0] =
                      coef.mcuBuffer[blkn + bi - 1][0][0];
                }
              }
            }
          } else {
            // Create a row of dummy blocks at the bottom of the image.
            for (int bi = 0; bi < compptr.mcuWidth; bi++) {
              for (int j = 0; j < dctSize2; j++) {
                coef.mcuBuffer[blkn + bi][0][j] = 0;
              }
            }
            // Copy DC from previous block
            if (blkn > 0) {
              for (int bi = 0; bi < compptr.mcuWidth; bi++) {
                coef.mcuBuffer[blkn + bi][0][0] =
                    coef.mcuBuffer[blkn - 1][0][0];
              }
            }
          }
          blkn += compptr.mcuWidth;
          ypos += dctSize;
        }
      }
      // Try to write the MCU.  In event of a suspension failure, we will
      // re-DCT the MCU on restart (a bit inefficient, could be fixed...)
      if (!cinfo.entropy!.encodeMcu!(cinfo, coef.mcuBuffer)) {
        // Suspension forced; update state counters and exit
        coef.mcuVertOffset = yoffset;
        coef.mcuCtr = mcuColNum;
        return false;
      }
    }
    // Completed an MCU row, but perhaps not an iMCU row
    coef.mcuCtr = 0;
  }
  // Completed the iMCU row, advance counters for next one
  coef.imcuRowNum++;
  _startImcuRow(cinfo);
  return true;
}

// ============================================================
// compress_first_pass — multi-pass case, first pass
// ============================================================

/// Process some data in the first pass of a multi-pass case.
/// We process the equivalent of one fully interleaved MCU row ("iMCU" row)
/// per call, ie, v_samp_factor block rows for each component in the image.
/// This amount of data is read from the source buffer, DCT'd and quantized,
/// and saved into the virtual arrays.
bool _compressFirstPass(JpegCompress cinfo, JSampImage? inputBuf) {
  final coef = _getCoef(cinfo);
  final lastImcuRow = cinfo.totalImcuRows - 1;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    // Align the virtual buffer for this component.
    final buffer = cinfo.mem!.accessVirtBarray!(
      cinfo,
      coef.wholeImage[ci]!,
      coef.imcuRowNum * compptr.vSampFactor,
      compptr.vSampFactor,
      true,
    );

    // Count non-dummy DCT block rows in this iMCU row.
    int blockRows;
    if (coef.imcuRowNum < lastImcuRow) {
      blockRows = compptr.vSampFactor;
    } else {
      // NB: can't use last_row_height here, since may not be set!
      blockRows = compptr.heightInBlocks % compptr.vSampFactor;
      if (blockRows == 0) blockRows = compptr.vSampFactor;
    }

    int blocksAcross = compptr.widthInBlocks;
    int hSampFactor = compptr.hSampFactor;
    // Count number of dummy blocks to be added at the right margin.
    int ndummy = blocksAcross % hSampFactor;
    if (ndummy > 0) ndummy = hSampFactor - ndummy;

    // Perform DCT for all non-dummy blocks in this iMCU row.
    for (int blockRow = 0; blockRow < blockRows; blockRow++) {
      final thisblockrow = buffer[blockRow];
      cinfo.fdct!.forwardDct!(
        cinfo,
        compptr,
        inputBuf![ci],
        thisblockrow,
        blockRow * dctSize,
        0,
        blocksAcross,
      );
      if (ndummy > 0) {
        // Create dummy blocks at the right edge of the image.
        int lastDc = thisblockrow[blocksAcross - 1][0];
        for (int bi = 0; bi < ndummy; bi++) {
          // Zero the block
          for (int j = 0; j < dctSize2; j++) {
            thisblockrow[blocksAcross + bi][j] = 0;
          }
          thisblockrow[blocksAcross + bi][0] = lastDc;
        }
      }
    }

    // If at end of image, create dummy block rows as needed.
    if (coef.imcuRowNum == lastImcuRow) {
      blocksAcross += ndummy; // include lower right corner
      int mcusAcross = blocksAcross ~/ hSampFactor;
      for (
        int blockRow = blockRows;
        blockRow < compptr.vSampFactor;
        blockRow++
      ) {
        final thisblockrow = buffer[blockRow];
        final lastblockrow = buffer[blockRow - 1];
        // Zero the row
        for (int bi = 0; bi < blocksAcross; bi++) {
          for (int j = 0; j < dctSize2; j++) {
            thisblockrow[bi][j] = 0;
          }
        }
        // Within each MCU, the dummy blocks' DC values must match the last
        // real block's DC value (C advances thisblockrow/lastblockrow by
        // h_samp_factor per MCU; we track the offset explicitly).
        int blkOffset = 0;
        for (int mcuIndex = 0; mcuIndex < mcusAcross; mcuIndex++) {
          final lastDc = lastblockrow[blkOffset + hSampFactor - 1][0];
          for (int bi = 0; bi < hSampFactor; bi++) {
            thisblockrow[blkOffset + bi][0] = lastDc;
          }
          blkOffset += hSampFactor;
        }
      }
    }
  }

  // NB: _compressOutput will increment imcuRowNum if successful.
  // A suspension return will result in redoing all the work above next time.

  // Emit data to the entropy encoder, sharing code with subsequent passes
  return _compressOutput(cinfo, inputBuf);
}

// ============================================================
// compress_output — multi-pass case, subsequent passes
// ============================================================

/// Process some data in subsequent passes of a multi-pass case.
/// We process the equivalent of one fully interleaved MCU row ("iMCU" row)
/// per call, ie, v_samp_factor block rows for each component in the scan.
/// The data is obtained from the virtual arrays and fed to the entropy coder.
/// Returns true if the iMCU row is completed, false if suspended.
///
/// NB: input_buf is ignored; it is likely to be a null pointer.
bool _compressOutput(JpegCompress cinfo, JSampImage? inputBuf) {
  final coef = _getCoef(cinfo);
  int mcuColNum; // index of current MCU within row

  List<JBlockArray> buffer = List<JBlockArray>.filled(maxCompsInScan, []);

  // Align the virtual buffers for the components used in this scan.
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    buffer[ci] = cinfo.mem!.accessVirtBarray!(
      cinfo,
      coef.wholeImage[compptr.componentIndex]!,
      coef.imcuRowNum * compptr.vSampFactor,
      compptr.vSampFactor,
      false,
    );
  }

  // Loop to process one whole iMCU row
  for (
    int yoffset = coef.mcuVertOffset;
    yoffset < coef.mcuRowsPerImcuRow;
    yoffset++
  ) {
    for (mcuColNum = coef.mcuCtr; mcuColNum < cinfo.mcusPerRow; mcuColNum++) {
      // Construct list of pointers to DCT blocks belonging to this MCU
      int blkn = 0; // index of current DCT block within MCU
      for (int ci = 0; ci < cinfo.compsInScan; ci++) {
        final compptr = cinfo.curCompInfo[ci];
        int startCol = mcuColNum * compptr.mcuWidth;
        for (int yindex = 0; yindex < compptr.mcuHeight; yindex++) {
          for (int xindex = 0; xindex < compptr.mcuWidth; xindex++) {
            coef.mcuBuffer[blkn] = [
              buffer[ci][yindex + yoffset][startCol + xindex],
            ];
            blkn++;
          }
        }
      }
      // Try to write the MCU.
      if (!cinfo.entropy!.encodeMcu!(cinfo, coef.mcuBuffer)) {
        // Suspension forced; update state counters and exit
        coef.mcuVertOffset = yoffset;
        coef.mcuCtr = mcuColNum;
        return false;
      }
    }
    // Completed an MCU row, but perhaps not an iMCU row
    coef.mcuCtr = 0;
  }
  // Completed the iMCU row, advance counters for next one
  coef.imcuRowNum++;
  _startImcuRow(cinfo);
  return true;
}

// ============================================================
// Initialize coefficient buffer controller.
// ============================================================

void jinitCCoefController(JpegCompress cinfo, bool needFullBuffer) {
  final coef = _MyCoefController();
  cinfo.coef = coef;
  coef.startPass = _startPassCoef;

  // Create the coefficient buffer.
  if (needFullBuffer) {
    // Allocate a full-image virtual array for each component,
    // padded to a multiple of samp_factor DCT blocks in each direction.
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      coef.wholeImage[ci] = cinfo.mem!.requestVirtBarray!(
        cinfo,
        jpoolImage,
        false,
        jroundUp(compptr.widthInBlocks, compptr.hSampFactor),
        jroundUp(compptr.heightInBlocks, compptr.vSampFactor),
        compptr.vSampFactor,
      );
    }
  } else {
    // We only need a single-MCU buffer.
    // Mirror the C layout: one flat pool of C_MAX_BLOCKS_IN_MCU blocks with
    // MCU_buffer[i] pointing at block i and extending to the end of the
    // pool (C: MCU_buffer[i] = buffer[0] + i).  forward_DCT writes several
    // consecutive blocks through MCU_buffer[blkn], and the entropy encoder
    // reads them back individually via MCU_buffer[blkn + k][0], so the row
    // views must share the underlying block objects.
    final blocks = List<JBlock>.generate(
      cMaxBlocksInMcu,
      (_) => Int16List(dctSize2),
    );
    for (int i = 0; i < cMaxBlocksInMcu; i++) {
      coef.mcuBuffer[i] = blocks.sublist(i);
    }
    coef.wholeImage[0] = null; // flag for no virtual arrays
  }
}
