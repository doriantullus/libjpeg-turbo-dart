// jclhuff.dart
//
// Dart port of jclhuff.c.
//
// This file was part of the Independent JPEG Group's software:
// Copyright (C) 1991-1997, Thomas G. Lane.
// Lossless JPEG Modifications:
// Copyright (C) 1999, Ken Murchison.
// libjpeg-turbo Modifications:
// Copyright (C) 2022, 2026, D. R. Commander.
// For conditions of distribution and use, see the accompanying README.ijg
// file.
//
// This file contains Huffman entropy encoding routines for lossless JPEG.
//
// Much of the complexity here has to do with supporting output suspension.
// If the data destination module demands suspension, we want to be able to
// back up to the start of the current MCU.  To do this, we copy state
// variables into local working storage, and update them back to the
// permanent JPEG objects only upon successful completion of an MCU.

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jchuff.dart';
import 'jerror.dart';

// ============================================================
// Constants
// ============================================================

/// The legal range of a spatial difference is -32767 .. +32768.
/// Hence the magnitude should always fit in 16 bits.
const int maxDiffBits = 16;

// ============================================================
// LhuffSavableState — bit buffer at start of MCU
// ============================================================

/// Bit buffer state that changes within an MCU but must not be updated
/// permanently until we complete the MCU.
class LhuffSavableState {
  /// Current bit-accumulation buffer.
  int putBuffer = 0;

  /// Number of bits now in [putBuffer].
  int putBits = 0;

  LhuffSavableState copy() {
    final s = LhuffSavableState();
    s.putBuffer = putBuffer;
    s.putBits = putBits;
    return s;
  }

  void setFrom(LhuffSavableState other) {
    putBuffer = other.putBuffer;
    putBits = other.putBits;
  }
}

// ============================================================
// LheInputPtrInfo — input pointer positioning info
// ============================================================

/// Information used for positioning the input pointers within the input
/// difference rows.
class LheInputPtrInfo {
  int ci = 0;
  int yoffset = 0;
  int mcuWidth = 0;
}

// ============================================================
// LhuffEntropyEncoder — expanded encoder for lossless Huffman
// ============================================================

/// Expanded entropy encoder object for Huffman encoding in lossless mode.
///
/// Mirrors the C `lhuff_entropy_encoder` struct.
class LhuffEntropyEncoder extends JpegEntropyEncoder {
  /// Bit buffer at start of MCU.
  final LhuffSavableState saved = LhuffSavableState();

  /// MCUs left in this restart interval.
  int restartsToGo = 0;

  /// Next restart number to write (0-7).
  int nextRestartNum = 0;

  /// Derived tables (image lifespan).
  final List<CDerivedTbl?> derivedTbls =
      List<CDerivedTbl?>.filled(numHuffTbls, null);

  /// Derived tables to be used for each data unit within an MCU.
  final List<CDerivedTbl?> curTbls =
      List<CDerivedTbl?>.filled(cMaxBlocksInMcu, null);

  /// Statistics tables for optimization.
  final List<List<int>?> countPtrs =
      List<List<int>?>.filled(numHuffTbls, null);

  /// Pointers to stats tables for each data unit within an MCU.
  final List<List<int>?> curCounts =
      List<List<int>?>.filled(cMaxBlocksInMcu, null);

  /// Input difference row pointers for each group of data units within an MCU.
  /// Each element is (row, offset) pair represented as a list of two ints:
  /// [rowIndex, offset] into diff_buf[ci].
  final List<List<int>> inputPtr =
      List<List<int>>.generate(cMaxBlocksInMcu, (_) => [0, 0]);

  /// Number of input pointers in use for the current MCU.
  int numInputPtrs = 0;

  /// Input pointer positioning info.
  final List<LheInputPtrInfo> inputPtrInfo =
      List<LheInputPtrInfo>.generate(cMaxBlocksInMcu, (_) => LheInputPtrInfo());

  /// Index of the proper input pointer for each data unit within an MCU.
  final List<int> inputPtrIndex = List<int>.filled(cMaxBlocksInMcu, 0);
}

// ============================================================
// LhuffWorkingState — working state while writing an MCU
// ============================================================

/// Working state while writing an MCU for lossless Huffman encoding.
class LhuffWorkingState {
  /// Output byte buffer.
  List<int> output = [];

  /// Current write position in [output].
  int outputOffset = 0;

  /// Number of byte spaces remaining in [output].
  int freeInBuffer = 0;

  /// Current bit buffer.
  final LhuffSavableState cur = LhuffSavableState();

  /// Callback to dump the output buffer when full.
  bool Function()? dumpBuffer;
}

// ============================================================
// Bit output helpers
// ============================================================

/// Emit a byte, taking action if must suspend.
bool _emitByte(LhuffWorkingState state, int val) {
  state.output[state.outputOffset++] = val & 0xFF;
  state.freeInBuffer--;
  if (state.freeInBuffer == 0) {
    if (state.dumpBuffer == null || !state.dumpBuffer!()) {
      return false;
    }
  }
  return true;
}

/// Empty the output buffer; return true if successful, false if must suspend.
bool _dumpBuffer(LhuffWorkingState state, JpegCompress cinfo) {
  final dest = cinfo.dest!;
  if (dest.emptyOutputBuffer == null || !dest.emptyOutputBuffer!(cinfo)) {
    return false;
  }
  state.output = dest.buffer;
  state.outputOffset = dest.nextOutputByte;
  state.freeInBuffer = dest.freeInBuffer;
  return true;
}

/// Emit some bits; return true if successful, false if must suspend.
bool _emitBits(LhuffWorkingState state, int code, int size) {
  if (size == 0) {
    throw JpegError('Missing Huffman code table entry',
        JMessageCode.jerrHuffMissingCode);
  }

  var putBuffer = code;
  var putBits = state.cur.putBits;

  putBuffer &= (1 << size) - 1; // mask off any extra bits in code
  putBits += size; // new number of bits in buffer
  putBuffer <<= 24 - putBits; // align incoming bits
  putBuffer |= state.cur.putBuffer; // merge with old buffer contents

  while (putBits >= 8) {
    final c = (putBuffer >> 16) & 0xFF;
    if (!_emitByte(state, c)) {
      state.cur.putBuffer = putBuffer;
      state.cur.putBits = putBits;
      return false;
    }
    if (c == 0xFF) {
      // need to stuff a zero byte
      if (!_emitByte(state, 0)) {
        state.cur.putBuffer = putBuffer;
        state.cur.putBits = putBits;
        return false;
      }
    }
    putBuffer = (putBuffer << 8) & 0xFFFFFF; // keep within 24-bit working
    putBits -= 8;
  }

  state.cur.putBuffer = putBuffer;
  state.cur.putBits = putBits;
  return true;
}

/// Fill any partial byte with ones and reset bit-buffer to empty.
bool _flushBits(LhuffWorkingState state) {
  if (!_emitBits(state, 0x7F, 7)) return false;
  state.cur.putBuffer = 0;
  state.cur.putBits = 0;
  return true;
}

/// Emit a restart marker & resynchronize predictions.
bool _emitRestart(LhuffWorkingState state, int restartNum) {
  if (!_flushBits(state)) return false;

  if (!_emitByte(state, 0xFF)) return false;
  if (!_emitByte(state, jpegRst0 + restartNum)) return false;

  return true;
}

// ============================================================
// start_pass_lhuff — initialize for a lossless Huffman scan
// ============================================================

/// Initialize for a Huffman-compressed scan (lossless mode).
///
/// If [gatherStatistics] is true, we do not output anything during the scan,
/// just count the Huffman symbols used and generate Huffman code tables.
void startPassLhuff(JpegCompress cinfo, bool gatherStatistics) {
  final entropy = cinfo.entropy as LhuffEntropyEncoder;

  if (gatherStatistics) {
    cinfo.entropy!.encodeMcus = encodeMcusGather;
    cinfo.entropy!.finishPass = finishPassGather;
  } else {
    cinfo.entropy!.encodeMcus = encodeMcusHuff;
    cinfo.entropy!.finishPass = finishPassHuff;
  }

  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    final dctbl = compptr.dcTblNo;
    if (gatherStatistics) {
      // Check for invalid table indexes.
      if (dctbl < 0 || dctbl >= numHuffTbls) {
        throw JpegError('No Huffman table $dctbl', JMessageCode.jerrNoHuffTable);
      }
      // Allocate and zero the statistics tables (257 entries each).
      if (entropy.countPtrs[dctbl] == null) {
        entropy.countPtrs[dctbl] = List<int>.filled(257, 0);
      } else {
        entropy.countPtrs[dctbl]!.fillRange(0, 257, 0);
      }
    } else {
      // Compute derived values for Huffman tables.
      final htbl = cinfo.dcHuffTblPtrs[dctbl]!;
      entropy.derivedTbls[dctbl] =
          jpegMakeCDerivedTbl(true, htbl, dtbl: entropy.derivedTbls[dctbl]);
    }
  }

  // Precalculate encoding info for each sample in an MCU of this scan.
  var sampn = 0;
  var ptrn = 0;
  while (sampn < cinfo.blocksInMcu) {
    final compptr = cinfo.curCompInfo[cinfo.mcuMembership[sampn]];
    final ci = compptr.componentIndex;
    for (var yoffset = 0; yoffset < compptr.mcuHeight; yoffset++, ptrn++) {
      // Precalculate the setup info for each input pointer.
      entropy.inputPtrInfo[ptrn].ci = ci;
      entropy.inputPtrInfo[ptrn].yoffset = yoffset;
      entropy.inputPtrInfo[ptrn].mcuWidth = compptr.mcuWidth;
      for (var xoffset = 0; xoffset < compptr.mcuWidth; xoffset++, sampn++) {
        // Precalculate the input pointer index for each sample.
        entropy.inputPtrIndex[sampn] = ptrn;
        // Precalculate which tables to use for each sample.
        entropy.curTbls[sampn] = entropy.derivedTbls[compptr.dcTblNo];
        entropy.curCounts[sampn] = entropy.countPtrs[compptr.dcTblNo];
      }
    }
  }
  entropy.numInputPtrs = ptrn;

  // Initialize bit buffer to empty.
  entropy.saved.putBuffer = 0;
  entropy.saved.putBits = 0;

  // Initialize restart stuff.
  entropy.restartsToGo = cinfo.restartInterval;
  entropy.nextRestartNum = 0;
}

// ============================================================
// encode_mcus_huff — encode and output nMCU MCUs
// ============================================================

/// Encode and output [nMcu] MCUs' worth of Huffman-compressed differences.
///
/// [diffBuf] — difference buffer image (per-component array of difference rows).
/// [mcuRowNum] — MCU row number.
/// [mcuColNum] — MCU column number (first MCU being requested).
/// [nMcu] — number of MCUs to encode.
///
/// Returns the number of MCUs actually encoded (may be less than [nMcu] if
/// suspension was requested).
int encodeMcusHuff(
  JpegCompress cinfo,
  List<List<List<int>>> diffBuf,
  int mcuRowNum,
  int mcuColNum,
  int nMcu,
) {
  final entropy = cinfo.entropy as LhuffEntropyEncoder;
  final state = LhuffWorkingState();

  // Load up working state.
  final dest = cinfo.dest!;
  state.output = dest.buffer;
  state.outputOffset = dest.nextOutputByte;
  state.freeInBuffer = dest.freeInBuffer;
  state.cur.setFrom(entropy.saved);
  state.dumpBuffer = () => _dumpBuffer(state, cinfo);

  // Emit restart marker if needed.
  if (cinfo.restartInterval != 0 && entropy.restartsToGo == 0) {
    if (!_emitRestart(state, entropy.nextRestartNum)) return 0;
  }

  // Set input pointer locations based on MCU_col_num.
  for (var ptrn = 0; ptrn < entropy.numInputPtrs; ptrn++) {
    final _ = entropy.inputPtrInfo[ptrn].ci;
    final yoffset = entropy.inputPtrInfo[ptrn].yoffset;
    final mcuWidth = entropy.inputPtrInfo[ptrn].mcuWidth;
    entropy.inputPtr[ptrn][0] = mcuRowNum + yoffset; // row index
    entropy.inputPtr[ptrn][1] = mcuColNum * mcuWidth; // column offset
  }

  for (var mcuNum = 0; mcuNum < nMcu; mcuNum++) {
    // Inner loop handles the samples in the MCU.
    for (var sampn = 0; sampn < cinfo.blocksInMcu; sampn++) {
      final dctbl = entropy.curTbls[sampn]!;

      // Encode the difference per section H.1.2.2.

      // Input the sample difference.
      final ptrIdx = entropy.inputPtrIndex[sampn];
      final rowIdx = entropy.inputPtr[ptrIdx][0];
      final colOffset = entropy.inputPtr[ptrIdx][1];
      var temp = diffBuf[entropy.inputPtrInfo[ptrIdx].ci][rowIdx][colOffset];
      entropy.inputPtr[ptrIdx][1]++; // advance pointer

      int temp2;
      if ((temp & 0x8000) != 0) {
        // instead of temp < 0
        temp = (-temp) & 0x7FFF; // absolute value, mod 2^16
        if (temp == 0) {
          // special case: magnitude = 32768
          temp = 0x8000;
        }
        temp2 = ~temp & 0xFFFF; // one's complement of magnitude
      } else {
        temp &= 0x7FFF; // abs value mod 2^16
        temp2 = temp; // magnitude
      }

      // Find the number of bits needed for the magnitude of the difference.
      var nbits = 0;
      var t = temp;
      while (t != 0) {
        nbits++;
        t >>= 1;
      }

      // Check for out-of-range difference values.
      if (nbits > maxDiffBits) {
        throw JpegError('Invalid DCT coefficient', JMessageCode.jerrBadDctCoef);
      }

      // Emit the Huffman-coded symbol for the number of bits.
      if (!_emitBits(state, dctbl.ehufco[nbits], dctbl.ehufsi[nbits])) {
        return mcuNum;
      }

      // Emit that number of bits of the value, if positive, or the complement
      // of its magnitude, if negative.
      if (nbits != 0 && nbits != 16) {
        // special case: nbits == 16 means no bits should be emitted
        if (!_emitBits(state, temp2, nbits)) {
          return mcuNum;
        }
      }
    }

    // Completed MCU, so update state.
    dest.nextOutputByte = state.outputOffset;
    dest.freeInBuffer = state.freeInBuffer;
    entropy.saved.setFrom(state.cur);

    // Update restart-interval state too.
    if (cinfo.restartInterval != 0) {
      if (entropy.restartsToGo == 0) {
        entropy.restartsToGo = cinfo.restartInterval;
        entropy.nextRestartNum = (entropy.nextRestartNum + 1) & 7;
      }
      entropy.restartsToGo--;
    }
  }

  return nMcu;
}

// ============================================================
// finish_pass_huff — finish a Huffman-compressed scan
// ============================================================

/// Finish up at the end of a Huffman-compressed scan (lossless mode).
void finishPassHuff(JpegCompress cinfo) {
  final entropy = cinfo.entropy as LhuffEntropyEncoder;
  final state = LhuffWorkingState();

  // Load up working state — flush_bits needs it.
  final dest = cinfo.dest!;
  state.output = dest.buffer;
  state.outputOffset = dest.nextOutputByte;
  state.freeInBuffer = dest.freeInBuffer;
  state.cur.setFrom(entropy.saved);
  state.dumpBuffer = () => _dumpBuffer(state, cinfo);

  // Flush out the last data.
  if (!_flushBits(state)) {
    throw JpegError('Cannot suspend', JMessageCode.jerrCantSuspend);
  }

  // Update state.
  dest.nextOutputByte = state.outputOffset;
  dest.freeInBuffer = state.freeInBuffer;
  entropy.saved.setFrom(state.cur);
}

// ============================================================
// encode_mcus_gather — trial-encode for statistics gathering
// ============================================================

/// Trial-encode [nMcu] MCUs' worth of Huffman-compressed differences.
/// No data is actually output, so no suspension return is possible.
int encodeMcusGather(
  JpegCompress cinfo,
  List<List<List<int>>> diffBuf,
  int mcuRowNum,
  int mcuColNum,
  int nMcu,
) {
  final entropy = cinfo.entropy as LhuffEntropyEncoder;

  // Take care of restart intervals if needed.
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      entropy.restartsToGo = cinfo.restartInterval;
    }
    entropy.restartsToGo--;
  }

  // Set input pointer locations based on MCU_col_num.
  for (var ptrn = 0; ptrn < entropy.numInputPtrs; ptrn++) {
    final _ = entropy.inputPtrInfo[ptrn].ci;
    final yoffset = entropy.inputPtrInfo[ptrn].yoffset;
    final mcuWidth = entropy.inputPtrInfo[ptrn].mcuWidth;
    entropy.inputPtr[ptrn][0] = mcuRowNum + yoffset;
    entropy.inputPtr[ptrn][1] = mcuColNum * mcuWidth;
  }

  for (var mcuNum = 0; mcuNum < nMcu; mcuNum++) {
    // Inner loop handles the samples in the MCU.
    for (var sampn = 0; sampn < cinfo.blocksInMcu; sampn++) {
      final counts = entropy.curCounts[sampn]!;

      // Input the sample difference.
      final ptrIdx = entropy.inputPtrIndex[sampn];
      final rowIdx = entropy.inputPtr[ptrIdx][0];
      final colOffset = entropy.inputPtr[ptrIdx][1];
      var temp = diffBuf[entropy.inputPtrInfo[ptrIdx].ci][rowIdx][colOffset];
      entropy.inputPtr[ptrIdx][1]++;

      if ((temp & 0x8000) != 0) {
        temp = (-temp) & 0x7FFF;
        if (temp == 0) temp = 0x8000;
      } else {
        temp &= 0x7FFF;
      }

      // Find the number of bits needed for the magnitude of the difference.
      var nbits = 0;
      var t = temp;
      while (t != 0) {
        nbits++;
        t >>= 1;
      }

      if (nbits > maxDiffBits) {
        throw JpegError('Invalid DCT coefficient', JMessageCode.jerrBadDctCoef);
      }

      // Count the Huffman symbol for the number of bits.
      counts[nbits]++;
    }
  }

  return nMcu;
}

// ============================================================
// finish_pass_gather — finish statistics-gathering pass
// ============================================================

/// Finish up a statistics-gathering pass and create the new Huffman tables.
void finishPassGather(JpegCompress cinfo) {
  final entropy = cinfo.entropy as LhuffEntropyEncoder;
  final didDc = List<bool>.filled(numHuffTbls, false);

  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    final dctbl = compptr.dcTblNo;
    if (!didDc[dctbl]) {
      final htblptr = cinfo.dcHuffTblPtrs;
      if (htblptr[dctbl] == null) {
        htblptr[dctbl] = JHuffTbl();
      }
      jpegGenOptimalTable(htblptr[dctbl]!, entropy.countPtrs[dctbl]!);
      didDc[dctbl] = true;
    }
  }
}

// ============================================================
// jinit_lhuff_encoder — module initialization
// ============================================================

/// Module initialization routine for Huffman entropy encoding (lossless).
void jinitLhuffEncoder(JpegCompress cinfo) {
  cinfo.entropy = LhuffEntropyEncoder();
  cinfo.entropy!.startPass = startPassLhuffWrapper;
}

/// Wrapper for start_pass.
void startPassLhuffWrapper(JpegCompress cinfo, bool gatherStatistics) {
  startPassLhuff(cinfo, gatherStatistics);
}