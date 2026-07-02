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
  16384, 22725, 21407, 19266, 16384, 12873, 8867, 4520,
  22725, 31521, 29692, 26722, 22725, 17855, 12299, 6270,
  21407, 29692, 27969, 25172, 21407, 16819, 11585, 5906,
  19266, 26722, 25172, 22654, 19266, 15137, 10426, 5315,
  16384, 22725, 21407, 19266, 16384, 12873, 8867, 4520,
  12873, 17855, 16819, 15137, 12873, 10114, 6967, 3552,
  8867, 12299, 11585, 10426, 8867, 6967, 4799, 2446,
  4520, 6270, 5906, 5315, 4520, 3552, 2446, 1247,
];

/// AAN scale factors for float IDCT.
const List<double> _aanscalefactor = [
  1.0, 1.387039845, 1.306562965, 1.175875602,
  1.0, 0.785694958, 0.541196100, 0.275899379,
];

// ============================================================
// IDCT dispatch type — matches the function pointer in JpegInverseDct
// ============================================================

typedef InverseDctMethod = void Function(
    JpegDecompress cinfo,
    JpegComponentInfo compptr,
    List<int> coefBlock,
    JSampArray outputBuf,
    int outputCol);

// ============================================================
// Adapter wrappers that bridge the existing IDCT function signatures
// (which take (coefBlock, quantTable, outputBuf, outputCol)) to the
// dispatch signature (which takes (cinfo, compptr, coefBlock, outputBuf, outputCol)).
// ============================================================

InverseDctMethod _wrapIslow(void Function(List<int>, List<int>, List<List<int>>, int) fn) {
  return (JpegDecompress cinfo, JpegComponentInfo compptr,
      List<int> coefBlock, JSampArray outputBuf, int outputCol) {
    final mtx = compptr.dctTable as MultiplierTable;
    fn(coefBlock, mtx.islowArray, outputBuf, outputCol);
  };
}

InverseDctMethod _wrapIfast(void Function(List<int>, List<int>, List<List<int>>, int) fn) {
  return (JpegDecompress cinfo, JpegComponentInfo compptr,
      List<int> coefBlock, JSampArray outputBuf, int outputCol) {
    final mtx = compptr.dctTable as MultiplierTable;
    fn(coefBlock, mtx.ifastArray, outputBuf, outputCol);
  };
}

InverseDctMethod _wrapFloat(void Function(List<int>, List<double>, List<List<int>>, int) fn) {
  return (JpegDecompress cinfo, JpegComponentInfo compptr,
      List<int> coefBlock, JSampArray outputBuf, int outputCol) {
    final mtx = compptr.dctTable as MultiplierTable;
    fn(coefBlock, mtx.floatArray, outputBuf, outputCol);
  };
}

// ============================================================
// start_pass — prepare for an output pass
// ============================================================

/// Prepare for an output pass: select proper IDCT routine for each
/// component and build a matching multiplier table.
void _startPass(JpegDecompress cinfo) {
  final err = cinfo.err as JpegErrorMgr;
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
            methodPtr = _wrapIslow(jpegIdctIslow);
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
        errexit1(err, JMessageCode.jerrBadDctsize, compptr.dctHScaledSize);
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

    switch (method) {
      case 0: // JDCT_ISLOW
        final mtx = compptr.dctTable as MultiplierTable;
        for (int i = 0; i < dctSize2; i++) {
          mtx.islowArray[i] = qtbl.quantval[i];
        }
        break;

      case 1: // JDCT_IFAST
        final mtx = compptr.dctTable as MultiplierTable;
        for (int i = 0; i < dctSize2; i++) {
          // DESCALE(MULTIPLY16V16(qtbl->quantval[i], aanscales[i]),
          //         CONST_BITS - IFAST_SCALE_BITS)
          final product = qtbl.quantval[i] * _aanscales[i];
          mtx.ifastArray[i] =
              (product + (1 << (_constBits - ifastScaleBits - 1))) >>
                  (_constBits - ifastScaleBits);
        }
        break;

      case 2: // JDCT_FLOAT
        final mtx = compptr.dctTable as MultiplierTable;
        int i = 0;
        for (int row = 0; row < dctSize; row++) {
          for (int col = 0; col < dctSize; col++) {
            mtx.floatArray[i] = qtbl.quantval[i].toDouble() *
                _aanscalefactor[row] *
                _aanscalefactor[col];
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
  final err = cinfo.err as JpegErrorMgr;

  if (cinfo.dataPrecision != 8) {
    errexit1(err, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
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