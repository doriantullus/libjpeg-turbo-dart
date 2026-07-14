/*
 * jddctmgr.dart
 *
 * Dart port of jddctmgr.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * Modified 2002-2010 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright 2009 Pierre Ossman <ossman@cendio.se> for Cendio AB
 * Copyright (C) 2010, 2015, 2022, 2025-2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains the inverse-DCT management logic.
 * This code selects a particular IDCT implementation to be used,
 * and it performs related housekeeping chores.  No code in this file
 * is executed per IDCT step, only during output pass setup.
 *
 * Note that the IDCT routines are responsible for performing coefficient
 * dequantization as well as the IDCT proper.  This module sets up the
 * dequantization multiplier table needed by the IDCT routine.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jdct.dart' show bindIdctPrecision;
import 'jidct_islow.dart';
import 'jidct_ifast.dart';
import 'jidct_float.dart';
import 'jidct_red.dart';

// ============================================================
// Private IDCT controller (mirrors my_idct_controller)
// ============================================================

class MyIdctController extends JpegInverseDct {
  /// IDCT method code that each multiplier table is currently set up for,
  /// or -1 if not yet set up.
  List<int> curMethod = List<int>.filled(maxComponents, -1);
}

// ============================================================
// Multiplier table union (mirrors multiplier_table)
// ============================================================

class MultiplierTable {
  final Int32List islowArray = Int32List(dctSize2);
  final Int32List ifastArray = Int32List(dctSize2);
  final Float64List floatArray = Float64List(dctSize2);
}

// ============================================================
// Fixed-point constants for ifast IDCT
// ============================================================

const int _constBits = 14;

/// Precomputed scale factors for ifast IDCT, scaled by 14 bits.
const List<int> _aanscales = [
  16384,
  22725,
  21407,
  19266,
  16384,
  12873,
  8867,
  4520,
  22725,
  31521,
  29692,
  26722,
  22725,
  17855,
  12299,
  6270,
  21407,
  29692,
  27969,
  25172,
  21407,
  16819,
  11585,
  5906,
  19266,
  26722,
  25172,
  22654,
  19266,
  15137,
  10426,
  5315,
  16384,
  22725,
  21407,
  19266,
  16384,
  12873,
  8867,
  4520,
  12873,
  17855,
  16819,
  15137,
  12873,
  10114,
  6967,
  3552,
  8867,
  12299,
  11585,
  10426,
  8867,
  6967,
  4799,
  2446,
  4520,
  6270,
  5906,
  5315,
  4520,
  3552,
  2446,
  1247,
];

/// AAN scale factors for float IDCT.
const List<double> _aanscalefactor = [
  1.0,
  1.387039845,
  1.306562965,
  1.175875602,
  1.0,
  0.785694958,
  0.541196100,
  0.275899379,
];

// ============================================================
// IDCT dispatch type — matches the function pointer in JpegInverseDct
// ============================================================

typedef InverseDctMethod =
    void Function(
      JpegDecompress cinfo,
      JpegComponentInfo compptr,
      List<int> coefBlock,
      JSampArray outputBuf,
      int outputCol,
    );

// ============================================================
// Adapter wrappers that bridge the existing IDCT function signatures
// (which take (coefBlock, quantTable, outputBuf, outputCol)) to the
// dispatch signature (which takes (cinfo, compptr, coefBlock, outputBuf, outputCol)).
// ============================================================

// The kernels themselves lack cinfo, so the wrappers bind the per-precision
// IDCT parameters (range-limit table/mask, PASS1_BITS, ifast dequant shift,
// float center bias) into jdct.dart's per-invocation context ON EVERY KERNEL
// INVOCATION.  Never set-once-at-init: two interleaved decompress objects
// with different precisions must not corrupt each other.

InverseDctMethod _wrapIslow(
  void Function(List<int>, List<int>, List<List<int>>, int) fn,
) {
  return (
    JpegDecompress cinfo,
    JpegComponentInfo compptr,
    List<int> coefBlock,
    JSampArray outputBuf,
    int outputCol,
  ) {
    final mtx = compptr.dctTable as MultiplierTable;
    bindIdctPrecision(
      cinfo.dataPrecision,
      shadowRecovery:
          cinfo.master!.jpegDataPrecision == 8 && cinfo.dataPrecision == 12,
    );
    fn(coefBlock, mtx.islowArray, outputBuf, outputCol);
  };
}

InverseDctMethod _wrapIfast(
  void Function(List<int>, List<int>, List<List<int>>, int) fn,
) {
  return (
    JpegDecompress cinfo,
    JpegComponentInfo compptr,
    List<int> coefBlock,
    JSampArray outputBuf,
    int outputCol,
  ) {
    final mtx = compptr.dctTable as MultiplierTable;
    bindIdctPrecision(
      cinfo.dataPrecision,
      shadowRecovery:
          cinfo.master!.jpegDataPrecision == 8 && cinfo.dataPrecision == 12,
    );
    fn(coefBlock, mtx.ifastArray, outputBuf, outputCol);
  };
}

InverseDctMethod _wrapFloat(
  void Function(List<int>, List<double>, List<List<int>>, int) fn,
) {
  return (
    JpegDecompress cinfo,
    JpegComponentInfo compptr,
    List<int> coefBlock,
    JSampArray outputBuf,
    int outputCol,
  ) {
    final mtx = compptr.dctTable as MultiplierTable;
    bindIdctPrecision(
      cinfo.dataPrecision,
      shadowRecovery:
          cinfo.master!.jpegDataPrecision == 8 && cinfo.dataPrecision == 12,
    );
    fn(coefBlock, mtx.floatArray, outputBuf, outputCol);
  };
}

// ============================================================
// start_pass — prepare for an output pass
// ============================================================

/// Prepare for an output pass: select proper IDCT routine for each
/// component and build a matching multiplier table.
void _startPass(JpegDecompress cinfo) {
  final idct = cinfo.idct as MyIdctController;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    int method = 0;
    InverseDctMethod? methodPtr;

    // Select the proper IDCT routine for this component's scaling
    switch (compptr.dctHScaledSize) {
      case 1:
        methodPtr = _wrapIslow(jpegIdct1x1);
        method = 0; // JDCT_ISLOW
        break;
      case 2:
        methodPtr = _wrapIslow(jpegIdct2x2);
        method = 0;
        break;
      case 3:
        methodPtr = _wrapIslow(jpegIdct3x3);
        method = 0;
        break;
      case 4:
        methodPtr = _wrapIslow(jpegIdct4x4);
        method = 0;
        break;
      case 5:
        methodPtr = _wrapIslow(jpegIdct5x5);
        method = 0;
        break;
      case 6:
        methodPtr = _wrapIslow(jpegIdct6x6);
        method = 0;
        break;
      case 7:
        methodPtr = _wrapIslow(jpegIdct7x7);
        method = 0;
        break;
      case dctSize:
        switch (cinfo.dctMethod) {
          case JDctMethod.islow:
            // Per-precision specializations keep the descale shifts
            // compile-time constant (C compiles jidctint.c per precision).
            methodPtr = _wrapIslow(
              cinfo.dataPrecision == 8 ? jpegIdctIslow : jpegIdctIslow12,
            );
            method = 0; // JDCT_ISLOW
            break;
          case JDctMethod.ifast:
            methodPtr = _wrapIfast(jpegIdctIfast);
            method = 1; // JDCT_IFAST
            break;
          case JDctMethod.floatDct:
            methodPtr = _wrapFloat(jpegIdctFloat);
            method = 2; // JDCT_FLOAT
            break;
        }
        break;
      case 9:
        methodPtr = _wrapIslow(jpegIdct9x9);
        method = 0;
        break;
      case 10:
        methodPtr = _wrapIslow(jpegIdct10x10);
        method = 0;
        break;
      case 11:
        methodPtr = _wrapIslow(jpegIdct11x11);
        method = 0;
        break;
      case 12:
        methodPtr = _wrapIslow(jpegIdct12x12);
        method = 0;
        break;
      case 13:
        methodPtr = _wrapIslow(jpegIdct13x13);
        method = 0;
        break;
      case 14:
        methodPtr = _wrapIslow(jpegIdct14x14);
        method = 0;
        break;
      case 15:
        methodPtr = _wrapIslow(jpegIdct15x15);
        method = 0;
        break;
      case 16:
        methodPtr = _wrapIslow(jpegIdct16x16);
        method = 0;
        break;
      default:
        errexit1(cinfo, JMessageCode.jerrBadDctsize, compptr.dctHScaledSize);
    }

    idct.inverseDct[ci] = methodPtr;

    // Create multiplier table from quant table.
    // Skip if the component is uninteresting or if we already built the table.
    if (!compptr.componentNeeded || idct.curMethod[ci] == method) continue;

    // Link the quantization table to the component if not already done.
    if (compptr.quantTable == null) {
      compptr.quantTable = cinfo.quantTblPtrs[compptr.quantTblNo];
    }
    final qtbl = compptr.quantTable;
    if (qtbl == null) continue; // happens if no data yet for component

    idct.curMethod[ci] = method;

    // Shadow recovery (C jidctint.c:168-174 et al.): when decoding an
    // 8-bit lossy JPEG at dataPrecision 12, C multiplies every dequantized
    // coefficient by scaling_factor = 16 inside the IDCT's DEQUANTIZE.
    // Pre-multiplying the multiplier table by 16 here is algebraically
    // identical for islow/red (coef*quantval*SF; integer multiply is
    // associative) and float (scaling a double by a power of two is
    // exact).  The ifast table cannot carry the x16 (it can overflow
    // Int32List for 16-bit DQT entries); its x16 is folded into the
    // kernel's dequant descale instead (see bindIdctPrecision).
    final int scalingFactor =
        (cinfo.master!.jpegDataPrecision == 8 && cinfo.dataPrecision == 12)
        ? 16
        : 1;

    switch (method) {
      case 0: // JDCT_ISLOW
        final mtx = compptr.dctTable as MultiplierTable;
        for (int i = 0; i < dctSize2; i++) {
          mtx.islowArray[i] = qtbl.quantval[i] * scalingFactor;
        }
        break;

      case 1: // JDCT_IFAST
        final mtx = compptr.dctTable as MultiplierTable;
        // IFAST_SCALE_BITS is 2 at 8-bit precision and 13 at 12-bit
        // precision (jdct.h:74-81); the kernel descales the dequantized
        // product by IFAST_SCALE_BITS - PASS1_BITS (0 / 12).
        // No scalingFactor here: quantval*aanscales*16 can overflow the
        // Int32List table for 16-bit DQT entries, so shadow recovery is
        // folded into the kernel's dequant shift instead (see
        // bindIdctPrecision).
        final int scaleBits = cinfo.dataPrecision == 8
            ? ifastScaleBits
            : ifastScaleBits12;
        for (int i = 0; i < dctSize2; i++) {
          // DESCALE(MULTIPLY16V16(qtbl->quantval[i], aanscales[i]),
          //         CONST_BITS - IFAST_SCALE_BITS)
          final product = qtbl.quantval[i] * _aanscales[i];
          mtx.ifastArray[i] =
              (product + (1 << (_constBits - scaleBits - 1))) >>
              (_constBits - scaleBits);
        }
        break;

      case 2: // JDCT_FLOAT
        final mtx = compptr.dctTable as MultiplierTable;
        int i = 0;
        for (int row = 0; row < dctSize; row++) {
          for (int col = 0; col < dctSize; col++) {
            mtx.floatArray[i] =
                qtbl.quantval[i].toDouble() *
                _aanscalefactor[row] *
                _aanscalefactor[col] *
                scalingFactor;
            i++;
          }
        }
        break;
    }
  }
}

// ============================================================
// jinit_inverse_dct
// ============================================================

/// Initialize IDCT manager.
void jinitInverseDct(JpegDecompress cinfo) {
  if (cinfo.dataPrecision != 8 && cinfo.dataPrecision != 12) {
    errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }

  final idct = MyIdctController();
  cinfo.idct = idct;
  idct.startPass = _startPass;

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    // Allocate and pre-zero a multiplier table for each component
    compptr.dctTable = MultiplierTable();
    // Mark multiplier table not yet set up for any method
    idct.curMethod[ci] = -1;
  }
}
