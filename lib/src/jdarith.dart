/*
 * jdarith.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Developed 1997-2015 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015-2020, 2022, D. R. Commander.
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

/// Equivalent of C `#define NEG_1  ((unsigned int)-1)` — all bits set.

/// Allocation chunk size for DC statistics bins.
///
/// We use a compact representation with 1 byte per statistics bin.
/// This 1 byte per statistics bin contains the meaning of the MPS
/// (more probable symbol) in the highest bit (mask 0x80), and the
/// index into the probability estimation state machine table
/// in the lower bits (mask 0x7F).
const int _dcStatBins = 64;

/// Allocation chunk size for AC statistics bins.
const int _acStatBins = 256;

// ============================================================
// ArithEntropyDecoder — expanded entropy decoder object
// ============================================================

/// Expanded entropy decoder object for arithmetic decoding.
///
/// Mirrors the C `arith_entropy_decoder` struct.  Extends
/// [JpegEntropyDecoder] so it can be assigned directly to
/// `cinfo.entropy`.
class ArithEntropyDecoder extends JpegEntropyDecoder {
  /// C register, base of coding interval + input bit buffer
  JLONG c = 0;

  /// A register, normalized size of coding interval
  JLONG a = 0;

  /// Bit shift counter, # of bits left in bit buffer part of C.
  /// init: ct = -16
  /// run:  ct = 0..7
  /// error: ct = -1
  int ct = 0;

  /// Last DC coef for each component
  final List<int> lastDcVal = List<int>.filled(maxCompsInScan, 0);

  /// Context index for DC conditioning
  final List<int> dcContext = List<int>.filled(maxCompsInScan, 0);

  /// MCUs left in this restart interval
  int restartsToGo = 0;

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
// get_byte — read next input byte
// ============================================================

/// Read next input byte; we do not support suspension in this module.
int _getByte(JpegDecompress cinfo) {
  final src = cinfo.src!;

  if (src.bytesInBuffer == 0) {
    if (src.fillInputBuffer == null || !src.fillInputBuffer!(cinfo)) {
      errexit(cinfo, JMessageCode.jerrCantSuspend);
    }
  }
  src.bytesInBuffer--;
  final val = src.buffer[src.nextInputByte];
  src.nextInputByte++;
  return val;
}

// ============================================================
// arith_decode — the core arithmetic decoding routine
// ============================================================

/// The core arithmetic decoding routine (common in JPEG and JBIG).
///
/// [st] is the statistics array, [stOffset] is the index into it.
/// Return value is 0 or 1 (binary decision).
///
/// Uses a floating cut-point between the coding interval base and the
/// next-bits buffer in the C register, controlled by the bit shift
/// counter CT.  This means only one (variable) shift is needed for the
/// LPS/MPS decision, and no renormalization update of C is needed
/// (except for new data insertion).
int arithDecode(JpegDecompress cinfo, Uint8List st, int stOffset) {
  final e = cinfo.entropy as ArithEntropyDecoder;
  int nl, nm;
  JLONG qe, temp;
  int sv, data;

  // Keep the A/C/CT registers in locals for the duration of the call
  // (mirrors how the C compiler keeps the struct fields in registers).
  int a = e.a;
  int c = e.c;
  int ct = e.ct;

  // Renormalization & data input per section D.2.6
  while (a < 0x8000) {
    ct--;
    if (ct < 0) {
      // Need to fetch next data byte
      if (cinfo.unreadMarker != 0) {
        data = 0; // stuff zero data
      } else {
        data = _getByte(cinfo); // read next input byte
        if (data == 0xFF) {
          // zero stuff or marker code
          do {
            data = _getByte(cinfo);
          } while (data == 0xFF); // swallow extra 0xFF bytes
          if (data == 0) {
            data = 0xFF; // discard stuffed zero byte
          } else {
            // Note: Different from the Huffman decoder, hitting
            // a marker while processing the compressed data
            // segment is legal in arithmetic coding.
            // The convention is to supply zero data
            // then until decoding is complete.
            cinfo.unreadMarker = data;
            data = 0;
          }
        }
      }
      c = (c << 8) | data; // insert data into C register
      ct += 8; // update bit shift counter
      if (ct < 0) {
        // Need more initial bytes
        ct++;
        if (ct == 0) {
          // Got 2 initial bytes -> re-init A and exit loop
          a = 0x8000; // => a = 0x10000L after loop exit
        }
      }
    }
    a <<= 1;
  }

  // Fetch values from our compact representation of Table D.2:
  // Qe values and probability estimation state machine
  sv = st[stOffset];
  qe = jpegAritab[sv & 0x7F]; // => Qe_Value
  nl = qe & 0xFF; // Next_Index_LPS + Switch_MPS
  qe = qe >> 8;
  nm = qe & 0xFF; // Next_Index_MPS
  qe = qe >> 8;

  // Decode & estimation procedures per sections D.2.4 & D.2.5
  temp = a - qe;
  a = temp;
  temp <<= ct;
  if (c >= temp) {
    c -= temp;
    // Conditional LPS (less probable symbol) exchange
    if (a < qe) {
      a = qe;
      st[stOffset] = (sv & 0x80) ^ nm; // Estimate_after_MPS
    } else {
      a = qe;
      st[stOffset] = (sv & 0x80) ^ nl; // Estimate_after_LPS
      sv ^= 0x80; // Exchange LPS/MPS
    }
  } else if (a < 0x8000) {
    // Conditional MPS (more probable symbol) exchange
    if (a < qe) {
      st[stOffset] = (sv & 0x80) ^ nl; // Estimate_after_LPS
      sv ^= 0x80; // Exchange LPS/MPS
    } else {
      st[stOffset] = (sv & 0x80) ^ nm; // Estimate_after_MPS
    }
  }

  e.a = a;
  e.c = c;
  e.ct = ct;
  return sv >> 7;
}

// ============================================================
// process_restart — check for a restart marker & resynchronize
// ============================================================

/// Check for a restart marker & resynchronize decoder.
void _processRestart(JpegDecompress cinfo) {
  final entropy = cinfo.entropy as ArithEntropyDecoder;

  // Advance past the RSTn marker
  if (cinfo.marker?.readRestartMarker == null ||
      !(cinfo.marker!.readRestartMarker as bool Function(JpegDecompress))(cinfo)) {
    errexit(cinfo, JMessageCode.jerrCantSuspend);
  }

  // Re-initialize statistics areas
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    if (!cinfo.progressiveMode || (cinfo.ss == 0 && cinfo.ah == 0)) {
      final stats = entropy.dcStats[compptr.dcTblNo]!;
      for (int i = 0; i < _dcStatBins; i++) {
        stats[i] = 0;
      }
      // Reset DC predictions to 0
      entropy.lastDcVal[ci] = 0;
      entropy.dcContext[ci] = 0;
    }
    if (!cinfo.progressiveMode || cinfo.ss != 0) {
      final stats = entropy.acStats[compptr.acTblNo]!;
      for (int i = 0; i < _acStatBins; i++) {
        stats[i] = 0;
      }
    }
  }

  // Reset arithmetic decoding variables
  entropy.c = 0;
  entropy.a = 0;
  entropy.ct = -16; // force reading 2 initial bytes to fill C

  // Reset restart counter
  entropy.restartsToGo = cinfo.restartInterval;
}

// ============================================================
// decode_mcu_DC_first
// ============================================================

/// MCU decoding for DC initial scan (either spectral selection,
/// or first pass of successive approximation).
bool decodeMcuDcFirst(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy as ArithEntropyDecoder;
  JBlockRow? block;
  Uint8List st;
  int stOffset;
  int tbl, sign;

  // Process restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _processRestart(cinfo);
    }
    entropy.restartsToGo--;
  }

  if (entropy.ct == -1) return true; // if error do nothing

  // Outer loop handles each block in the MCU
  for (int blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    block = mcuData[blkn];
    final ci = cinfo.mcuMembership[blkn];
    tbl = cinfo.curCompInfo[ci].dcTblNo;

    // Sections F.2.4.1 & F.1.4.4.1: Decoding of DC coefficients

    // Table F.4: Point to statistics bin S0 for DC coefficient coding
    final dcStats = entropy.dcStats[tbl]!;
    stOffset = entropy.dcContext[ci];
    st = dcStats;

    // Figure F.19: Decode_DC_DIFF
    if (arithDecode(cinfo, st, stOffset) == 0) {
      entropy.dcContext[ci] = 0;
    } else {
      // Figure F.21: Decoding nonzero value v
      // Figure F.22: Decoding the sign of v
      sign = arithDecode(cinfo, st, stOffset + 1);
      stOffset += 2;
      stOffset += sign;
      // Figure F.23: Decoding the magnitude category of v
      int m = arithDecode(cinfo, st, stOffset);
      if (m != 0) {
        stOffset = 20; // Table F.4: X1 = 20
        while (arithDecode(cinfo, st, stOffset) != 0) {
          m <<= 1;
          if (m == 0x8000) {
            warnms(cinfo, JMessageCode.jwrnArithBadCode);
            entropy.ct = -1; // magnitude overflow
            return true;
          }
          stOffset += 1;
        }
      }
      // Section F.1.4.4.1.2: Establish dc_context conditioning category
      if (m < (1 << cinfo.arithDcL[tbl]) >> 1) {
        entropy.dcContext[ci] = 0; // zero diff category
      } else if (m > (1 << cinfo.arithDcU[tbl]) >> 1) {
        entropy.dcContext[ci] = 12 + (sign * 4); // large diff category
      } else {
        entropy.dcContext[ci] = 4 + (sign * 4); // small diff category
      }
      int v = m;
      // Figure F.24: Decoding the magnitude bit pattern of v
      stOffset += 14;
      m >>= 1;
      while (m != 0) {
        if (arithDecode(cinfo, st, stOffset) != 0) v |= m;
        m >>= 1;
      }
      v += 1;
      if (sign != 0) v = -v;
      entropy.lastDcVal[ci] =
          (entropy.lastDcVal[ci] + v) & 0xffff;
    }

    // Scale and output the DC coefficient
    // (assumes jpeg_natural_order[0]=0)
    // C: (*block)[0] = (JCOEF)((unsigned)entropy->last_dc_val[ci] << cinfo->Al);
    // JCOEF is a 16-bit type, so emulate the truncation + sign extension.
    block[0][0] = (entropy.lastDcVal[ci] << cinfo.al).toSigned(16);
  }

  return true;
}

// ============================================================
// decode_mcu_AC_first
// ============================================================

/// MCU decoding for AC initial scan (either spectral selection,
/// or first pass of successive approximation).
bool decodeMcuAcFirst(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final Int32List naturalOrder = jpegNaturalOrder;
  final entropy = cinfo.entropy as ArithEntropyDecoder;
  JBlockRow block;
  Uint8List st;
  int stOffset;
  int tbl, sign;

  // Process restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _processRestart(cinfo);
    }
    entropy.restartsToGo--;
  }

  if (entropy.ct == -1) return true; // if error do nothing

  // There is always only one block per MCU
  block = mcuData[0];
  tbl = cinfo.curCompInfo[0].acTblNo;
  final acStats = entropy.acStats[tbl]!;

  // Sections F.2.4.2 & F.1.4.4.2: Decoding of AC coefficients

  // Figure F.20: Decode_AC_coefficients
  for (int k = cinfo.ss; k <= cinfo.se; k++) {
    stOffset = 3 * (k - 1);
    st = acStats;
    if (arithDecode(cinfo, st, stOffset) != 0) break; // EOB flag
    while (arithDecode(cinfo, st, stOffset + 1) == 0) {
      stOffset += 3;
      k++;
      if (k > cinfo.se) {
        warnms(cinfo, JMessageCode.jwrnArithBadCode);
        entropy.ct = -1; // spectral overflow
        return true;
      }
    }
    // Figure F.21: Decoding nonzero value v
    // Figure F.22: Decoding the sign of v
    sign = arithDecode(cinfo, entropy.fixedBin, 0);
    stOffset += 2;
    // Figure F.23: Decoding the magnitude category of v
    int m = arithDecode(cinfo, st, stOffset);
    if (m != 0) {
      if (arithDecode(cinfo, st, stOffset) != 0) {
        m <<= 1;
        stOffset = (k <= cinfo.arithAcK[tbl] ? 189 : 217);
        while (arithDecode(cinfo, st, stOffset) != 0) {
          m <<= 1;
          if (m == 0x8000) {
            warnms(cinfo, JMessageCode.jwrnArithBadCode);
            entropy.ct = -1; // magnitude overflow
            return true;
          }
          stOffset += 1;
        }
      }
    }
    int v = m;
    // Figure F.24: Decoding the magnitude bit pattern of v
    stOffset += 14;
    m >>= 1;
    while (m != 0) {
      if (arithDecode(cinfo, st, stOffset) != 0) v |= m;
      m >>= 1;
    }
    v += 1;
    if (sign != 0) v = -v;
    // Scale and output coefficient in natural (dezigzagged) order
    // C: (*block)[...] = (JCOEF)((unsigned)v << cinfo->Al); JCOEF is 16-bit.
    block[0][naturalOrder[k]] = (v << cinfo.al).toSigned(16);
  }

  return true;
}

// ============================================================
// decode_mcu_DC_refine
// ============================================================

/// MCU decoding for DC successive approximation refinement scan.
bool decodeMcuDcRefine(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy as ArithEntropyDecoder;
  Uint8List st;

  // Process restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _processRestart(cinfo);
    }
    entropy.restartsToGo--;
  }

  st = entropy.fixedBin; // use fixed probability estimation
  final int p1 = 1 << cinfo.al; // 1 in the bit position being coded

  // Outer loop handles each block in the MCU
  for (int blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    // Encoded data is simply the next bit of the two's-complement DC value
    if (arithDecode(cinfo, st, 0) != 0) {
      mcuData[blkn][0][0] |= p1;
    }
  }

  return true;
}

// ============================================================
// decode_mcu_AC_refine
// ============================================================

/// MCU decoding for AC successive approximation refinement scan.
bool decodeMcuAcRefine(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final Int32List naturalOrder = jpegNaturalOrder;
  final entropy = cinfo.entropy as ArithEntropyDecoder;
  JBlockRow block;
  Uint8List st;
  int stOffset;
  int tbl, k, kex;

  // Process restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _processRestart(cinfo);
    }
    entropy.restartsToGo--;
  }

  if (entropy.ct == -1) return true; // if error do nothing

  // There is always only one block per MCU
  block = mcuData[0];
  tbl = cinfo.curCompInfo[0].acTblNo;
  final acStats = entropy.acStats[tbl]!;

  final int p1 = 1 << cinfo.al; // 1 in the bit position being coded
  // C: m1 = (NEG_1 << cinfo->Al), always used as (JCOEF)m1 — numerically
  // identical to a signed -1 << Al for in-range coefficients.
  final int m1 = (-1) << cinfo.al; // -1 in the bit position being coded

  // Establish EOBx (previous stage end-of-block) index
  for (kex = cinfo.se; kex > 0; kex--) {
    if (block[0][naturalOrder[kex]] != 0) break;
  }

  for (k = cinfo.ss; k <= cinfo.se; k++) {
    stOffset = 3 * (k - 1);
    st = acStats;
    if (k > kex) {
      if (arithDecode(cinfo, st, stOffset) != 0) break; // EOB flag
    }
    for (;;) {
      final int coefIdx = naturalOrder[k];
      final int coef = block[0][coefIdx];
      if (coef != 0) {
        // previously nonzero coef
        if (arithDecode(cinfo, st, stOffset + 2) != 0) {
          if (coef < 0) {
            block[0][coefIdx] = coef + m1;
          } else {
            block[0][coefIdx] = coef + p1;
          }
        }
        break;
      }
      if (arithDecode(cinfo, st, stOffset + 1) != 0) {
        // newly nonzero coef
        if (arithDecode(cinfo, entropy.fixedBin, 0) != 0) {
          block[0][coefIdx] = m1;
        } else {
          block[0][coefIdx] = p1;
        }
        break;
      }
      stOffset += 3;
      k++;
      if (k > cinfo.se) {
        warnms(cinfo, JMessageCode.jwrnArithBadCode);
        entropy.ct = -1; // spectral overflow
        return true;
      }
    }
  }

  return true;
}

// ============================================================
// decode_mcu — sequential-mode arithmetic MCU decoding
// ============================================================

/// Decode one MCU's worth of arithmetic-compressed coefficients
/// (sequential mode).
bool decodeMcuArith(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final Int32List naturalOrder = jpegNaturalOrder;
  final entropy = cinfo.entropy as ArithEntropyDecoder;
  JBlockRow block;
  Uint8List st;
  int stOffset;
  int tbl, sign;

  // Process restart marker if needed
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      _processRestart(cinfo);
    }
    entropy.restartsToGo--;
  }

  if (entropy.ct == -1) return true; // if error do nothing

  // Outer loop handles each block in the MCU
  for (int blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    block = mcuData[blkn];
    final ci = cinfo.mcuMembership[blkn];
    final compptr = cinfo.curCompInfo[ci];

    // Sections F.2.4.1 & F.1.4.4.1: Decoding of DC coefficients

    tbl = compptr.dcTblNo;

    // Table F.4: Point to statistics bin S0 for DC coefficient coding
    final dcStats = entropy.dcStats[tbl]!;
    stOffset = entropy.dcContext[ci];
    st = dcStats;

    // Figure F.19: Decode_DC_DIFF
    if (arithDecode(cinfo, st, stOffset) == 0) {
      entropy.dcContext[ci] = 0;
    } else {
      // Figure F.21: Decoding nonzero value v
      // Figure F.22: Decoding the sign of v
      sign = arithDecode(cinfo, st, stOffset + 1);
      stOffset += 2;
      stOffset += sign;
      // Figure F.23: Decoding the magnitude category of v
      int m = arithDecode(cinfo, st, stOffset);
      if (m != 0) {
        stOffset = 20; // Table F.4: X1 = 20
        while (arithDecode(cinfo, st, stOffset) != 0) {
          m <<= 1;
          if (m == 0x8000) {
            warnms(cinfo, JMessageCode.jwrnArithBadCode);
            entropy.ct = -1; // magnitude overflow
            return true;
          }
          stOffset += 1;
        }
      }
      // Section F.1.4.4.1.2: Establish dc_context conditioning category
      if (m < (1 << cinfo.arithDcL[tbl]) >> 1) {
        entropy.dcContext[ci] = 0; // zero diff category
      } else if (m > (1 << cinfo.arithDcU[tbl]) >> 1) {
        entropy.dcContext[ci] = 12 + (sign * 4); // large diff category
      } else {
        entropy.dcContext[ci] = 4 + (sign * 4); // small diff category
      }
      int v = m;
      // Figure F.24: Decoding the magnitude bit pattern of v
      stOffset += 14;
      m >>= 1;
      while (m != 0) {
        if (arithDecode(cinfo, st, stOffset) != 0) v |= m;
        m >>= 1;
      }
      v += 1;
      if (sign != 0) v = -v;
      entropy.lastDcVal[ci] =
          (entropy.lastDcVal[ci] + v) & 0xffff;
    }

    // C: (*block)[0] = (JCOEF)entropy->last_dc_val[ci]; JCOEF is 16-bit.
    block[0][0] = entropy.lastDcVal[ci].toSigned(16);

    // Sections F.2.4.2 & F.1.4.4.2: Decoding of AC coefficients

    tbl = compptr.acTblNo;
    final acStats = entropy.acStats[tbl]!;

    // Figure F.20: Decode_AC_coefficients
    int k;
    for (k = 1; k <= dctSize2 - 1; k++) {
      stOffset = 3 * (k - 1);
      st = acStats;
      if (arithDecode(cinfo, st, stOffset) != 0) break; // EOB flag
      while (arithDecode(cinfo, st, stOffset + 1) == 0) {
        stOffset += 3;
        k++;
        if (k > dctSize2 - 1) {
          warnms(cinfo, JMessageCode.jwrnArithBadCode);
          entropy.ct = -1; // spectral overflow
          return true;
        }
      }
      // Figure F.21: Decoding nonzero value v
      // Figure F.22: Decoding the sign of v
      sign = arithDecode(cinfo, entropy.fixedBin, 0);
      stOffset += 2;
      // Figure F.23: Decoding the magnitude category of v
      int m = arithDecode(cinfo, st, stOffset);
      if (m != 0) {
        if (arithDecode(cinfo, st, stOffset) != 0) {
          m <<= 1;
          stOffset = (k <= cinfo.arithAcK[tbl] ? 189 : 217);
          while (arithDecode(cinfo, st, stOffset) != 0) {
            m <<= 1;
            if (m == 0x8000) {
              warnms(cinfo, JMessageCode.jwrnArithBadCode);
              entropy.ct = -1; // magnitude overflow
              return true;
            }
            stOffset += 1;
          }
        }
      }
      int v = m;
      // Figure F.24: Decoding the magnitude bit pattern of v
      stOffset += 14;
      m >>= 1;
      while (m != 0) {
        if (arithDecode(cinfo, st, stOffset) != 0) v |= m;
        m >>= 1;
      }
      v += 1;
      if (sign != 0) v = -v;
      // C: (*block)[jpeg_natural_order[k]] = (JCOEF)v; JCOEF is 16-bit.
      block[0][naturalOrder[k]] = v.toSigned(16);
    }
  }

  return true;
}

// ============================================================
// start_pass — initialize for an arithmetic-compressed scan
// ============================================================

/// Initialize for an arithmetic-compressed scan.
void _startPass(JpegDecompress cinfo) {
  final entropy = cinfo.entropy as ArithEntropyDecoder;

  if (cinfo.progressiveMode) {
    // Validate progressive scan parameters
    if (cinfo.ss == 0) {
      if (cinfo.se != 0) {
        gotoBad(cinfo);
      }
    } else {
      // need not check Ss/Se < 0 since they came from unsigned bytes
      if (cinfo.se < cinfo.ss || cinfo.se > dctSize2 - 1) {
        gotoBad(cinfo);
      }
      // AC scans may have only one component
      if (cinfo.compsInScan != 1) {
        gotoBad(cinfo);
      }
    }
    if (cinfo.ah != 0) {
      // Successive approximation refinement scan: must have Al = Ah-1.
      if (cinfo.ah - 1 != cinfo.al) {
        gotoBad(cinfo);
      }
    }
    if (cinfo.al > 13) {
      gotoBad(cinfo);
    }

    // Update progression status, and verify that scan order is legal.
    // Note that inter-scan inconsistencies are treated as warnings
    // not fatal errors ... not clear if this is right way to behave.
    for (int ci = 0; ci < cinfo.compsInScan; ci++) {
      final cindex = cinfo.curCompInfo[ci].componentIndex;
      // cinfo.coefBits is List<List<int>>?
      final coefBitPtr = cinfo.coefBits![cindex];
      final prevCoefBitPtr =
          cinfo.coefBits![cindex + cinfo.numComponents];
      if (cinfo.ss != 0 && coefBitPtr[0] < 0) {
        // AC without prior DC scan
        warnms2(cinfo,
            JMessageCode.jwrnBogusProgression, cindex, 0);
      }
      final int lo = cinfo.ss < 1 ? cinfo.ss : 1;
      final int hi = cinfo.se > 9 ? cinfo.se : 9;
      for (int coefi = lo; coefi <= hi; coefi++) {
        if (cinfo.inputScanNumber > 1) {
          prevCoefBitPtr[coefi] = coefBitPtr[coefi];
        } else {
          prevCoefBitPtr[coefi] = 0;
        }
      }
      for (int coefi = cinfo.ss; coefi <= cinfo.se; coefi++) {
        final int expected =
            coefBitPtr[coefi] < 0 ? 0 : coefBitPtr[coefi];
        if (cinfo.ah != expected) {
          warnms2(cinfo,
              JMessageCode.jwrnBogusProgression, cindex, coefi);
        }
        coefBitPtr[coefi] = cinfo.al;
      }
    }

    // Select MCU decoding routine
    if (cinfo.ah == 0) {
      if (cinfo.ss == 0) {
        entropy.decodeMcu = decodeMcuDcFirst;
      } else {
        entropy.decodeMcu = decodeMcuAcFirst;
      }
    } else {
      if (cinfo.ss == 0) {
        entropy.decodeMcu = decodeMcuDcRefine;
      } else {
        entropy.decodeMcu = decodeMcuAcRefine;
      }
    }
  } else {
    // Check that the scan parameters Ss, Se, Ah/Al are OK for sequential JPEG.
    // This ought to be an error condition, but we make it a warning.
    if (cinfo.ss != 0 ||
        cinfo.se != dctSize2 - 1 ||
        cinfo.ah != 0 ||
        cinfo.al != 0) {
      warnms(cinfo, JMessageCode.jwrnNotSequential);
    }
    // Select MCU decoding routine
    entropy.decodeMcu = decodeMcuArith;
  }

  // Allocate & initialize requested statistics areas
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    if (!cinfo.progressiveMode || (cinfo.ss == 0 && cinfo.ah == 0)) {
      final tbl = compptr.dcTblNo;
      if (tbl < 0 || tbl >= numArithTbls) {
        errexit1(
            cinfo.err as JpegErrorMgr, JMessageCode.jerrNoArithTable, tbl);
      }
      if (entropy.dcStats[tbl] == null) {
        entropy.dcStats[tbl] = Uint8List(_dcStatBins);
      }
      final stats = entropy.dcStats[tbl]!;
      for (int i = 0; i < _dcStatBins; i++) {
        stats[i] = 0;
      }
      // Initialize DC predictions to 0
      entropy.lastDcVal[ci] = 0;
      entropy.dcContext[ci] = 0;
    }
    if (!cinfo.progressiveMode || cinfo.ss != 0) {
      final tbl = compptr.acTblNo;
      if (tbl < 0 || tbl >= numArithTbls) {
        errexit1(
            cinfo.err as JpegErrorMgr, JMessageCode.jerrNoArithTable, tbl);
      }
      if (entropy.acStats[tbl] == null) {
        entropy.acStats[tbl] = Uint8List(_acStatBins);
      }
      final stats = entropy.acStats[tbl]!;
      for (int i = 0; i < _acStatBins; i++) {
        stats[i] = 0;
      }
    }
  }

  // Initialize arithmetic decoding variables
  entropy.c = 0;
  entropy.a = 0;
  entropy.ct = -16; // force reading 2 initial bytes to fill C
  entropy.insufficientData = false;

  // Initialize restart counter
  entropy.restartsToGo = cinfo.restartInterval;
}

/// Helper to raise the bad progression error (replaces C `goto bad`).
Never gotoBad(JpegDecompress cinfo) {
  errexit4(cinfo, JMessageCode.jerrBadProgression,
      cinfo.ss, cinfo.se, cinfo.ah, cinfo.al);
}

// ============================================================
// jinit_arith_decoder — module initialization routine
// ============================================================

/// Module initialization routine for arithmetic entropy decoding.
///
/// Allocates the [ArithEntropyDecoder] and attaches it to `cinfo.entropy`.
void jinitArithDecoder(JpegDecompress cinfo) {
  final entropy = ArithEntropyDecoder();

  // Set up method pointers
  entropy.startPass = _startPass;

  // Mark tables unallocated
  for (int i = 0; i < numArithTbls; i++) {
    entropy.dcStats[i] = null;
    entropy.acStats[i] = null;
  }

  // Initialize index for fixed probability estimation
  entropy.fixedBin[0] = 113;

  // Attach decoder to cinfo
  cinfo.entropy = entropy;

  if (cinfo.progressiveMode) {
    // Create progression status table
    cinfo.coefBits = List<List<int>>.generate(
        cinfo.numComponents * 2,
        (_) => List<int>.filled(dctSize2, -1));
  }
}