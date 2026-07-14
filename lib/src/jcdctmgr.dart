/*
 * jcdctmgr.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 1999-2006, MIYASAKA Masaru.
 * Copyright 2009 Pierre Ossman <ossman@cendio.se> for Cendio AB
 * Copyright (C) 2011, 2014-2015, 2022, 2024-2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains the forward-DCT management logic.
 * This code selects a particular DCT implementation to be used,
 * and it performs related housekeeping chores including coefficient
 * quantization.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jfdct_islow.dart';
import 'jfdct_ifast.dart';
import 'jfdct_float.dart';

// ============================================================
// Method pointer types
// ============================================================

typedef _ForwardDctMethodPtr = void Function(List<int> data);
typedef _ForwardDctFloatMethodPtr = void Function(List<double> data);
typedef _ConvsampMethodPtr =
    void Function(JSampArray sampleData, int startCol, List<int> workspace);
typedef _QuantizeMethodPtr =
    void Function(List<int> coefBlock, List<int> divisors, List<int> workspace);
typedef _FloatConvsampMethodPtr =
    void Function(JSampArray sampleData, int startCol, List<double> workspace);
typedef _FloatQuantizeMethodPtr =
    void Function(
      List<int> coefBlock,
      List<double> divisors,
      List<double> workspace,
    );

// ============================================================
// Private subobject for this module
// ============================================================

class _MyFdctController extends JpegForwardDct {
  /// Pointer to the DCT routine actually in use
  _ForwardDctMethodPtr? dct;
  _ConvsampMethodPtr? convsamp;
  _QuantizeMethodPtr? quantize;

  /// The actual post-DCT divisors --- not identical to the quant table
  /// entries, because of scaling (especially for an unnormalized DCT).
  /// Each table is given in normal array order.
  List<List<int>?> divisors = List<List<int>?>.filled(numQuantTbls, null);

  /// Work area for FDCT subroutine
  List<int>? workspace;

  /// Same as above for the floating-point case.
  _ForwardDctFloatMethodPtr? floatDct;
  _FloatConvsampMethodPtr? floatConvsamp;
  _FloatQuantizeMethodPtr? floatQuantize;
  List<List<double>?> floatDivisors = List<List<double>?>.filled(
    numQuantTbls,
    null,
  );
  List<double>? floatWorkspace;
}

_MyFdctController _getFdct(JpegCompress cinfo) =>
    cinfo.fdct as _MyFdctController;

// ============================================================
// Find the highest bit in an integer through binary search.
// ============================================================

int _flss(int val) {
  int bit = 16;

  if (val == 0) return 0;

  if ((val & 0xff00) == 0) {
    bit -= 8;
    val <<= 8;
  }
  if ((val & 0xf000) == 0) {
    bit -= 4;
    val <<= 4;
  }
  if ((val & 0xc000) == 0) {
    bit -= 2;
    val <<= 2;
  }
  if ((val & 0x8000) == 0) {
    bit -= 1;
    val <<= 1;
  }

  return bit;
}

// ============================================================
// Compute values to do a division using reciprocal.
// ============================================================

/// Compute reciprocal division values.
/// Returns 0 if the divisor fits in 16 bits, 1 if it requires 32 bits.
int _computeReciprocal(int divisor, List<int> dtbl, int offset) {
  if (divisor <= 1) {
    // divisor == 1 means unquantized, so these reciprocal/correction/shift
    // values will cause the C quantization algorithm to act like the
    // identity function.
    dtbl[offset + dctSize2 * 0] = 1; // reciprocal
    dtbl[offset + dctSize2 * 1] = 0; // correction
    dtbl[offset + dctSize2 * 2] = 1; // scale
    dtbl[offset + dctSize2 * 3] = -32; // shift (sizeof(DCTELEM) * 8)
    return 0;
  }

  int b = _flss(divisor) - 1;
  int r = 32 + b; // sizeof(DCTELEM) * 8 + b

  int fq = (1 << r) ~/ divisor;
  int fr = (1 << r) % divisor;

  int c = divisor ~/ 2; // for rounding

  if (fr == 0) {
    // divisor is power of two
    // fq will be one bit too large to fit in DCTELEM, so adjust
    fq >>= 1;
    r--;
  } else if (fr <= (divisor ~/ 2)) {
    // fractional part is < 0.5
    c++;
  } else {
    // fractional part is > 0.5
    fq++;
  }

  dtbl[offset + dctSize2 * 0] = fq; // reciprocal
  dtbl[offset + dctSize2 * 1] = c; // correction + roundfactor
  dtbl[offset + dctSize2 * 2] = 1; // scale (no SIMD)
  dtbl[offset + dctSize2 * 3] = r - 32; // shift

  if (r <= 16) return 0;
  return 1;
}

// ============================================================
// convsamp — load data into workspace, applying unsigned->signed conversion
// ============================================================

void _convsamp(JSampArray sampleData, int startCol, List<int> workspace) {
  final Int32List ws = workspace as Int32List;
  int wp = 0; // workspace pointer
  for (int elemr = 0; elemr < dctSize; elemr++) {
    final Uint16List elemptr = sampleData[elemr] as Uint16List;
    for (int elemc = 0; elemc < dctSize; elemc++) {
      ws[wp++] = elemptr[startCol + elemc] - centerJsample;
    }
  }
}

/// Runtime-center variant of [_convsamp] for precisions other than 8.
/// C subtracts _CENTERJSAMPLE, which is 2048 in the 12-bit build; the
/// center is threaded as a parameter (captured once in a closure by
/// jinitForwardDct) so the hot loop reads only locals.
void _convsampN(
  JSampArray sampleData,
  int startCol,
  List<int> workspace,
  int center,
) {
  final Int32List ws = workspace as Int32List;
  int wp = 0; // workspace pointer
  for (int elemr = 0; elemr < dctSize; elemr++) {
    final Uint16List elemptr = sampleData[elemr] as Uint16List;
    for (int elemc = 0; elemc < dctSize; elemc++) {
      ws[wp++] = elemptr[startCol + elemc] - center;
    }
  }
}

// ============================================================
// quantize — quantize/descale the coefficients
// ============================================================

void _quantize(List<int> coefBlock, List<int> divisors, List<int> workspace) {
  // Int64List divisors: the reciprocal entries reach 2^32 (32-bit DCTELEM
  // variant of compute_reciprocal), which does not fit a signed 32-bit lane.
  final Int16List out = coefBlock as Int16List;
  final Int64List div = divisors as Int64List;
  final Int32List ws = workspace as Int32List;
  for (int i = 0; i < dctSize2; i++) {
    int temp = ws[i];
    final int recip = div[i + dctSize2 * 0];
    final int corr = div[i + dctSize2 * 1];
    final int shift = div[i + dctSize2 * 3];

    if (temp < 0) {
      temp = -temp;
      int product = (temp + corr) * recip;
      product >>= shift + 32;
      temp = product;
      temp = -temp;
    } else {
      int product = (temp + corr) * recip;
      product >>= shift + 32;
      temp = product;
    }
    out[i] = temp;
  }
}

/// Quantize/descale the coefficients by plain rounded division.
///
/// C compiles the reciprocal machinery only at 8-bit; the 12-bit build
/// stores plain divisors and uses this #else branch of quantize()
/// (jcdctmgr.c:449-483): force the dividend positive, add qval >> 1 for
/// rounding, and DIVIDE_BY with the a < b fast-zero test (FAST_DIVIDE is
/// off by default).
void _quantize12(List<int> coefBlock, List<int> divisors, List<int> workspace) {
  final Int16List out = coefBlock as Int16List;
  final Int64List div = divisors as Int64List;
  final Int32List ws = workspace as Int32List;
  for (int i = 0; i < dctSize2; i++) {
    final int qval = div[i];
    int temp = ws[i];

    if (temp < 0) {
      temp = -temp;
      temp += qval >> 1; // for rounding
      if (temp >= qval) {
        temp ~/= qval;
      } else {
        temp = 0;
      }
      temp = -temp;
    } else {
      temp += qval >> 1; // for rounding
      if (temp >= qval) {
        temp ~/= qval;
      } else {
        temp = 0;
      }
    }
    out[i] = temp;
  }
}

// ============================================================
// Float versions
// ============================================================

void _convsampFloat(
  JSampArray sampleData,
  int startCol,
  List<double> workspace,
) {
  int wp = 0;
  for (int elemr = 0; elemr < dctSize; elemr++) {
    final elemptr = sampleData[elemr];
    for (int elemc = 0; elemc < dctSize; elemc++) {
      workspace[wp++] = (elemptr[startCol + elemc] - centerJsample).toDouble();
    }
  }
}

/// Runtime-center variant of [_convsampFloat] (see [_convsampN]).
void _convsampFloatN(
  JSampArray sampleData,
  int startCol,
  List<double> workspace,
  int center,
) {
  int wp = 0;
  for (int elemr = 0; elemr < dctSize; elemr++) {
    final elemptr = sampleData[elemr];
    for (int elemc = 0; elemc < dctSize; elemc++) {
      workspace[wp++] = (elemptr[startCol + elemc] - center).toDouble();
    }
  }
}

void _quantizeFloat(
  List<int> coefBlock,
  List<double> divisors,
  List<double> workspace,
) {
  for (int i = 0; i < dctSize2; i++) {
    double temp = workspace[i] * divisors[i];
    // Round to nearest integer
    coefBlock[i] = (temp + 16384.5).toInt() - 16384;
  }
}

// ============================================================
// forward_DCT — integer version
// ============================================================

/// Perform forward DCT on one or more blocks of a component.
/// This version is used for integer DCT implementations.
void _forwardDct(
  JpegCompress cinfo,
  JpegComponentInfo compptr,
  JSampArray sampleData,
  JBlockRow coefBlocks,
  int startRow,
  int startCol,
  int numBlocks,
) {
  final fdct = _getFdct(cinfo);
  final divisors = fdct.divisors[compptr.quantTblNo]!;
  final workspace = fdct.workspace!;

  final doDct = fdct.dct!;
  final doConvsamp = fdct.convsamp!;
  final doQuantize = fdct.quantize!;

  // Fold in the vertical offset once (C: sample_data += start_row).
  // sublist copies the list of row references; the rows are shared.
  final rows = startRow > 0 ? sampleData.sublist(startRow) : sampleData;

  for (int bi = 0; bi < numBlocks; bi++, startCol += dctSize) {
    // Load data into workspace, applying unsigned->signed conversion
    doConvsamp(rows, startCol, workspace);

    // Perform the DCT
    doDct(workspace);

    // Quantize/descale the coefficients, and store into coef_blocks[]
    doQuantize(coefBlocks[bi], divisors, workspace);
  }
}

// ============================================================
// forward_DCT_float — floating-point version
// ============================================================

/// Perform forward DCT on one or more blocks of a component.
/// This version is used for floating-point DCT implementations.
void _forwardDctFloat(
  JpegCompress cinfo,
  JpegComponentInfo compptr,
  JSampArray sampleData,
  JBlockRow coefBlocks,
  int startRow,
  int startCol,
  int numBlocks,
) {
  final fdct = _getFdct(cinfo);
  final divisors = fdct.floatDivisors[compptr.quantTblNo]!;
  final workspace = fdct.floatWorkspace!;

  final doDct = fdct.floatDct!;
  final doConvsamp = fdct.floatConvsamp!;
  final doQuantize = fdct.floatQuantize!;

  // Fold in the vertical offset once (C: sample_data += start_row).
  final rows = startRow > 0 ? sampleData.sublist(startRow) : sampleData;

  for (int bi = 0; bi < numBlocks; bi++, startCol += dctSize) {
    // Load data into workspace, applying unsigned->signed conversion
    doConvsamp(rows, startCol, workspace);

    // Perform the DCT
    doDct(workspace);

    // Quantize/descale the coefficients, and store into coef_blocks[]
    doQuantize(coefBlocks[bi], divisors, workspace);
  }
}

// ============================================================
// start_pass_fdctmgr — initialize for a processing pass
// ============================================================

/// Initialize for a processing pass.
/// Verify that all referenced Q-tables are present, and set up
/// the divisor table for each one.
void _startPassFdctmgr(JpegCompress cinfo) {
  final fdct = _getFdct(cinfo);

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    int qtblno = compptr.quantTblNo;
    // Make sure specified quantization table is present
    if (qtblno < 0 ||
        qtblno >= numQuantTbls ||
        cinfo.quantTblPtrs[qtblno] == null) {
      errexit1(cinfo, JMessageCode.jerrNoQuantTable, qtblno);
    }
    final qtbl = cinfo.quantTblPtrs[qtblno]!;

    // Compute divisors for this quant table
    switch (cinfo.dctMethod) {
      case JDctMethod.islow:
        // For LL&M IDCT method, divisors are equal to raw quantization
        // coefficients multiplied by 8 (to counteract scaling).
        if (fdct.divisors[qtblno] == null) {
          fdct.divisors[qtblno] = Int64List(dctSize2 * 4);
        }
        final dtbl = fdct.divisors[qtblno]!;
        if (cinfo.dataPrecision == 8) {
          for (int i = 0; i < dctSize2; i++) {
            _computeReciprocal(qtbl.quantval[i] << 3, dtbl, i);
          }
          // Ensure quantize method is set
          if (fdct.quantize != _quantize) {
            fdct.quantize = _quantize;
          }
        } else {
          // C compiles compute_reciprocal only at 8-bit; the 12-bit build
          // stores the plain divisors (jcdctmgr.c: dtbl[i] =
          // quantval[i] << 3) and quantizes by rounded division.
          for (int i = 0; i < dctSize2; i++) {
            dtbl[i] = qtbl.quantval[i] << 3;
          }
          if (fdct.quantize != _quantize12) {
            fdct.quantize = _quantize12;
          }
        }
        break;

      case JDctMethod.ifast:
        // For AA&N IDCT method, divisors are equal to quantization
        // coefficients scaled by scalefactor[row]*scalefactor[col], where
        //   scalefactor[0] = 1
        //   scalefactor[k] = cos(k*PI/16) * sqrt(2)    for k=1..7
        // We apply a further scale factor of 8.
        const int constBits = 14;
        const List<int> aanscales = [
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
        if (fdct.divisors[qtblno] == null) {
          fdct.divisors[qtblno] = Int64List(dctSize2 * 4);
        }
        final dtbl = fdct.divisors[qtblno]!;
        if (cinfo.dataPrecision == 8) {
          for (int i = 0; i < dctSize2; i++) {
            int scaled = (qtbl.quantval[i] * aanscales[i]);
            // DESCALE(scaled, CONST_BITS - 3)
            int descaled = (scaled + (1 << (constBits - 4))) >> (constBits - 3);
            _computeReciprocal(descaled, dtbl, i);
          }
          if (fdct.quantize != _quantize) {
            fdct.quantize = _quantize;
          }
        } else {
          // 12-bit: store the plain scaled divisors (jcdctmgr.c: dtbl[i] =
          // DESCALE(quantval[i] * aanscales[i], CONST_BITS - 3)) and
          // quantize by rounded division.
          for (int i = 0; i < dctSize2; i++) {
            int scaled = (qtbl.quantval[i] * aanscales[i]);
            // DESCALE(scaled, CONST_BITS - 3)
            dtbl[i] = (scaled + (1 << (constBits - 4))) >> (constBits - 3);
          }
          if (fdct.quantize != _quantize12) {
            fdct.quantize = _quantize12;
          }
        }
        break;

      case JDctMethod.floatDct:
        // For float AA&N IDCT method, divisors are equal to quantization
        // coefficients scaled by scalefactor[row]*scalefactor[col], where
        //   scalefactor[0] = 1
        //   scalefactor[k] = cos(k*PI/16) * sqrt(2)    for k=1..7
        // We apply a further scale factor of 8.
        // What's actually stored is 1/divisor so that the inner loop can
        // use a multiplication rather than a division.
        const List<double> aanscalefactor = [
          1.0,
          1.387039845,
          1.306562965,
          1.175875602,
          1.0,
          0.785694958,
          0.541196100,
          0.275899379,
        ];
        if (fdct.floatDivisors[qtblno] == null) {
          fdct.floatDivisors[qtblno] = List<double>.filled(dctSize2, 0.0);
        }
        final fdtbl = fdct.floatDivisors[qtblno]!;
        int i = 0;
        for (int row = 0; row < dctSize; row++) {
          for (int col = 0; col < dctSize; col++) {
            fdtbl[i] =
                1.0 /
                ((qtbl.quantval[i] *
                    aanscalefactor[row] *
                    aanscalefactor[col] *
                    8.0));
            i++;
          }
        }
        break;
    }
  }
}

// ============================================================
// Initialize FDCT manager.
// ============================================================

void jinitForwardDct(JpegCompress cinfo) {
  final fdct = _MyFdctController();
  cinfo.fdct = fdct;
  fdct.startPass = _startPassFdctmgr;

  // Single-pipeline equivalent of C's per-precision module compile: the
  // 8-bit path keeps the const-center/const-shift hot loops; other
  // precisions get the runtime-parameterized kernels.
  final bool is8Bit = cinfo.dataPrecision == 8;
  final int center = 1 << (cinfo.dataPrecision - 1); // _CENTERJSAMPLE

  // First determine the DCT...
  switch (cinfo.dctMethod) {
    case JDctMethod.islow:
      fdct.forwardDct = _forwardDct;
      // jfdctint.c uses PASS1_BITS 2 at 8-bit, 1 otherwise.
      fdct.dct = is8Bit ? jpegFdctIslow : jpegFdctIslow12;
      break;
    case JDctMethod.ifast:
      // jfdctfst.c has no precision-dependent constants.
      fdct.forwardDct = _forwardDct;
      fdct.dct = jpegFdctIfast;
      break;
    case JDctMethod.floatDct:
      fdct.forwardDct = _forwardDctFloat;
      fdct.floatDct = (List<double> data) {
        jpegFdctFloat(data);
      };
      break;
  }

  // ...then the supporting stages.
  switch (cinfo.dctMethod) {
    case JDctMethod.islow:
    case JDctMethod.ifast:
      if (is8Bit) {
        fdct.convsamp = _convsamp;
        fdct.quantize = _quantize;
      } else {
        fdct.convsamp =
            (JSampArray sampleData, int startCol, List<int> workspace) =>
                _convsampN(sampleData, startCol, workspace, center);
        fdct.quantize = _quantize12;
      }
      break;
    case JDctMethod.floatDct:
      if (is8Bit) {
        fdct.floatConvsamp = _convsampFloat;
      } else {
        fdct.floatConvsamp =
            (JSampArray sampleData, int startCol, List<double> workspace) =>
                _convsampFloatN(sampleData, startCol, workspace, center);
      }
      fdct.floatQuantize = _quantizeFloat;
      break;
  }

  // Allocate workspace memory
  if (cinfo.dctMethod == JDctMethod.floatDct) {
    fdct.floatWorkspace = List<double>.filled(dctSize2, 0.0);
  } else {
    fdct.workspace = Int32List(dctSize2);
  }

  // Mark divisor tables unallocated
  for (int i = 0; i < numQuantTbls; i++) {
    fdct.divisors[i] = null;
    fdct.floatDivisors[i] = null;
  }
}
