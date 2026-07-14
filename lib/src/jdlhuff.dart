// jdlhuff.dart
//
// Dart port of jdlhuff.c.
//
// This file was part of the Independent JPEG Group's software:
// Copyright (C) 1991-1997, Thomas G. Lane.
// Lossless JPEG Modifications:
// Copyright (C) 1999, Ken Murchison.
// libjpeg-turbo Modifications:
// Copyright (C) 2022, D. R. Commander.
// Dart port:
// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// file.
//
// This file contains Huffman entropy decoding routines for lossless JPEG.
//
// Much of the complexity here has to do with supporting input suspension.
// If the data source module demands suspension, we want to be able to back
// up to the start of the current MCU.  To do this, we copy state variables
// into local working storage, and update them back to the permanent
// storage only upon successful completion of an MCU.

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jdhuff.dart';
import 'jhuff_common.dart';
import 'jerror.dart';

// ============================================================
// LhdOutputPtrInfo — output pointer positioning info
// ============================================================

/// Information used for positioning the output pointers within the output
/// difference rows.
class LhdOutputPtrInfo {
  int ci = 0;
  int yoffset = 0;
  int mcuWidth = 0;
}

// ============================================================
// LhuffEntropyDecoder — expanded decoder for lossless Huffman
// ============================================================

/// Expanded entropy decoder object for Huffman decoding in lossless mode.
///
/// Mirrors the C `lhuff_entropy_decoder` struct.
class LhuffEntropyDecoder {
  /// Bit buffer at start of MCU.
  final BitreadPermState bitstate = BitreadPermState();

  /// Derived tables (image lifespan).
  final List<DDerivedTbl?> derivedTbls = List<DDerivedTbl?>.filled(
    numHuffTbls,
    null,
  );

  /// Derived tables to be used for each data unit within an MCU.
  final List<DDerivedTbl?> curTbls = List<DDerivedTbl?>.filled(
    dMaxBlocksInMcu,
    null,
  );

  /// Output difference row/column positions for each group of data units
  /// within an MCU (the row index and column offset into diff_buf[ci]).
  final Int32List outputPtrRow = Int32List(dMaxBlocksInMcu);
  final Int32List outputPtrCol = Int32List(dMaxBlocksInMcu);

  /// Per-pointer resolved target rows for the current decode_mcus call
  /// (each is diffBuf[ci][rowIdx], an Int32List).
  final List<Int32List?> outputRows = List<Int32List?>.filled(
    dMaxBlocksInMcu,
    null,
  );

  /// Number of output pointers in use for the current MCU.
  int numOutputPtrs = 0;

  /// Output pointer positioning info.
  final List<LhdOutputPtrInfo> outputPtrInfo = List<LhdOutputPtrInfo>.generate(
    dMaxBlocksInMcu,
    (_) => LhdOutputPtrInfo(),
  );

  /// Index of the proper output pointer for each data unit within an MCU.
  final Int32List outputPtrIndex = Int32List(dMaxBlocksInMcu);

  /// Whether insufficient data has been reported.
  bool insufficientData = false;

  /// Cached working state, reused across calls (C keeps this on the stack).
  final BitreadWorkingState workState = BitreadWorkingState();
  bool workStateInit = false;
}

// ============================================================
// start_pass_lhuff_decoder — initialize for a lossless Huffman scan
// ============================================================

/// Initialize for a Huffman-compressed scan (lossless mode).
void startPassLhuffDecoder(JpegDecompress cinfo) {
  final entropy = cinfo.entropy!.impl as LhuffEntropyDecoder;

  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    final dctbl = compptr.dcTblNo;
    // Make sure requested tables are present.
    if (dctbl < 0 ||
        dctbl >= numHuffTbls ||
        cinfo.dcHuffTblPtrs[dctbl] == null) {
      throw JpegError('No Huffman table $dctbl', JMessageCode.jerrNoHuffTable);
    }
    // Compute derived values for Huffman tables.
    final htbl = cinfo.dcHuffTblPtrs[dctbl]!;
    entropy.derivedTbls[dctbl] = jpegMakeDDerivedTbl(
      true,
      htbl,
      lossless: true,
      dtbl: entropy.derivedTbls[dctbl],
    );
  }

  // Precalculate decoding info for each sample in an MCU of this scan.
  var sampn = 0;
  var ptrn = 0;
  while (sampn < cinfo.blocksInMcu) {
    final compptr = cinfo.curCompInfo[cinfo.mcuMembership[sampn]];
    final ci = compptr.componentIndex;
    for (var yoffset = 0; yoffset < compptr.mcuHeight; yoffset++, ptrn++) {
      // Precalculate the setup info for each output pointer.
      entropy.outputPtrInfo[ptrn].ci = ci;
      entropy.outputPtrInfo[ptrn].yoffset = yoffset;
      entropy.outputPtrInfo[ptrn].mcuWidth = compptr.mcuWidth;
      for (var xoffset = 0; xoffset < compptr.mcuWidth; xoffset++, sampn++) {
        // Precalculate the output pointer index for each sample.
        entropy.outputPtrIndex[sampn] = ptrn;
        // Precalculate which table to use for each sample.
        entropy.curTbls[sampn] = entropy.derivedTbls[compptr.dcTblNo];
      }
    }
  }
  entropy.numOutputPtrs = ptrn;

  // Initialize bitread state variables.
  entropy.bitstate.bitsLeft = 0;
  entropy.bitstate.getBuffer = 0;
  entropy.insufficientData = false;
}

// ============================================================
// process_restart — check for restart marker & resynchronize
// ============================================================

/// Check for a restart marker & resynchronize decoder.
/// Returns `false` if must suspend.
bool processRestartLhuff(JpegDecompress cinfo) {
  final entropy = cinfo.entropy!.impl as LhuffEntropyDecoder;

  // Throw away any unused bits remaining in bit buffer.
  final discardedBytes = entropy.bitstate.bitsLeft ~/ 8;
  cinfo.marker!.discardedBytes += discardedBytes;
  entropy.bitstate.bitsLeft = 0;

  // Advance past the RSTn marker.
  if (cinfo.marker!.readRestartMarker == null ||
      !(cinfo.marker!.readRestartMarker as bool Function(JpegDecompress))(
        cinfo,
      )) {
    return false;
  }

  // Reset out-of-data flag, unless read_restart_marker left us smack up
  // against a marker.
  if (cinfo.unreadMarker == 0) {
    entropy.insufficientData = false;
  }

  return true;
}

// ============================================================
// _loadBitState — load bit reading state from cinfo
// ============================================================

/// Set up the cached [BitreadWorkingState] from the entropy decoder's
/// permanent state (the state object and fill callback are reused across
/// calls; C keeps this on the stack).
BitreadWorkingState _loadBitState(
  JpegDecompress cinfo,
  LhuffEntropyDecoder entropy,
) {
  final state = entropy.workState;
  state.getBuffer = entropy.bitstate.getBuffer;
  state.bitsLeft = entropy.bitstate.bitsLeft;
  state.insufficientData = entropy.insufficientData;
  state.unreadMarker = cinfo.unreadMarker;
  final src = cinfo.src!;
  state.inputBytes = src.buffer;
  state.inputOffset = src.nextInputByte;
  state.bytesInBuffer = src.bytesInBuffer;
  if (!entropy.workStateInit) {
    entropy.workStateInit = true;
    state.fillInputBuffer = () {
      if (src.fillInputBuffer == null || !src.fillInputBuffer!(cinfo)) {
        return false;
      }
      state.inputBytes = src.buffer;
      state.inputOffset = src.nextInputByte;
      state.bytesInBuffer = src.bytesInBuffer;
      return true;
    };
  }
  return state;
}

/// Save bit reading state back to the entropy decoder and cinfo.
/// [getBuffer]/[bitsLeft] are the local register values, which hold the
/// latest bit positions (the state object is only updated by
/// jpegFillBitBuffer).
void _saveBitState(
  JpegDecompress cinfo,
  LhuffEntropyDecoder entropy,
  BitreadWorkingState state,
  int getBuffer,
  int bitsLeft,
) {
  entropy.bitstate.getBuffer = getBuffer;
  entropy.bitstate.bitsLeft = bitsLeft;
  entropy.insufficientData = state.insufficientData;
  cinfo.unreadMarker = state.unreadMarker;
  final src = cinfo.src!;
  src.nextInputByte = state.inputOffset;
  src.bytesInBuffer = state.bytesInBuffer;
}

// ============================================================
// decode_mcus — decode nMCU MCUs' worth of differences
// ============================================================

/// Decode and return [nMcu] MCUs' worth of Huffman-compressed differences.
///
/// Each MCU is also disassembled and placed accordingly in [diffBuf].
///
/// [mcuColNum] specifies the column of the first MCU being requested within
/// the MCU row.
///
/// Returns the number of MCUs decoded.  This may be less than [nMcu] if the
/// data source requested suspension.
int decodeMcus(
  JpegDecompress cinfo,
  List<List<List<int>>> diffBuf,
  int mcuRowNum,
  int mcuColNum,
  int nMcu,
) {
  final entropy = cinfo.entropy!.impl as LhuffEntropyDecoder;

  // Set output pointer locations based on MCU_col_num, and resolve the
  // per-pointer target rows once (they are fixed for this call).
  for (var ptrn = 0; ptrn < entropy.numOutputPtrs; ptrn++) {
    final info = entropy.outputPtrInfo[ptrn];
    entropy.outputPtrRow[ptrn] = mcuRowNum + info.yoffset;
    entropy.outputPtrCol[ptrn] = mcuColNum * info.mcuWidth;
    entropy.outputRows[ptrn] =
        diffBuf[info.ci][mcuRowNum + info.yoffset] as Int32List;
  }

  // If we've run out of data, zero out the buffers and return.
  if (entropy.insufficientData) {
    for (var ptrn = 0; ptrn < entropy.numOutputPtrs; ptrn++) {
      final mcuWidth = entropy.outputPtrInfo[ptrn].mcuWidth;
      final row = entropy.outputRows[ptrn]!;
      final colOffset = entropy.outputPtrCol[ptrn];
      for (var mcu = 0; mcu < nMcu; mcu++) {
        for (var x = 0; x < mcuWidth; x++) {
          row[colOffset + mcu * mcuWidth + x] = 0;
        }
      }
    }
    // Reset the undifferencer by calling start_pass on the idct.
    cinfo.idct?.startPass?.call(cinfo);
    return nMcu;
  }

  // Load up working state (bit-reader registers live in locals, as
  // jdlhuff.c does with register variables).
  final brState = _loadBitState(cinfo, entropy);
  int getBuffer = brState.getBuffer;
  int bitsLeft = brState.bitsLeft;

  final blocksInMcu = cinfo.blocksInMcu;
  final curTbls = entropy.curTbls;
  final outputPtrIndex = entropy.outputPtrIndex;
  final outputPtrCol = entropy.outputPtrCol;
  final outputRows = entropy.outputRows;
  const int lookMask = (1 << huffLookahead) - 1;

  // Outer loop handles the number of MCUs requested.
  for (var mcuNum = 0; mcuNum < nMcu; mcuNum++) {
    // Inner loop handles the samples in the MCU.
    for (var sampn = 0; sampn < blocksInMcu; sampn++) {
      final dctbl = curTbls[sampn]!;

      // Section H.2.2: decode the sample difference.
      // HUFF_DECODE with the lookahead fast path inlined.
      int s = 0;
      {
        int nb = 0;
        bool slow = false;
        if (bitsLeft < huffLookahead) {
          if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, 0)) {
            return mcuNum;
          }
          getBuffer = brState.getBuffer;
          bitsLeft = brState.bitsLeft;
          if (bitsLeft < huffLookahead) {
            nb = 1;
            slow = true;
          }
        }
        if (!slow) {
          final e = dctbl
              .lookup[(getBuffer >> (bitsLeft - huffLookahead)) & lookMask];
          nb = e >> huffLookahead;
          if (nb <= huffLookahead) {
            bitsLeft -= nb;
            s = e & lookMask;
          } else {
            slow = true;
          }
        }
        if (slow) {
          s = jpegHuffDecode(brState, getBuffer, bitsLeft, dctbl, nb);
          if (s < 0) return mcuNum;
          getBuffer = brState.getBuffer;
          bitsLeft = brState.bitsLeft;
        }
      }

      if (s != 0) {
        if (s == 16) {
          // Special case: always output 32768.
          s = 32768;
        } else {
          // Normal case: fetch subsequent bits.
          if (bitsLeft < s) {
            if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, s)) {
              return mcuNum;
            }
            getBuffer = brState.getBuffer;
            bitsLeft = brState.bitsLeft;
          }
          final r = (getBuffer >> (bitsLeft -= s)) & ((1 << s) - 1);
          // HUFF_EXTEND (branchless form)
          s = r + (((r - (1 << (s - 1))) >> 63) & ((-1 << s) + 1));
        }
      }

      // Output the sample difference.
      final ptrIdx = outputPtrIndex[sampn];
      outputRows[ptrIdx]![outputPtrCol[ptrIdx]++] = s;
    }

    // Completed MCU, so update state.
    _saveBitState(cinfo, entropy, brState, getBuffer, bitsLeft);
  }

  return nMcu;
}

// ============================================================
// jinit_lhuff_decoder — module initialization
// ============================================================

/// Module initialization routine for lossless mode Huffman entropy decoding.
void jinitLhuffDecoder(JpegDecompress cinfo) {
  final entropy = LhuffEntropyDecoder();
  cinfo.entropy = JpegEntropyDecoder();
  cinfo.entropy!.impl = entropy;
  cinfo.entropy!.startPass = startPassLhuffDecoderWrapper;
  cinfo.entropy!.decodeMcus = decodeMcus;
  cinfo.entropy!.processRestart = processRestartLhuffWrapper;
}

/// Wrapper for start_pass.
void startPassLhuffDecoderWrapper(JpegDecompress cinfo) {
  startPassLhuffDecoder(cinfo);
}

/// Wrapper for process_restart.
bool processRestartLhuffWrapper(JpegDecompress cinfo) {
  return processRestartLhuff(cinfo);
}
