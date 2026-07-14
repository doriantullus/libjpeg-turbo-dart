// jcphuff.dart
//
// Dart port of jcphuff.c.
//
// This file was part of the Independent JPEG Group's software:
// Copyright (C) 1995-1997, Thomas G. Lane.
// Lossless JPEG Modifications:
// Copyright (C) 1999, Ken Murchison.
// libjpeg-turbo Modifications:
// Copyright (C) 2011, 2015, 2018, 2021-2022, 2024-2025, D. R. Commander.
// Copyright (C) 2016, 2018, 2022, Matthieu Darbois.
// Copyright (C) 2020, Arm Limited.
// Copyright (C) 2021, Alex Richardson.
// Dart port:
// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// file.
//
// This file contains Huffman entropy encoding routines for progressive JPEG.
//
// We do not support output suspension in this module, since the library
// currently does not allow multiple-scan files to be written with output
// suspension.

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jutils.dart';
import 'jhuff_common.dart';
import 'jchuff.dart';
import 'jerror.dart';

// ============================================================
// Constants
// ============================================================

/// Maximum number of correction bits the AC refinement correction-bit
/// buffer can hold.  Larger sizes may slightly improve compression, but
/// 1000 is already well into the realm of overkill.
/// The minimum safe size is 64 bits.
const int maxCorrBits = 1000;

/// Arithmetic right shift (Dart's >> is already arithmetic for int).
int _irightShift(int x, int shft) => x >> shft;

// ============================================================
// PhuffEntropyEncoder — expanded entropy encoder for progressive Huffman
// ============================================================

/// Expanded entropy encoder object for progressive Huffman encoding.
///
/// Mirrors the C `phuff_entropy_encoder` struct.
class PhuffEntropyEncoder {
  // --- Function pointers for data preparation (SIMD overridable in C) ---

  /// Pointer to routine to prepare data for encodeMcuACFirst.
  void Function(
    List<int> block,
    int naturalOrderStart,
    int Sl,
    int Al,
    List<int> values,
    List<int> zerobits,
  )?
  acFirstPrepare;

  /// Pointer to routine to prepare data for encodeMcuACRefine.
  int Function(
    List<int> block,
    int naturalOrderStart,
    int Sl,
    int Al,
    List<int> absvalues,
    List<int> bits,
  )?
  acRefinePrepare;

  // --- Mode flag ---

  /// `true` for optimization (statistics gathering), `false` for actual data output.
  bool gatherStatistics = false;

  // --- Bit-level coding status ---

  /// Next byte to write in buffer (index into dest.buffer).
  int nextOutputByte = 0;

  /// Number of byte spaces remaining in buffer.
  int freeInBuffer = 0;

  /// Current bit-accumulation buffer.
  int putBuffer = 0;

  /// Number of bits now in [putBuffer].
  int putBits = 0;

  /// Link to cinfo (needed for dumpBuffer).
  JpegCompress? cinfo;

  // --- Coding status for DC components ---

  /// Last DC coefficient for each component.
  final List<int> lastDcVal = List<int>.filled(maxCompsInScan, 0);

  // --- Coding status for AC components ---

  /// The table number of the single component.
  int acTblNo = 0;

  /// Run length of EOBs.
  int eobRun = 0;

  /// Number of buffered correction bits before MCU.
  int be = 0;

  /// Buffer for correction bits (1 per char).
  List<int> bitBuffer = [];

  // --- Restart state ---

  /// MCUs left in this restart interval.
  int restartsToGo = 0;

  /// Next restart number to write (0-7).
  int nextRestartNum = 0;

  // --- Derived tables (image lifespan) ---

  /// Derived tables (one set is enough since any scan codes only DC or AC).
  final List<CDerivedTbl?> derivedTbls = List<CDerivedTbl?>.filled(
    numHuffTbls,
    null,
  );

  // --- Statistics tables for optimization ---

  /// Statistics count pointers for each Huffman table.
  final List<List<int>?> countPtrs = List<List<int>?>.filled(numHuffTbls, null);
}

// ============================================================
// Bit output helpers
// ============================================================

/// Emit a byte to the output buffer (with buffer flushing).
void _emitByte(PhuffEntropyEncoder entropy, int val) {
  final cinfo = entropy.cinfo!;
  final dest = cinfo.dest!;
  dest.buffer[entropy.nextOutputByte++] = val & 0xFF;
  entropy.freeInBuffer--;
  if (entropy.freeInBuffer == 0) {
    _dumpBuffer(entropy);
  }
}

/// Empty the output buffer; we do not support suspension in this module.
void _dumpBuffer(PhuffEntropyEncoder entropy) {
  final cinfo = entropy.cinfo!;
  final dest = cinfo.dest!;
  if (dest.emptyOutputBuffer == null || !dest.emptyOutputBuffer!(cinfo)) {
    throw JpegError(
      'Output buffer suspension not supported in progressive mode',
      JMessageCode.jerrCantSuspend,
    );
  }
  entropy.nextOutputByte = dest.nextOutputByte;
  entropy.freeInBuffer = dest.freeInBuffer;
}

/// Emit some bits, unless we are in gather mode.
void _emitBits(PhuffEntropyEncoder entropy, int code, int size) {
  if (size == 0) {
    throw JpegError(
      'Missing Huffman code table entry',
      JMessageCode.jerrHuffMissingCode,
    );
  }

  if (entropy.gatherStatistics) return; // do nothing if only gathering stats

  var putBuffer = code;
  var putBits = entropy.putBits;

  putBuffer &= (1 << size) - 1; // mask off any extra bits in code
  putBits += size; // new number of bits in buffer
  putBuffer <<= 24 - putBits; // align incoming bits
  putBuffer |= entropy.putBuffer; // merge with old buffer contents

  while (putBits >= 8) {
    final c = (putBuffer >> 16) & 0xFF;
    _emitByte(entropy, c);
    if (c == 0xFF) {
      // need to stuff a zero byte
      _emitByte(entropy, 0);
    }
    putBuffer = (putBuffer << 8) & 0xFFFFFF; // keep within 24-bit working
    putBits -= 8;
  }

  entropy.putBuffer = putBuffer;
  entropy.putBits = putBits;
}

/// Fill any partial byte with ones and reset bit-buffer to empty.
void _flushBits(PhuffEntropyEncoder entropy) {
  _emitBits(entropy, 0x7F, 7);
  entropy.putBuffer = 0;
  entropy.putBits = 0;
}

// ============================================================
// emit_symbol — emit (or count) a Huffman symbol
// ============================================================

void _emitSymbol(PhuffEntropyEncoder entropy, int tblNo, int symbol) {
  if (entropy.gatherStatistics) {
    entropy.countPtrs[tblNo]![symbol]++;
  } else {
    final tbl = entropy.derivedTbls[tblNo]!;
    _emitBits(entropy, tbl.ehufco[symbol], tbl.ehufsi[symbol]);
  }
}

// ============================================================
// emit_buffered_bits — emit bits from a correction bit buffer
// ============================================================

void _emitBufferedBits(
  PhuffEntropyEncoder entropy,
  List<int> bufStart,
  int nbits,
) {
  if (entropy.gatherStatistics) return; // no real work

  for (var i = 0; i < nbits; i++) {
    _emitBits(entropy, bufStart[i], 1);
  }
}

// ============================================================
// emit_eobrun — emit any pending EOBRUN symbol
// ============================================================

void _emitEobRun(PhuffEntropyEncoder entropy) {
  if (entropy.eobRun > 0) {
    var temp = entropy.eobRun;
    final nbits = jpegNbitsNonzero(temp) - 1;

    // safety check
    if (nbits > 14) {
      throw JpegError('EOBRUN too large', JMessageCode.jerrHuffMissingCode);
    }

    _emitSymbol(entropy, entropy.acTblNo, nbits << 4);
    if (nbits != 0) {
      _emitBits(entropy, entropy.eobRun, nbits);
    }

    entropy.eobRun = 0;

    // Emit any buffered correction bits
    _emitBufferedBits(entropy, entropy.bitBuffer, entropy.be);
    entropy.be = 0;
  }
}

// ============================================================
// emit_restart — emit restart marker & resynchronize predictions
// ============================================================

void _emitRestart(PhuffEntropyEncoder entropy, int restartNum) {
  _emitEobRun(entropy);

  if (!entropy.gatherStatistics) {
    _flushBits(entropy);
    _emitByte(entropy, 0xFF);
    _emitByte(entropy, jpegRst0 + restartNum);
  }

  if (entropy.cinfo!.ss == 0) {
    // Re-initialize DC predictions to 0
    for (var ci = 0; ci < entropy.cinfo!.compsInScan; ci++) {
      entropy.lastDcVal[ci] = 0;
    }
  } else {
    // Re-initialize all AC-related fields to 0
    entropy.eobRun = 0;
    entropy.be = 0;
  }
}

// ============================================================
// count_zeroes — count trailing zero bits
// ============================================================

/// Count trailing zero bits in [x] and shift them out.
/// Returns the number of trailing zeros.
int _countZeroes(List<int> xHolder) {
  var x = xHolder[0];
  var result = 0;
  while ((x & 1) == 0) {
    result++;
    x >>= 1;
  }
  xHolder[0] = x;
  return result;
}

// ============================================================
// start_pass_phuff — initialize for a progressive Huffman scan
// ============================================================

/// Initialize for a Huffman-compressed scan using progressive JPEG.
void startPassPhuff(JpegCompress cinfo, bool gatherStatistics) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyEncoder;
  final isDcBand = cinfo.ss == 0;

  entropy.cinfo = cinfo;
  entropy.gatherStatistics = gatherStatistics;

  // Select execution routines
  if (cinfo.ah == 0) {
    if (isDcBand) {
      cinfo.entropy!.encodeMcu = encodeMcuDcFirst;
    } else {
      cinfo.entropy!.encodeMcu = encodeMcuAcFirst;
    }
    entropy.acFirstPrepare = _encodeMcuAcFirstPrepare;
  } else {
    if (isDcBand) {
      cinfo.entropy!.encodeMcu = encodeMcuDcRefine;
    } else {
      cinfo.entropy!.encodeMcu = encodeMcuAcRefine;
      entropy.acRefinePrepare = _encodeMcuAcRefinePrepare;
      // AC refinement needs a correction bit buffer
      if (entropy.bitBuffer.isEmpty) {
        entropy.bitBuffer = List<int>.filled(maxCorrBits, 0);
      }
    }
  }

  if (gatherStatistics) {
    cinfo.entropy!.finishPass = finishPassGatherPhuff;
  } else {
    cinfo.entropy!.finishPass = finishPassPhuff;
  }

  // Only DC coefficients may be interleaved, so comps_in_scan = 1 for AC.
  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    // Initialize DC predictions to 0
    entropy.lastDcVal[ci] = 0;
    // Get table index
    int tbl;
    if (isDcBand) {
      if (cinfo.ah != 0) continue; // DC refinement needs no table
      tbl = compptr.dcTblNo;
    } else {
      entropy.acTblNo = tbl = compptr.acTblNo;
    }
    if (gatherStatistics) {
      // Check for invalid table index
      if (tbl < 0 || tbl >= numHuffTbls) {
        throw JpegError('No Huffman table $tbl', JMessageCode.jerrNoHuffTable);
      }
      // Allocate and zero the statistics tables (257 entries each)
      if (entropy.countPtrs[tbl] == null) {
        entropy.countPtrs[tbl] = List<int>.filled(257, 0);
      } else {
        entropy.countPtrs[tbl]!.fillRange(0, 257, 0);
      }
    } else {
      // Compute derived values for Huffman table
      final htbl = isDcBand
          ? cinfo.dcHuffTblPtrs[tbl]!
          : cinfo.acHuffTblPtrs[tbl]!;
      entropy.derivedTbls[tbl] = jpegMakeCDerivedTbl(
        isDcBand,
        htbl,
        dtbl: entropy.derivedTbls[tbl],
      );
    }
  }

  // Initialize AC stuff
  entropy.eobRun = 0;
  entropy.be = 0;

  // Initialize bit buffer to empty
  entropy.putBuffer = 0;
  entropy.putBits = 0;

  // Initialize restart stuff
  entropy.restartsToGo = cinfo.restartInterval;
  entropy.nextRestartNum = 0;
}

// ============================================================
// encode_mcu_DC_first — DC initial scan encoding
// ============================================================

/// MCU encoding for DC initial scan (either spectral selection, or first
/// pass of successive approximation).
bool encodeMcuDcFirst(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyEncoder;
  final al = cinfo.al;
  final maxCoefBits = cinfo.dataPrecision + 2;

  entropy.nextOutputByte = cinfo.dest!.nextOutputByte;
  entropy.freeInBuffer = cinfo.dest!.freeInBuffer;

  // Emit restart marker if needed
  if (cinfo.restartInterval != 0 && entropy.restartsToGo == 0) {
    _emitRestart(entropy, entropy.nextRestartNum);
  }

  // Encode the MCU data blocks
  for (var blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    final block = mcuData[blkn][0];
    final ci = cinfo.mcuMembership[blkn];
    final compptr = cinfo.curCompInfo[ci];

    // Compute the DC value after the required point transform by Al.
    // This is simply an arithmetic right shift.
    final temp2 = _irightShift(block[0], al);

    // DC differences are figured on the point-transformed values.
    var temp = temp2 - entropy.lastDcVal[ci];
    entropy.lastDcVal[ci] = temp2;

    // Encode the DC coefficient difference per section G.1.2.1

    // Branch-less absolute value.
    final temp3 = temp >> 31; // -1 if negative, 0 if non-negative
    temp ^= temp3;
    temp -= temp3; // temp is abs value of input

    // For a negative input, want temp2 = bitwise complement of abs(input).
    var temp2b = temp ^ temp3;

    // Find the number of bits needed for the magnitude.
    final nbits = jpegNbits(temp);

    // Check for out-of-range coefficient values (twice the range since
    // we're encoding a difference).
    if (nbits > maxCoefBits + 1) {
      throw JpegError('Invalid DCT coefficient', JMessageCode.jerrBadDctCoef);
    }

    // Count/emit the Huffman-coded symbol for the number of bits
    _emitSymbol(entropy, compptr.dcTblNo, nbits);

    // Emit that number of bits of the value, if positive, or the complement
    // of its magnitude, if negative.
    if (nbits != 0) {
      _emitBits(entropy, temp2b, nbits);
    }
  }

  cinfo.dest!.nextOutputByte = entropy.nextOutputByte;
  cinfo.dest!.freeInBuffer = entropy.freeInBuffer;

  // Update restart-interval state
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      entropy.restartsToGo = cinfo.restartInterval;
      entropy.nextRestartNum = (entropy.nextRestartNum + 1) & 7;
    }
    entropy.restartsToGo--;
  }

  return true;
}

// ============================================================
// encode_mcu_AC_first_prepare — data preparation for AC first scan
// ============================================================

/// Data preparation for [encodeMcuAcFirst].
///
/// Computes absolute values and output bits for each AC coefficient after
/// point transform by Al.
void _encodeMcuAcFirstPrepare(
  List<int> block,
  int naturalOrderStart,
  int sl,
  int al,
  List<int> values,
  List<int> bits,
) {
  final Int32List naturalOrder = jpegNaturalOrder;
  var zerobits = 0;

  for (var k = 0; k < sl; k++) {
    var temp = block[naturalOrder[naturalOrderStart + k]];
    if (temp == 0) continue;

    // Apply the point transform by Al (integer division, rounding towards 0).
    // Shift after obtaining the absolute value.
    final temp2 = temp >> 31; // sign mask
    temp ^= temp2;
    temp -= temp2; // temp is abs value of input
    temp >>= al; // apply the point transform

    // Watch out for case that nonzero coef is zero after point transform
    if (temp == 0) continue;

    // For a negative coef, want temp2 = bitwise complement of abs(coef)
    final out2 = temp2 ^ temp;
    values[k] = temp;
    values[k + dctSize2] = out2;
    zerobits |= 1 << k;
  }

  bits[0] = zerobits;
}

// ============================================================
// encode_mcu_AC_first — AC initial scan encoding
// ============================================================

/// MCU encoding for AC initial scan (either spectral selection, or first
/// pass of successive approximation).
bool encodeMcuAcFirst(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyEncoder;
  final sl = cinfo.se - cinfo.ss + 1;
  final al = cinfo.al;
  final maxCoefBits = cinfo.dataPrecision + 2;

  final values = List<int>.filled(2 * dctSize2, 0);
  final bits = List<int>.filled(2, 0);

  entropy.nextOutputByte = cinfo.dest!.nextOutputByte;
  entropy.freeInBuffer = cinfo.dest!.freeInBuffer;

  // Emit restart marker if needed
  if (cinfo.restartInterval != 0 && entropy.restartsToGo == 0) {
    _emitRestart(entropy, entropy.nextRestartNum);
  }

  // Prepare data
  entropy.acFirstPrepare!(mcuData[0][0], cinfo.ss, sl, al, values, bits);

  var zerobits = bits[0];

  // Emit any pending EOBRUN
  if (zerobits != 0 && entropy.eobRun > 0) {
    _emitEobRun(entropy);
  }

  zerobits = bits[0];

  // Encode the AC coefficients per section G.1.2.2, fig. G.3
  final bitHolder = [zerobits];
  var cvalue = 0;

  while (bitHolder[0] != 0) {
    final r = _countZeroes(bitHolder);
    cvalue += r;

    var temp = values[cvalue];
    var temp2 = values[cvalue + dctSize2];

    // If run length > 15, must emit special run-length-16 codes (0xF0)
    var runLen = r;
    while (runLen > 15) {
      _emitSymbol(entropy, entropy.acTblNo, 0xF0);
      runLen -= 16;
    }

    // Find the number of bits needed for the magnitude of the coefficient
    final nbits = jpegNbitsNonzero(temp); // there must be at least one 1 bit

    // Check for out-of-range coefficient values
    if (nbits > maxCoefBits) {
      throw JpegError('Invalid DCT coefficient', JMessageCode.jerrBadDctCoef);
    }

    // Count/emit Huffman symbol for run length / number of bits
    _emitSymbol(entropy, entropy.acTblNo, (runLen << 4) + nbits);

    // Emit that number of bits of the value, if positive, or the complement
    // of its magnitude, if negative.
    _emitBits(entropy, temp2, nbits);

    cvalue++;
    bitHolder[0] >>= 1;
  }

  // If there are trailing zeroes, count an EOB
  if (cvalue < sl) {
    entropy.eobRun++;
    if (entropy.eobRun == 0x7FFF) {
      _emitEobRun(entropy); // force it out to avoid overflow
    }
  }

  cinfo.dest!.nextOutputByte = entropy.nextOutputByte;
  cinfo.dest!.freeInBuffer = entropy.freeInBuffer;

  // Update restart-interval state
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      entropy.restartsToGo = cinfo.restartInterval;
      entropy.nextRestartNum = (entropy.nextRestartNum + 1) & 7;
    }
    entropy.restartsToGo--;
  }

  return true;
}

// ============================================================
// encode_mcu_DC_refine — DC successive approximation refinement
// ============================================================

/// MCU encoding for DC successive approximation refinement scan.
bool encodeMcuDcRefine(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyEncoder;
  final al = cinfo.al;

  entropy.nextOutputByte = cinfo.dest!.nextOutputByte;
  entropy.freeInBuffer = cinfo.dest!.freeInBuffer;

  // Emit restart marker if needed
  if (cinfo.restartInterval != 0 && entropy.restartsToGo == 0) {
    _emitRestart(entropy, entropy.nextRestartNum);
  }

  // Encode the MCU data blocks
  for (var blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    final block = mcuData[blkn][0];

    // We simply emit the Al'th bit of the DC coefficient value.
    final temp = block[0];
    _emitBits(entropy, temp >> al, 1);
  }

  cinfo.dest!.nextOutputByte = entropy.nextOutputByte;
  cinfo.dest!.freeInBuffer = entropy.freeInBuffer;

  // Update restart-interval state
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      entropy.restartsToGo = cinfo.restartInterval;
      entropy.nextRestartNum = (entropy.nextRestartNum + 1) & 7;
    }
    entropy.restartsToGo--;
  }

  return true;
}

// ============================================================
// encode_mcu_AC_refine_prepare — data preparation for AC refinement
// ============================================================

/// Data preparation for [encodeMcuAcRefine].
///
/// Makes a pre-pass to determine the transformed coefficients' absolute
/// values and the EOB position.
///
/// Returns the EOB index (index of last newly-nonzero coefficient).
int _encodeMcuAcRefinePrepare(
  List<int> block,
  int naturalOrderStart,
  int sl,
  int al,
  List<int> absvalues,
  List<int> bits,
) {
  final Int32List naturalOrder = jpegNaturalOrder;
  var eob = 0;
  var zerobits = 0;
  var signbits = 0;

  for (var k = 0; k < sl; k++) {
    var temp = block[naturalOrder[naturalOrderStart + k]];
    // Apply the point transform by Al (integer division, rounding towards 0).
    final temp2 = temp >> 31; // sign mask
    temp ^= temp2;
    temp -= temp2; // temp is abs value of input
    temp >>= al; // apply the point transform

    if (temp != 0) {
      zerobits |= 1 << k;
      signbits |= (temp2 + 1) << k;
    }
    absvalues[k] = temp; // save abs value for main pass
    if (temp == 1) {
      eob = k; // EOB = index of last newly-nonzero coef
    }
  }

  bits[0] = zerobits;
  bits[1] = signbits;

  return eob;
}

// ============================================================
// encode_mcu_AC_refine — AC successive approximation refinement
// ============================================================

/// MCU encoding for AC successive approximation refinement scan.
bool encodeMcuAcRefine(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyEncoder;
  final sl = cinfo.se - cinfo.ss + 1;
  final al = cinfo.al;

  final absvalues = List<int>.filled(dctSize2, 0);
  final bits = List<int>.filled(4, 0);

  entropy.nextOutputByte = cinfo.dest!.nextOutputByte;
  entropy.freeInBuffer = cinfo.dest!.freeInBuffer;

  // Emit restart marker if needed
  if (cinfo.restartInterval != 0 && entropy.restartsToGo == 0) {
    _emitRestart(entropy, entropy.nextRestartNum);
  }

  // Prepare data
  final eobIndex = entropy.acRefinePrepare!(
    mcuData[0][0],
    cinfo.ss,
    sl,
    al,
    absvalues,
    bits,
  );
  final eobPtr = eobIndex; // index of last newly-nonzero coef

  // Encode the AC coefficients per section G.1.2.3, fig. G.7

  var r = 0; // run length of zeros
  var br = 0; // count of buffered bits added now
  var brBufferOffset = entropy.be; // append bits to buffer at this offset

  var zerobits = bits[0];
  var signbits = bits[1];

  final zeroHolder = [zerobits];
  var cabsvalue = 0; // index into absvalues

  while (zeroHolder[0] != 0) {
    final idx = _countZeroes(zeroHolder);
    r += idx;
    cabsvalue += idx;
    signbits >>= idx;

    // Emit any required ZRLs, but not if they can be folded into EOB
    while (r > 15 && cabsvalue <= eobPtr) {
      // emit any pending EOBRUN and the BE correction bits
      _emitEobRun(entropy);
      // Emit ZRL
      _emitSymbol(entropy, entropy.acTblNo, 0xF0);
      r -= 16;
      // Emit buffered correction bits that must be associated with ZRL.
      // In the C code, BR_buffer points to bit_buffer + BE and BR bits
      // have been accumulated there.  We emit from brBufferOffset for br bits.
      if (br > 0) {
        _emitBufferedBits(
          entropy,
          entropy.bitBuffer.sublist(brBufferOffset),
          br,
        );
      }
      brBufferOffset =
          entropy.be; // BE bits are gone now, append from current BE
      br = 0;
    }

    final temp = absvalues[cabsvalue++];

    // If the coef was previously nonzero, it only needs a correction bit.
    if (temp > 1) {
      // The correction bit is the next bit of the absolute value.
      entropy.bitBuffer[entropy.be + br] = temp & 1;
      br++;
      signbits >>= 1;
      zeroHolder[0] >>= 1;
      continue;
    }

    // Emit any pending EOBRUN and the BE correction bits
    _emitEobRun(entropy);

    // Count/emit Huffman symbol for run length / number of bits
    _emitSymbol(entropy, entropy.acTblNo, (r << 4) + 1);

    // Emit output bit for newly-nonzero coef
    final outBit = signbits & 1;
    _emitBits(entropy, outBit, 1);

    // Emit buffered correction bits that must be associated with this code.
    if (br > 0) {
      _emitBufferedBits(entropy, entropy.bitBuffer.sublist(brBufferOffset), br);
    }
    brBufferOffset = entropy.be; // BE bits are gone now, append from current BE
    br = 0;
    r = 0; // reset zero run length
    signbits >>= 1;
    zeroHolder[0] >>= 1;
  }

  // Add remaining trailing zeros to the run count
  r += (sl - cabsvalue);

  if (r > 0 || br > 0) {
    // If there are trailing zeroes, count an EOB
    entropy.eobRun++;
    entropy.be += br; // concat correction bits to older ones

    // We force out the EOB if we risk either:
    // 1. overflow of the EOB counter;
    // 2. overflow of the correction bit buffer during the next MCU.
    if (entropy.eobRun == 0x7FFF || entropy.be > (maxCorrBits - dctSize2 + 1)) {
      _emitEobRun(entropy);
    }
  }

  cinfo.dest!.nextOutputByte = entropy.nextOutputByte;
  cinfo.dest!.freeInBuffer = entropy.freeInBuffer;

  // Update restart-interval state
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      entropy.restartsToGo = cinfo.restartInterval;
      entropy.nextRestartNum = (entropy.nextRestartNum + 1) & 7;
    }
    entropy.restartsToGo--;
  }

  return true;
}

// ============================================================
// finish_pass_phuff — finish a Huffman-compressed progressive scan
// ============================================================

/// Finish up at the end of a Huffman-compressed progressive scan.
void finishPassPhuff(JpegCompress cinfo) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyEncoder;

  entropy.nextOutputByte = cinfo.dest!.nextOutputByte;
  entropy.freeInBuffer = cinfo.dest!.freeInBuffer;

  // Flush out any buffered data
  _emitEobRun(entropy);
  _flushBits(entropy);

  cinfo.dest!.nextOutputByte = entropy.nextOutputByte;
  cinfo.dest!.freeInBuffer = entropy.freeInBuffer;
}

// ============================================================
// finish_pass_gather_phuff — finish a statistics-gathering pass
// ============================================================

/// Finish up a statistics-gathering pass and create the new Huffman tables.
void finishPassGatherPhuff(JpegCompress cinfo) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyEncoder;
  final isDcBand = cinfo.ss == 0;
  final did = List<bool>.filled(numHuffTbls, false);

  // Flush out buffered data (all we care about is counting the EOB symbol)
  _emitEobRun(entropy);

  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    int tbl;
    if (isDcBand) {
      if (cinfo.ah != 0) continue; // DC refinement needs no table
      tbl = compptr.dcTblNo;
    } else {
      tbl = compptr.acTblNo;
    }
    if (!did[tbl]) {
      final htblptr = isDcBand ? cinfo.dcHuffTblPtrs : cinfo.acHuffTblPtrs;
      if (htblptr[tbl] == null) {
        htblptr[tbl] = JHuffTbl();
      }
      jpegGenOptimalTable(htblptr[tbl]!, entropy.countPtrs[tbl]!);
      did[tbl] = true;
    }
  }
}

// ============================================================
// jinit_phuff_encoder — module initialization
// ============================================================

/// Module initialization routine for progressive Huffman entropy encoding.
void jinitPhuffEncoder(JpegCompress cinfo) {
  final entropy = PhuffEntropyEncoder();
  cinfo.entropy = JpegEntropyEncoder();
  cinfo.entropy!.impl = entropy;
  cinfo.entropy!.startPass = startPassPhuffWrapper;
  cinfo.entropy!.encodeMcu = null; // set by start_pass
  cinfo.entropy!.finishPass = null; // set by start_pass
}

/// Wrapper that stores the entropy encoder and calls the real start_pass.
void startPassPhuffWrapper(JpegCompress cinfo, bool gatherStatistics) {
  startPassPhuff(cinfo, gatherStatistics);
}
