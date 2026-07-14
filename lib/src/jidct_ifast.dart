/*
 * jidct_ifast.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1998, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015, 2022, 2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains a fast, not so accurate integer implementation of the
 * inverse DCT (Discrete Cosine Transform).  In the IJG code, this routine
 * must also perform dequantization of the input coefficients.
 *
 * A 2-D IDCT can be done by 1-D IDCT on each column followed by 1-D IDCT
 * on each row (or vice versa, but it's more convenient to emit a row at
 * a time).  Direct algorithms are also available, but they are much more
 * complex and seem not to be any faster when reduced to code.
 *
 * This implementation is based on Arai, Agui, and Nakajima's algorithm for
 * scaled DCT.  Their original paper (Trans. IEICE E-71(11):1095) is in
 * Japanese, but the algorithm is described in the Pennebaker & Mitchell
 * JPEG textbook (see REFERENCES section in file README.ijg).  The following
 * code is based directly on figure 4-8 in P&M.
 * While an 8-point DCT cannot be done in less than 11 multiplies, it is
 * possible to arrange the computation so that many of the multiplies are
 * simple scalings of the final outputs.  These multiplies can then be
 * folded into the multiplications or divisions by the JPEG quantization
 * table entries.  The AA&N method leaves only 5 multiplies and 29 adds
 * to be done in the DCT itself.
 * The primary disadvantage of this method is that with fixed-point math,
 * accuracy is lost due to imprecise representation of the scaled
 * quantization values.  The smaller the quantization table entry, the less
 * precise the scaled value, so this implementation does worse with high-
 * quality-setting files than with low-quality ones.
 */

import 'dart:typed_data';

import 'jdct.dart';

// ============================================================
// Scaling constants
// ============================================================

const int _constBits = 8;
// PASS1_BITS is per-precision (2 at 8-bit, 1 at 12-bit; jidctfst.c:79-85)
// and is bound per kernel invocation via jdct.currentPass1Bits.

// ============================================================
// Pre-calculated constants for CONST_BITS == 8
// ============================================================

const int _fix1_082392200 = 277; // FIX(1.082392200)
const int _fix1_414213562 = 362; // FIX(1.414213562)
const int _fix1_847759065 = 473; // FIX(1.847759065)
const int _fix2_613125930 = 669; // FIX(2.613125930)

/// Multiply a DCTELEM variable by a constant, and immediately descale.
/// We omit the addition in a descaling shift (inaccurate rounding).
int _multiply(int var_, int const_) {
  return (var_ * const_) >> _constBits;
}

/// Descale without rounding (for IDESCALE).
int _idescale(int x, int n) {
  return x >> n;
}

/// Dequantize a coefficient by multiplying it by the multiplier-table entry.
/// At 8-bit precision [shift] is 0 (C: plain multiply).  At 12-bit precision
/// the multiplier table is scaled by IFAST_SCALE_BITS = 13 while pass 1 wants
/// only PASS1_BITS = 1 bit of up-scaling, so C descales by
/// IFAST_SCALE_BITS - PASS1_BITS = 12 with an unrounded arithmetic shift
/// (jidctfst.c DESCALE without USE_ACCURATE_ROUNDING).
int _dequantize(int coef, int quantval, int shift) {
  return (coef * quantval) >> shift;
}

/// Perform dequantization and inverse DCT on one block of coefficients.
///
/// [coefBlock] is the input coefficient block (List<int> of length 64).
/// [quantTable] is the dequantization table (List<int> of length 64).
/// [outputBuf] is the output sample array (List<List<int>>).
/// [outputCol] is the starting column offset in the output array.
void jpegIdctIfast(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp0, tmp1, tmp2, tmp3, tmp4, tmp5, tmp6, tmp7;
  int tmp10, tmp11, tmp12, tmp13;
  int z5, z10, z11, z12, z13;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace1;

  // Per-precision parameters (bound by the jddctmgr wrapper via
  // bindIdctPrecision before each invocation).
  final int pass1Bits = currentPass1Bits;
  final int dqShift = currentIfastDequantShift;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    /* Due to quantization, we will usually find that many of the input
     * coefficients are zero, especially the AC terms.  We can exploit this
     * by short-circuiting the IDCT calculation for any column in which all
     * the AC terms are zero.
     */

    if (coefBlock[ctr + dctSize * 1] == 0 &&
        coefBlock[ctr + dctSize * 2] == 0 &&
        coefBlock[ctr + dctSize * 3] == 0 &&
        coefBlock[ctr + dctSize * 4] == 0 &&
        coefBlock[ctr + dctSize * 5] == 0 &&
        coefBlock[ctr + dctSize * 6] == 0 &&
        coefBlock[ctr + dctSize * 7] == 0) {
      /* AC terms all zero */
      int dcval = _dequantize(
        coefBlock[ctr + dctSize * 0],
        quantTable[ctr + dctSize * 0],
        dqShift,
      );

      workspace[ctr + dctSize * 0] = dcval;
      workspace[ctr + dctSize * 1] = dcval;
      workspace[ctr + dctSize * 2] = dcval;
      workspace[ctr + dctSize * 3] = dcval;
      workspace[ctr + dctSize * 4] = dcval;
      workspace[ctr + dctSize * 5] = dcval;
      workspace[ctr + dctSize * 6] = dcval;
      workspace[ctr + dctSize * 7] = dcval;
      continue;
    }

    /* Even part */

    tmp0 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
      dqShift,
    );
    tmp1 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
      dqShift,
    );
    tmp2 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
      dqShift,
    );
    tmp3 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
      dqShift,
    );

    tmp10 = tmp0 + tmp2; /* phase 3 */
    tmp11 = tmp0 - tmp2;

    tmp13 = tmp1 + tmp3; /* phases 5-3 */
    tmp12 = _multiply(tmp1 - tmp3, _fix1_414213562) - tmp13; /* 2*c4 */

    tmp0 = tmp10 + tmp13; /* phase 2 */
    tmp3 = tmp10 - tmp13;
    tmp1 = tmp11 + tmp12;
    tmp2 = tmp11 - tmp12;

    /* Odd part */

    tmp4 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
      dqShift,
    );
    tmp5 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
      dqShift,
    );
    tmp6 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
      dqShift,
    );
    tmp7 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
      dqShift,
    );

    z13 = tmp6 + tmp5; /* phase 6 */
    z10 = tmp6 - tmp5;
    z11 = tmp4 + tmp7;
    z12 = tmp4 - tmp7;

    tmp7 = z11 + z13; /* phase 5 */
    tmp11 = _multiply(z11 - z13, _fix1_414213562); /* 2*c4 */

    z5 = _multiply(z10 + z12, _fix1_847759065); /* 2*c2 */
    tmp10 = _multiply(z12, _fix1_082392200) - z5; /* 2*(c2-c6) */
    tmp12 = _multiply(z10, -_fix2_613125930) + z5; /* -2*(c2+c6) */

    tmp6 = tmp12 - tmp7; /* phase 2 */
    tmp5 = tmp11 - tmp6;
    tmp4 = tmp10 + tmp5;

    workspace[ctr + dctSize * 0] = (tmp0 + tmp7);
    workspace[ctr + dctSize * 7] = (tmp0 - tmp7);
    workspace[ctr + dctSize * 1] = (tmp1 + tmp6);
    workspace[ctr + dctSize * 6] = (tmp1 - tmp6);
    workspace[ctr + dctSize * 2] = (tmp2 + tmp5);
    workspace[ctr + dctSize * 5] = (tmp2 - tmp5);
    workspace[ctr + dctSize * 4] = (tmp3 + tmp4);
    workspace[ctr + dctSize * 3] = (tmp3 - tmp4);
  }

  /* Pass 2: process rows from work array, store into output array. */
  /* Note that we must descale the results by a factor of 8 == 2**3, */
  /* and also undo the PASS1_BITS scaling. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    final int wsBase = ctr * dctSize;
    final List<int> outptr = outputBuf[ctr];

    /* Rows of zeroes can be exploited in the same way as we did with columns. */

    if (workspace[wsBase + 1] == 0 &&
        workspace[wsBase + 2] == 0 &&
        workspace[wsBase + 3] == 0 &&
        workspace[wsBase + 4] == 0 &&
        workspace[wsBase + 5] == 0 &&
        workspace[wsBase + 6] == 0 &&
        workspace[wsBase + 7] == 0) {
      /* AC terms all zero */
      int dcval = rangeLimitP(
        rl,
        rmask,
        _idescale(workspace[wsBase + 0], pass1Bits + 3),
      );

      outptr[outputCol + 0] = dcval;
      outptr[outputCol + 1] = dcval;
      outptr[outputCol + 2] = dcval;
      outptr[outputCol + 3] = dcval;
      outptr[outputCol + 4] = dcval;
      outptr[outputCol + 5] = dcval;
      outptr[outputCol + 6] = dcval;
      outptr[outputCol + 7] = dcval;
      continue;
    }

    /* Even part */

    tmp10 = workspace[wsBase + 0] + workspace[wsBase + 4];
    tmp11 = workspace[wsBase + 0] - workspace[wsBase + 4];

    tmp13 = workspace[wsBase + 2] + workspace[wsBase + 6];
    tmp12 =
        _multiply(
          workspace[wsBase + 2] - workspace[wsBase + 6],
          _fix1_414213562,
        ) -
        tmp13;

    tmp0 = tmp10 + tmp13;
    tmp3 = tmp10 - tmp13;
    tmp1 = tmp11 + tmp12;
    tmp2 = tmp11 - tmp12;

    /* Odd part */

    z13 = workspace[wsBase + 5] + workspace[wsBase + 3];
    z10 = workspace[wsBase + 5] - workspace[wsBase + 3];
    z11 = workspace[wsBase + 1] + workspace[wsBase + 7];
    z12 = workspace[wsBase + 1] - workspace[wsBase + 7];

    tmp7 = z11 + z13; /* phase 5 */
    tmp11 = _multiply(z11 - z13, _fix1_414213562); /* 2*c4 */

    z5 = _multiply(z10 + z12, _fix1_847759065); /* 2*c2 */
    tmp10 = _multiply(z12, _fix1_082392200) - z5; /* 2*(c2-c6) */
    tmp12 = _multiply(z10, -_fix2_613125930) + z5; /* -2*(c2+c6) */

    tmp6 = tmp12 - tmp7; /* phase 2 */
    tmp5 = tmp11 - tmp6;
    tmp4 = tmp10 + tmp5;

    /* Final output stage: scale down by a factor of 8 and range-limit */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      _idescale(tmp0 + tmp7, pass1Bits + 3),
    );
    outptr[outputCol + 7] = rangeLimitP(
      rl,
      rmask,
      _idescale(tmp0 - tmp7, pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      _idescale(tmp1 + tmp6, pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      _idescale(tmp1 - tmp6, pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      _idescale(tmp2 + tmp5, pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      _idescale(tmp2 - tmp5, pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      _idescale(tmp3 + tmp4, pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      _idescale(tmp3 - tmp4, pass1Bits + 3),
    );
  }
}

// Module-level IDCT work arrays (see notes at each use site).
final Int32List _workspace1 = Int32List(dctSize2);
