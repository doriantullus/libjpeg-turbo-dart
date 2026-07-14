/*
 * jcarith.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Developed 1997-2009 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015, 2018, 2021-2022, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains portable arithmetic entropy encoding routines for JPEG
 * (implementing Recommendation ITU-T T.81 | ISO/IEC 10918-1).
 *
 * Both sequential and progressive modes are supported in this single module.
 *
 * Suspension is not currently supported in this module.
 *
 * NOTE: All referenced figures are from
 * Recommendation ITU-T T.81 (1992) | ISO/IEC 10918-1:1994.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jutils.dart';
import 'jaricom.dart';
import 'jerror.dart';

// ============================================================
// Constants
// ============================================================

/// Allocation chunk size for DC statistics bins.
///
/// According to sections F.1.4.4.1.3 and F.1.4.4.2, we need at least
/// 49 statistics bins for DC, and 245 statistics bins for AC coding.
///
/// We use a compact representation with 1 byte per statistics bin,
/// thus the numbers directly represent byte sizes.
/// This 1 byte per statistics bin contains the meaning of the MPS
/// (more probable symbol) in the highest bit (mask 0x80), and the
/// index into the probability estimation state machine table
/// in the lower bits (mask 0x7F).
const int _dcStatBins = 64;

/// Allocation chunk size for AC statistics bins.
const int _acStatBins = 256;

// ============================================================
// ArithEntropyEncoder — expanded entropy encoder object
// ============================================================

/// Expanded entropy encoder object for arithmetic encoding.
///
/// Mirrors the C `arith_entropy_encoder` struct.  Extends
/// [JpegEntropyEncoder] so it can be assigned directly to
/// `cinfo.entropy`.
class ArithEntropyEncoder extends JpegEntropyEncoder {
  /// C register, base of coding interval, layout as in sec. D.1.3
  JLONG c = 0;

  /// A register, normalized size of coding interval
  JLONG a = 0;

  /// Counter for stacked 0xFF values which might overflow
  JLONG sc = 0;

  /// Counter for pending 0x00 output values which might be discarded
  /// at the end ("Pacman" termination)
  JLONG zc = 0;

  /// Bit shift counter, determines when next byte will be written
  int ct = 0;

  /// Buffer for most recent output byte != 0xFF
  int buffer = 0;

  /// Last DC coef for each component
  final List<int> lastDcVal = List<int>.filled(maxCompsInScan, 0);

  /// Context index for DC conditioning
  final List<int> dcContext = List<int>.filled(maxCompsInScan, 0);

  /// MCUs left in this restart interval
  int restartsToGo = 0;

  /// Next restart number to write (0-7)
  int nextRestartNum = 0;

  /// Pointers to DC statistics areas (image lifespan, or null if unallocated)
  final List<Uint8List?> dcStats =
      List<Uint8List?>.filled(numArithTbls, null);

  /// Pointers to AC statistics areas (image lifespan, or null if unallocated)
  final List<Uint8List?> acStats =
      List<Uint8List?>.filled(numArithTbls, null);

  /// Statistics bin for coding with fixed probability 0.5
  final Uint8List fixedBin = Uint8List(4);
}

// ============================================================
// emit_byte — write next output byte
// ============================================================

/// Write next output byte; we do not support suspension in this module.
void _emitByte(JpegCompress cinfo, int val) {
  final dest = cinfo.dest!;
  dest.buffer[dest.nextOutputByte] = (val & 0xFF);
  dest.nextOutputByte++;
  dest.freeInBuffer--;
  if (dest.freeInBuffer == 0) {
    if (dest.emptyOutputBuffer == null || !dest.emptyOutputBuffer!(cinfo)) {
      errexit(cinfo, JMessageCode.jerrCantSuspend);
    }
  }
}

// ============================================================
// finish_pass — finish up at the end of an arithmetic-compressed scan
// ============================================================

/// Finish up at the end of an arithmetic-compressed scan.
///
/// Implements Section D.1.8: Termination of encoding.
void finishPassArith(JpegCompress cinfo) {
  final e = cinfo.entropy as ArithEntropyEncoder;
  JLONG temp;

  // Section D.1.8: Termination of encoding

  // Find the e->c in the coding interval with the largest
  // number of trailing zero bits
  temp = (e.a - 1 + e.c) & 0xFFFF0000;
  if (temp < e.c) {
    e.c = temp + 0x8000;
  } else {
    e.c = temp;
  }

  // Send remaining bytes to output
  e.c <<= e.ct;
  if ((e.c & 0xF8000000) != 0) {
    // One final overflow has to be handled
    if (e.buffer >= 0) {
      if (e.zc != 0) {
        do {
          _emitByte(cinfo, 0x00);
        } while (--e.zc != 0);
      }
      _emitByte(cinfo, e.buffer + 1);
      if (e.buffer + 1 == 0xFF) {
        _emitByte(cinfo, 0x00);
      }
    }
    e.zc += e.sc; // carry-over converts stacked 0xFF bytes to 0x00
    e.sc = 0;
  } else {
    if (e.buffer == 0) {
      e.zc++;
    } else if (e.buffer >= 0) {
      if (e.zc != 0) {
        do {
          _emitByte(cinfo, 0x00);
        } while (--e.zc != 0);
      }
      _emitByte(cinfo, e.buffer);
    }
    if (e.sc != 0) {
      if (e.zc != 0) {
        do {
          _emitByte(cinfo, 0x00);
        } while (--e.zc != 0);
      }
      do {
        _emitByte(cinfo, 0xFF);
        _emitByte(cinfo, 0x00);
      } while (--e.sc != 0);
    }
  }

  // Output final bytes only if they are not 0x00
  if ((e.c & 0x7FFF800) != 0) {
    if (e.zc != 0) {
      // output final pending zero bytes
      do {
        _emitByte(cinfo, 0x00);
      } while (--e.zc != 0);
    }
    _emitByte(cinfo, (e.c >> 19) & 0xFF);
    if (((e.c >> 19) & 0xFF) == 0xFF) {
      _emitByte(cinfo, 0x00);
    }
    if ((e.c & 0x7F800) != 0) {
      _emitByte(cinfo, (e.c >> 11) & 0xFF);
      if (((e.c >> 11) & 0xFF) == 0xFF) {
        _emitByte(cinfo, 0x00);
      }
    }
  }
}

// ============================================================
// arith_encode — the core arithmetic encoding routine
// ============================================================

/// The core arithmetic encoding routine (common in JPEG and JBIG).
///
/// [st] is the statistics array, [stOffset] is the index into it (the
/// statistics bin), and [val] to be encoded must be 0 or 1 (binary
/// decision).
///
/// Implements full "Pacman" termination support for shortest possible
/// output stream compliant to the spec.
void arithEncode(JpegCompress cinfo, Uint8List st, int stOffset, int val) {
  final e = cinfo.entropy as ArithEntropyEncoder;
  int nl, nm;
  JLONG qe, temp;
  int sv;

  // Fetch values from our compact representation of Table D.2:
  // Qe values and probability estimation state machine
  sv = st[stOffset];
  qe = jpegAritab[sv & 0x7F]; // => Qe_Value
  nl = qe & 0xFF; // Next_Index_LPS + Switch_MPS
  qe = qe >> 8;
  nm = qe & 0xFF; // Next_Index_MPS
  qe = qe >> 8;

  // Keep the A/C/CT registers in locals (mirrors the C compiler keeping
  // the struct fields in registers); buffer/sc/zc are only touched once
  // per output byte and stay as fields.
  int a = e.a;
  int c = e.c;
  int ct = e.ct;

  // Encode & estimation procedures per sections D.1.4 & D.1.5
  a -= qe;
  if (val != (sv >> 7)) {
    // Encode the less probable symbol
    if (a >= qe) {
      // If the interval size (qe) for the less probable symbol (LPS)
      // is larger than the interval size for the MPS, then exchange
      // the two symbols for coding efficiency, otherwise code the LPS
      // as usual:
      c += a;
      a = qe;
    }
    st[stOffset] = (sv & 0x80) ^ nl; // Estimate_after_LPS
  } else {
    // Encode the more probable symbol
    if (a >= 0x8000) {
      e.a = a; // A >= 0x8000 -> ready, no renormalization required
      return;
    }
    if (a < qe) {
      // If the interval size (qe) for the less probable symbol (LPS)
      // is larger than the interval size for the MPS, then exchange
      // the two symbols for coding efficiency:
      c += a;
      a = qe;
    }
    st[stOffset] = (sv & 0x80) ^ nm; // Estimate_after_MPS
  }

  // Renormalization & data output per section D.1.6
  do {
    a <<= 1;
    c <<= 1;
    ct--;
    if (ct == 0) {
      // Another byte is ready for output
      temp = c >> 19;
      if (temp > 0xFF) {
        // Handle overflow over all stacked 0xFF bytes
        if (e.buffer >= 0) {
          if (e.zc != 0) {
            do {
              _emitByte(cinfo, 0x00);
            } while (--e.zc != 0);
          }
          _emitByte(cinfo, e.buffer + 1);
          if (e.buffer + 1 == 0xFF) {
            _emitByte(cinfo, 0x00);
          }
        }
        e.zc += e.sc; // carry-over converts stacked 0xFF bytes to 0x00
        e.sc = 0;
        // Note: The 3 spacer bits in the C register guarantee
        // that the new buffer byte can't be 0xFF here
        // (see page 160 in the P&M JPEG book).
        e.buffer = temp & 0xFF; // new output byte, might overflow later
      } else if (temp == 0xFF) {
        e.sc++; // stack 0xFF byte (which might overflow later)
      } else {
        // Output all stacked 0xFF bytes, they will not overflow any more
        if (e.buffer == 0) {
          e.zc++;
        } else if (e.buffer >= 0) {
          if (e.zc != 0) {
            do {
              _emitByte(cinfo, 0x00);
            } while (--e.zc != 0);
          }
          _emitByte(cinfo, e.buffer);
        }
        if (e.sc != 0) {
          if (e.zc != 0) {
            do {
              _emitByte(cinfo, 0x00);
            } while (--e.zc != 0);
          }
          do {
            _emitByte(cinfo, 0xFF);
            _emitByte(cinfo, 0x00);
          } while (--e.sc != 0);
        }
        e.buffer = temp & 0xFF; // new output byte (can still overflow)
      }
      c &= 0x7FFFF;
      ct += 8;
    }
  } while (a < 0x8000);

  e.a = a;
  e.c = c;
  e.ct = ct;
}

// ============================================================
// emit_restart — emit a restart marker & resynchronize predictions
// ============================================================

/// Emit a restart marker & resynchronize predictions.
void _emitRestart(JpegCompress cinfo, int restartNum) {
  final entropy = cinfo.entropy as ArithEntropyEncoder;

  finishPassArith(cinfo);

  _emitByte(cinfo, 0xFF);
  _emitByte(cinfo, jpegRst0 + restartNum);

  // Re-initialize statistics areas
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    // DC needs no table for refinement scan
    if (!cinfo.progressiveMode || (cinfo.ss == 0 && cinfo.ah == 0)) {
      final stats = entropy.dcStats[compptr.dcTblNo]!;
      for (int i = 0; i < _dcStatBins; i++) {
        stats[i] = 0;
      }
      // Reset DC predictions to 0
      entropy.lastDcVal[ci] = 0;
      entropy.dcContext[ci] = 0;
    }
    // AC needs no table when not present
    if (!cinfo.progressiveMode || cinfo.se != 0) {
      final stats = entropy.acStats[compptr.acTblNo]!;
      for (int i = 0; i < _acStatBins; i++) {
        stats[i] = 0;
      }
    }
  }

  // Reset arithmetic encoding variables
  entropy.c = 0;
  entropy.a = 0x10000;
  entropy.sc = 0;
  entropy.zc = 0;
  entropy.ct = 11;
  entropy.buffer = -1; // empty
}

// ============================================================
// encode_mcu_DC_first
// ============================================================

/// MCU encoding for DC initial scan (either spectral selection,
/// or first pass of successive approximation).
bool encodeMcuDcFirst(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy as ArithEntropyEncoder;
  JBlockRow block;
  Uint8List st;
  int stOffset;
  int tbl;

  // Emit restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _emitRestart(cinfo, entropy.nextRestartNum);
      entropy.restartsToGo = cinfo.restartInterval;
      entropy.nextRestartNum++;
      entropy.nextRestartNum &= 7;
    }
    entropy.restartsToGo--;
  }

  // Encode the MCU data blocks
  for (int blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    block = mcuData[blkn];
    final ci = cinfo.mcuMembership[blkn];
    tbl = cinfo.curCompInfo[ci].dcTblNo;

    // Compute the DC value after the required point transform by Al.
    // This is simply an arithmetic right shift.
    final int m = block[0][0] >> cinfo.al;

    // Sections F.1.4.1 & F.1.4.4.1: Encoding of DC coefficients

    // Table F.4: Point to statistics bin S0 for DC coefficient coding
    final dcStats = entropy.dcStats[tbl]!;
    stOffset = entropy.dcContext[ci];
    st = dcStats;

    // Figure F.4: Encode_DC_DIFF
    int v = m - entropy.lastDcVal[ci];
    if (v == 0) {
      arithEncode(cinfo, st, stOffset, 0);
      entropy.dcContext[ci] = 0; // zero diff category
    } else {
      entropy.lastDcVal[ci] = m;
      arithEncode(cinfo, st, stOffset, 1);
      // Figure F.6: Encoding nonzero value v
      // Figure F.7: Encoding the sign of v
      if (v > 0) {
        arithEncode(cinfo, st, stOffset + 1, 0); // Table F.4: SS = S0 + 1
        stOffset += 2; // Table F.4: SP = S0 + 2
        entropy.dcContext[ci] = 4; // small positive diff category
      } else {
        v = -v;
        arithEncode(cinfo, st, stOffset + 1, 1); // Table F.4: SS = S0 + 1
        stOffset += 3; // Table F.4: SN = S0 + 3
        entropy.dcContext[ci] = 8; // small negative diff category
      }
      // Figure F.8: Encoding the magnitude category of v
      int m2 = 0;
      v -= 1;
      if (v != 0) {
        arithEncode(cinfo, st, stOffset, 1);
        m2 = 1;
        int v2 = v;
        stOffset = 20; // Table F.4: X1 = 20
        v2 >>= 1;
        while (v2 != 0) {
          arithEncode(cinfo, st, stOffset, 1);
          m2 <<= 1;
          stOffset += 1;
          v2 >>= 1;
        }
      }
      arithEncode(cinfo, st, stOffset, 0);
      // Section F.1.4.4.1.2: Establish dc_context conditioning category
      if (m2 < (1 << cinfo.arithDcL[tbl]) >> 1) {
        entropy.dcContext[ci] = 0; // zero diff category
      } else if (m2 > (1 << cinfo.arithDcU[tbl]) >> 1) {
        entropy.dcContext[ci] += 8; // large diff category
      }
      // Figure F.9: Encoding the magnitude bit pattern of v
      stOffset += 14;
      m2 >>= 1;
      while (m2 != 0) {
        arithEncode(cinfo, st, stOffset, (m2 & v) != 0 ? 1 : 0);
        m2 >>= 1;
      }
    }
  }

  return true;
}

// ============================================================
// encode_mcu_AC_first
// ============================================================

/// MCU encoding for AC initial scan (either spectral selection,
/// or first pass of successive approximation).
bool encodeMcuAcFirst(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final Int32List naturalOrder = jpegNaturalOrder;
  final entropy = cinfo.entropy as ArithEntropyEncoder;
  JBlockRow block;
  Uint8List st;
  int stOffset;
  int tbl;

  // Emit restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _emitRestart(cinfo, entropy.nextRestartNum);
      entropy.restartsToGo = cinfo.restartInterval;
      entropy.nextRestartNum++;
      entropy.nextRestartNum &= 7;
    }
    entropy.restartsToGo--;
  }

  // Encode the MCU data block
  block = mcuData[0];
  tbl = cinfo.curCompInfo[0].acTblNo;
  final acStats = entropy.acStats[tbl]!;

  // Sections F.1.4.2 & F.1.4.4.2: Encoding of AC coefficients

  // Establish EOB (end-of-block) index
  int v = 0;
  int ke = cinfo.se;
  for (; ke > 0; ke--) {
    // We must apply the point transform by Al. For AC coefficients this
    // is an integer division with rounding towards 0. To do this portably,
    // we shift after obtaining the absolute value.
    v = block[0][naturalOrder[ke]];
    if (v >= 0) {
      v >>= cinfo.al;
      if (v != 0) break;
    } else {
      v = -v;
      v >>= cinfo.al;
      if (v != 0) break;
    }
  }

  // Figure F.5: Encode_AC_Coefficients
  int k = cinfo.ss;
  for (; k <= ke; k++) {
    stOffset = 3 * (k - 1);
    st = acStats;
    arithEncode(cinfo, st, stOffset, 0); // EOB decision
    for (;;) {
      v = block[0][naturalOrder[k]];
      if (v >= 0) {
        v >>= cinfo.al;
        if (v != 0) {
          arithEncode(cinfo, st, stOffset + 1, 1);
          arithEncode(cinfo, entropy.fixedBin, 0, 0);
          break;
        }
      } else {
        v = -v;
        v >>= cinfo.al;
        if (v != 0) {
          arithEncode(cinfo, st, stOffset + 1, 1);
          arithEncode(cinfo, entropy.fixedBin, 0, 1);
          break;
        }
      }
      arithEncode(cinfo, st, stOffset + 1, 0);
      stOffset += 3;
      k++;
    }
    stOffset += 2;
    // Figure F.8: Encoding the magnitude category of v
    int m = 0;
    v -= 1;
    if (v != 0) {
      arithEncode(cinfo, st, stOffset, 1);
      m = 1;
      int v2 = v;
      v2 >>= 1;
      if (v2 != 0) {
        arithEncode(cinfo, st, stOffset, 1);
        m <<= 1;
        stOffset = (k <= cinfo.arithAcK[tbl] ? 189 : 217);
        v2 >>= 1;
        while (v2 != 0) {
          arithEncode(cinfo, st, stOffset, 1);
          m <<= 1;
          stOffset += 1;
          v2 >>= 1;
        }
      }
    }
    arithEncode(cinfo, st, stOffset, 0);
    // Figure F.9: Encoding the magnitude bit pattern of v
    stOffset += 14;
    m >>= 1;
    while (m != 0) {
      arithEncode(cinfo, st, stOffset, (m & v) != 0 ? 1 : 0);
      m >>= 1;
    }
  }

  // Encode EOB decision only if k <= cinfo->Se
  if (k <= cinfo.se) {
    stOffset = 3 * (k - 1);
    st = acStats;
    arithEncode(cinfo, st, stOffset, 1);
  }

  return true;
}

// ============================================================
// encode_mcu_DC_refine
// ============================================================

/// MCU encoding for DC successive approximation refinement scan.
bool encodeMcuDcRefine(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy as ArithEntropyEncoder;
  final int al = cinfo.al;

  // Emit restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _emitRestart(cinfo, entropy.nextRestartNum);
      entropy.restartsToGo = cinfo.restartInterval;
      entropy.nextRestartNum++;
      entropy.nextRestartNum &= 7;
    }
    entropy.restartsToGo--;
  }

  final st = entropy.fixedBin; // use fixed probability estimation

  // Encode the MCU data blocks
  for (int blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    // We simply emit the Al'th bit of the DC coefficient value.
    arithEncode(cinfo, st, 0, (mcuData[blkn][0][0] >> al) & 1);
  }

  return true;
}

// ============================================================
// encode_mcu_AC_refine
// ============================================================

/// MCU encoding for AC successive approximation refinement scan.
bool encodeMcuAcRefine(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final Int32List naturalOrder = jpegNaturalOrder;
  final entropy = cinfo.entropy as ArithEntropyEncoder;
  JBlockRow block;
  Uint8List st;
  int stOffset;
  int tbl;

  // Emit restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _emitRestart(cinfo, entropy.nextRestartNum);
      entropy.restartsToGo = cinfo.restartInterval;
      entropy.nextRestartNum++;
      entropy.nextRestartNum &= 7;
    }
    entropy.restartsToGo--;
  }

  // Encode the MCU data block
  block = mcuData[0];
  tbl = cinfo.curCompInfo[0].acTblNo;
  final acStats = entropy.acStats[tbl]!;

  // Section G.1.3.3: Encoding of AC coefficients

  // Establish EOB (end-of-block) index
  int v = 0;
  int ke = cinfo.se;
  for (; ke > 0; ke--) {
    v = block[0][naturalOrder[ke]];
    if (v >= 0) {
      v >>= cinfo.al;
      if (v != 0) break;
    } else {
      v = -v;
      v >>= cinfo.al;
      if (v != 0) break;
    }
  }

  // Establish EOBx (previous stage end-of-block) index
  int kex = ke;
  for (; kex > 0; kex--) {
    v = block[0][naturalOrder[kex]];
    if (v >= 0) {
      v >>= cinfo.ah;
      if (v != 0) break;
    } else {
      v = -v;
      v >>= cinfo.ah;
      if (v != 0) break;
    }
  }

  // Figure G.10: Encode_AC_Coefficients_SA
  int k = cinfo.ss;
  for (; k <= ke; k++) {
    stOffset = 3 * (k - 1);
    st = acStats;
    if (k > kex) {
      arithEncode(cinfo, st, stOffset, 0); // EOB decision
    }
    for (;;) {
      v = block[0][naturalOrder[k]];
      if (v >= 0) {
        v >>= cinfo.al;
        if (v != 0) {
          if (v >> 1 != 0) {
            // previously nonzero coef
            arithEncode(cinfo, st, stOffset + 2, v & 1);
          } else {
            // newly nonzero coef
            arithEncode(cinfo, st, stOffset + 1, 1);
            arithEncode(cinfo, entropy.fixedBin, 0, 0);
          }
          break;
        }
      } else {
        v = -v;
        v >>= cinfo.al;
        if (v != 0) {
          if (v >> 1 != 0) {
            // previously nonzero coef
            arithEncode(cinfo, st, stOffset + 2, v & 1);
          } else {
            // newly nonzero coef
            arithEncode(cinfo, st, stOffset + 1, 1);
            arithEncode(cinfo, entropy.fixedBin, 0, 1);
          }
          break;
        }
      }
      arithEncode(cinfo, st, stOffset + 1, 0);
      stOffset += 3;
      k++;
    }
  }

  // Encode EOB decision only if k <= cinfo->Se
  if (k <= cinfo.se) {
    stOffset = 3 * (k - 1);
    st = acStats;
    arithEncode(cinfo, st, stOffset, 1);
  }

  return true;
}

// ============================================================
// encode_mcu — encode and output one MCU (sequential mode)
// ============================================================

/// Encode and output one MCU's worth of arithmetic-compressed coefficients.
bool encodeMcuArith(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final Int32List naturalOrder = jpegNaturalOrder;
  final entropy = cinfo.entropy as ArithEntropyEncoder;
  JBlockRow block;
  Uint8List st;
  int stOffset;
  int tbl;

  // Emit restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _emitRestart(cinfo, entropy.nextRestartNum);
      entropy.restartsToGo = cinfo.restartInterval;
      entropy.nextRestartNum++;
      entropy.nextRestartNum &= 7;
    }
    entropy.restartsToGo--;
  }

  // Encode the MCU data blocks
  for (int blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    block = mcuData[blkn];
    final ci = cinfo.mcuMembership[blkn];
    final compptr = cinfo.curCompInfo[ci];

    // Sections F.1.4.1 & F.1.4.4.1: Encoding of DC coefficients

    tbl = compptr.dcTblNo;

    // Table F.4: Point to statistics bin S0 for DC coefficient coding
    final dcStats = entropy.dcStats[tbl]!;
    stOffset = entropy.dcContext[ci];
    st = dcStats;

    // Figure F.4: Encode_DC_DIFF
    int v = block[0][0] - entropy.lastDcVal[ci];
    if (v == 0) {
      arithEncode(cinfo, st, stOffset, 0);
      entropy.dcContext[ci] = 0; // zero diff category
    } else {
      entropy.lastDcVal[ci] = block[0][0];
      arithEncode(cinfo, st, stOffset, 1);
      // Figure F.6: Encoding nonzero value v
      // Figure F.7: Encoding the sign of v
      if (v > 0) {
        arithEncode(cinfo, st, stOffset + 1, 0); // Table F.4: SS = S0 + 1
        stOffset += 2; // Table F.4: SP = S0 + 2
        entropy.dcContext[ci] = 4; // small positive diff category
      } else {
        v = -v;
        arithEncode(cinfo, st, stOffset + 1, 1); // Table F.4: SS = S0 + 1
        stOffset += 3; // Table F.4: SN = S0 + 3
        entropy.dcContext[ci] = 8; // small negative diff category
      }
      // Figure F.8: Encoding the magnitude category of v
      int m = 0;
      v -= 1;
      if (v != 0) {
        arithEncode(cinfo, st, stOffset, 1);
        m = 1;
        int v2 = v;
        stOffset = 20; // Table F.4: X1 = 20
        v2 >>= 1;
        while (v2 != 0) {
          arithEncode(cinfo, st, stOffset, 1);
          m <<= 1;
          stOffset += 1;
          v2 >>= 1;
        }
      }
      arithEncode(cinfo, st, stOffset, 0);
      // Section F.1.4.4.1.2: Establish dc_context conditioning category
      if (m < (1 << cinfo.arithDcL[tbl]) >> 1) {
        entropy.dcContext[ci] = 0; // zero diff category
      } else if (m > (1 << cinfo.arithDcU[tbl]) >> 1) {
        entropy.dcContext[ci] += 8; // large diff category
      }
      // Figure F.9: Encoding the magnitude bit pattern of v
      stOffset += 14;
      m >>= 1;
      while (m != 0) {
        arithEncode(cinfo, st, stOffset, (m & v) != 0 ? 1 : 0);
        m >>= 1;
      }
    }

    // Sections F.1.4.2 & F.1.4.4.2: Encoding of AC coefficients

    tbl = compptr.acTblNo;
    final acStats = entropy.acStats[tbl]!;

    // Establish EOB (end-of-block) index
    int ke = dctSize2 - 1;
    for (; ke > 0; ke--) {
      if (block[0][naturalOrder[ke]] != 0) break;
    }

    // Figure F.5: Encode_AC_Coefficients
    int k = 1;
    for (; k <= ke; k++) {
      stOffset = 3 * (k - 1);
      st = acStats;
      arithEncode(cinfo, st, stOffset, 0); // EOB decision
      int v2;
      while ((v2 = block[0][naturalOrder[k]]) == 0) {
        arithEncode(cinfo, st, stOffset + 1, 0);
        stOffset += 3;
        k++;
      }
      arithEncode(cinfo, st, stOffset + 1, 1);
      // Figure F.6: Encoding nonzero value v
      // Figure F.7: Encoding the sign of v
      if (v2 > 0) {
        arithEncode(cinfo, entropy.fixedBin, 0, 0);
      } else {
        v2 = -v2;
        arithEncode(cinfo, entropy.fixedBin, 0, 1);
      }
      stOffset += 2;
      // Figure F.8: Encoding the magnitude category of v
      int m = 0;
      v2 -= 1;
      if (v2 != 0) {
        arithEncode(cinfo, st, stOffset, 1);
        m = 1;
        int v3 = v2;
        v3 >>= 1;
        if (v3 != 0) {
          arithEncode(cinfo, st, stOffset, 1);
          m <<= 1;
          stOffset = (k <= cinfo.arithAcK[tbl] ? 189 : 217);
          v3 >>= 1;
          while (v3 != 0) {
            arithEncode(cinfo, st, stOffset, 1);
            m <<= 1;
            stOffset += 1;
            v3 >>= 1;
          }
        }
      }
      arithEncode(cinfo, st, stOffset, 0);
      // Figure F.9: Encoding the magnitude bit pattern of v
      stOffset += 14;
      m >>= 1;
      while (m != 0) {
        arithEncode(cinfo, st, stOffset, (m & v2) != 0 ? 1 : 0);
        m >>= 1;
      }
    }
    // Encode EOB decision only if k <= DCTSIZE2 - 1
    if (k <= dctSize2 - 1) {
      stOffset = 3 * (k - 1);
      st = acStats;
      arithEncode(cinfo, st, stOffset, 1);
    }
  }

  return true;
}

// ============================================================
// start_pass — initialize for an arithmetic-compressed scan
// ============================================================

/// Initialize for an arithmetic-compressed scan.
void _startPass(JpegCompress cinfo, bool gatherStatistics) {
  final entropy = cinfo.entropy as ArithEntropyEncoder;

  if (gatherStatistics) {
    // Make sure to avoid that in the master control logic!
    // We are fully adaptive here and need no extra
    // statistics gathering pass!
    errexit(cinfo, JMessageCode.jerrNotimpl);
  }

  // We assume jcmaster.c already validated the progressive scan parameters.

  // Select execution routines
  if (cinfo.progressiveMode) {
    if (cinfo.ah == 0) {
      if (cinfo.ss == 0) {
        entropy.encodeMcu = encodeMcuDcFirst;
      } else {
        entropy.encodeMcu = encodeMcuAcFirst;
      }
    } else {
      if (cinfo.ss == 0) {
        entropy.encodeMcu = encodeMcuDcRefine;
      } else {
        entropy.encodeMcu = encodeMcuAcRefine;
      }
    }
  } else {
    entropy.encodeMcu = encodeMcuArith;
  }

  // Allocate & initialize requested statistics areas
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    // DC needs no table for refinement scan
    if (!cinfo.progressiveMode || (cinfo.ss == 0 && cinfo.ah == 0)) {
      final tbl = compptr.dcTblNo;
      if (tbl < 0 || tbl >= numArithTbls) {
        errexit1(
            cinfo.err as JpegErrorMgr, JMessageCode.jerrNoArithTable, tbl);
      }
      if (entropy.dcStats[tbl] == null) {
        entropy.dcStats[tbl] = Uint8List(_dcStatBins);
      }
      // memset to 0 — already zeroed on allocation, but reset for reuse
      final stats = entropy.dcStats[tbl]!;
      for (int i = 0; i < _dcStatBins; i++) {
        stats[i] = 0;
      }
      // Initialize DC predictions to 0
      entropy.lastDcVal[ci] = 0;
      entropy.dcContext[ci] = 0;
    }
    // AC needs no table when not present
    if (!cinfo.progressiveMode || cinfo.se != 0) {
      final tbl = compptr.acTblNo;
      if (tbl < 0 || tbl >= numArithTbls) {
        errexit1(
            cinfo.err as JpegErrorMgr, JMessageCode.jerrNoArithTable, tbl);
      }
      if (entropy.acStats[tbl] == null) {
        entropy.acStats[tbl] = Uint8List(_acStatBins);
      }
      // memset to 0 — reset for reuse
      final stats = entropy.acStats[tbl]!;
      for (int i = 0; i < _acStatBins; i++) {
        stats[i] = 0;
      }
    }
  }

  // Initialize arithmetic encoding variables
  entropy.c = 0;
  entropy.a = 0x10000;
  entropy.sc = 0;
  entropy.zc = 0;
  entropy.ct = 11;
  entropy.buffer = -1; // empty

  // Initialize restart stuff
  entropy.restartsToGo = cinfo.restartInterval;
  entropy.nextRestartNum = 0;
}

// ============================================================
// jinit_arith_encoder — module initialization routine
// ============================================================

/// Module initialization routine for arithmetic entropy encoding.
///
/// Allocates the [ArithEntropyEncoder] and attaches it to `cinfo.entropy`.
/// The encoder extends [JpegEntropyEncoder], providing the method-pointer
/// interface (`startPass`, `encodeMcu`, `finishPass`) directly.
void jinitArithEncoder(JpegCompress cinfo) {
  final entropy = ArithEntropyEncoder();

  // Set up method pointers
  entropy.startPass = _startPass;
  entropy.finishPass = finishPassArith;

  // Mark tables unallocated
  for (int i = 0; i < numArithTbls; i++) {
    entropy.dcStats[i] = null;
    entropy.acStats[i] = null;
  }

  // Initialize index for fixed probability estimation
  entropy.fixedBin[0] = 113;

  // Attach encoder to cinfo
  cinfo.entropy = entropy;
}