/*
 * jidct_islow.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1998, Thomas G. Lane.
 * Modification developed 2002-2018 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015, 2020, 2022, 2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains a slower but more accurate integer implementation of the
 * inverse DCT (Discrete Cosine Transform).  In the IJG code, this routine
 * must also perform dequantization of the input coefficients.
 *
 * A 2-D IDCT can be done by 1-D IDCT on each column followed by 1-D IDCT
 * on each row (or vice versa, but it's more convenient to emit a row at
 * a time).  Direct algorithms are also available, but they are much more
 * complex and seem not to be any faster when reduced to code.
 *
 * This implementation is based on an algorithm described in
 *   C. Loeffler, A. Ligtenberg and G. Moschytz, "Practical Fast 1-D DCT
 *   Algorithms with 11 Multiplications", Proc. Int'l. Conf. on Acoustics,
 *   Speech, and Signal Processing 1989 (ICASSP '89), pp. 988-991.
 * The primary algorithm described there uses 11 multiplies and 29 adds.
 * We use their alternate method with 12 multiplies and 32 adds.
 * The advantage of this method is that no data path contains more than one
 * multiplication; this allows a very simple and accurate implementation in
 * scaled fixed-point arithmetic, with a minimal number of shifts.
 */

import 'dart:typed_data';

import 'jdct.dart';

// ============================================================
// Scaling constants
// ============================================================

const int _constBits = 13;
// PASS1_BITS is per-precision (2 at 8-bit, 1 at 12-bit; jidctint.c:102-108)
// and is bound per kernel invocation via jdct.currentPass1Bits.

// ============================================================
// Pre-calculated constants for CONST_BITS == 13
// ============================================================

const int _fix0_298631336 = 2446; // FIX(0.298631336)
const int _fix0_390180644 = 3196; // FIX(0.390180644)
const int _fix0_541196100 = 4433; // FIX(0.541196100)
const int _fix0_765366865 = 6270; // FIX(0.765366865)
const int _fix0_899976223 = 7373; // FIX(0.899976223)
const int _fix1_175875602 = 9633; // FIX(1.175875602)
const int _fix1_501321110 = 12299; // FIX(1.501321110)
const int _fix1_847759065 = 15137; // FIX(1.847759065)
const int _fix1_961570560 = 16069; // FIX(1.961570560)
const int _fix2_053119869 = 16819; // FIX(2.053119869)
const int _fix2_562915447 = 20995; // FIX(2.562915447)
const int _fix3_072711026 = 25172; // FIX(3.072711026)

/// Perform dequantization and inverse DCT on one block of coefficients.
///
/// [coefBlock] is the input coefficient block (List<int> of length 64).
/// [quantTable] is the dequantization table (List<int> of length 64).
/// [outputBuf] is the output sample array (List<List<int>>).
/// [outputCol] is the starting column offset in the output array.
void jpegIdctIslow(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  int tmp0, tmp1, tmp2, tmp3;
  int tmp10, tmp11, tmp12, tmp13;
  int z1, z2, z3, z4, z5;

  // Monomorphize the hot loops: coefficient blocks are always Int16List
  // (jmemmgr), islow multiplier tables are Int32List (jddctmgr), and the
  // range-limit tables are Uint16List at both precisions.
  final Int16List coef = coefBlock as Int16List;
  final Int32List quant = quantTable as Int32List;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;

  // Compile-time descale constants (PASS1_BITS = 2, CONST_BITS = 13; the
  // 8-bit specialization keeps the hot path free of variable shifts, as
  // C does by compiling jidctint.c per precision).
  const int pass1Bits = 2;
  const int shift1 = 11; // CONST_BITS - PASS1_BITS (pass-1 descale)
  const int round1 = 1024;
  const int shiftD = 5; // PASS1_BITS + 3 (DC shortcut descale)
  const int roundD = 16;
  const int shiftF = 18; // CONST_BITS + PASS1_BITS + 3 (final descale)
  const int roundF = 131072;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace1;

  /* Pass 1: process columns from input, store into work array. */
  /* Note results are scaled up by sqrt(8) compared to a true IDCT; */
  /* furthermore, we scale the results by 2**PASS1_BITS. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    /* Due to quantization, we will usually find that many of the input
     * coefficients are zero, especially the AC terms.  We can exploit this
     * by short-circuiting the IDCT calculation for any column in which all
     * the AC terms are zero.  In that case each output is equal to the
     * DC coefficient (with scale factor as needed).
     */

    // Load the column's coefficients once; the zero test and the compute
    // path below share these locals instead of re-reading the block.
    final int c1 = coef[ctr + dctSize * 1];
    final int c2 = coef[ctr + dctSize * 2];
    final int c3 = coef[ctr + dctSize * 3];
    final int c4 = coef[ctr + dctSize * 4];
    final int c5 = coef[ctr + dctSize * 5];
    final int c6 = coef[ctr + dctSize * 6];
    final int c7 = coef[ctr + dctSize * 7];

    if (c1 == 0 &&
        c2 == 0 &&
        c3 == 0 &&
        c4 == 0 &&
        c5 == 0 &&
        c6 == 0 &&
        c7 == 0) {
      /* AC terms all zero */
      final int dcval =
          (coef[ctr + dctSize * 0] * quant[ctr + dctSize * 0]) << pass1Bits;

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

    /* Even part: reverse the even part of the forward DCT. */
    /* The rotator is sqrt(2)*c(-6). */

    z2 = c2 * quant[ctr + dctSize * 2];
    z3 = c6 * quant[ctr + dctSize * 6];

    z1 = (z2 + z3) * _fix0_541196100;
    tmp2 = z1 + z3 * (-_fix1_847759065);
    tmp3 = z1 + z2 * _fix0_765366865;

    z2 = coef[ctr + dctSize * 0] * quant[ctr + dctSize * 0];
    z3 = c4 * quant[ctr + dctSize * 4];

    tmp0 = (z2 + z3) << _constBits;
    tmp1 = (z2 - z3) << _constBits;

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    /* Odd part per figure 8; the matrix is unitary and hence its
     * transpose is its inverse.  i0..i3 are y7,y5,y3,y1 respectively.
     */

    tmp0 = c7 * quant[ctr + dctSize * 7];
    tmp1 = c5 * quant[ctr + dctSize * 5];
    tmp2 = c3 * quant[ctr + dctSize * 3];
    tmp3 = c1 * quant[ctr + dctSize * 1];

    z1 = tmp0 + tmp3;
    z2 = tmp1 + tmp2;
    z3 = tmp0 + tmp2;
    z4 = tmp1 + tmp3;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp0 = tmp0 * _fix0_298631336; /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp1 = tmp1 * _fix2_053119869; /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp2 = tmp2 * _fix3_072711026; /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp3 = tmp3 * _fix1_501321110; /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223); /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447); /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560); /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644); /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    tmp0 += z1 + z3;
    tmp1 += z2 + z4;
    tmp2 += z2 + z3;
    tmp3 += z1 + z4;

    /* Final output stage: inputs are tmp10..tmp13, tmp0..tmp3 */

    // descale(x, CONST_BITS - PASS1_BITS) inlined
    workspace[ctr + dctSize * 0] = (tmp10 + tmp3 + round1) >> shift1;
    workspace[ctr + dctSize * 7] = (tmp10 - tmp3 + round1) >> shift1;
    workspace[ctr + dctSize * 1] = (tmp11 + tmp2 + round1) >> shift1;
    workspace[ctr + dctSize * 6] = (tmp11 - tmp2 + round1) >> shift1;
    workspace[ctr + dctSize * 2] = (tmp12 + tmp1 + round1) >> shift1;
    workspace[ctr + dctSize * 5] = (tmp12 - tmp1 + round1) >> shift1;
    workspace[ctr + dctSize * 3] = (tmp13 + tmp0 + round1) >> shift1;
    workspace[ctr + dctSize * 4] = (tmp13 - tmp0 + round1) >> shift1;
  }

  /* Pass 2: process rows from work array, store into output array. */
  /* Note that we must descale the results by a factor of 8 == 2**3, */
  /* and also undo the PASS1_BITS scaling. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    final int wsBase = ctr * dctSize;
    final Uint16List outptr = outputBuf[ctr] as Uint16List;

    /* Rows of zeroes can be exploited in the same way as we did with columns. */

    // Load the row once; shared by the zero test and the compute path.
    final int w1 = workspace[wsBase + 1];
    final int w2 = workspace[wsBase + 2];
    final int w3 = workspace[wsBase + 3];
    final int w4 = workspace[wsBase + 4];
    final int w5 = workspace[wsBase + 5];
    final int w6 = workspace[wsBase + 6];
    final int w7 = workspace[wsBase + 7];

    if (w1 == 0 &&
        w2 == 0 &&
        w3 == 0 &&
        w4 == 0 &&
        w5 == 0 &&
        w6 == 0 &&
        w7 == 0) {
      /* AC terms all zero */
      // rangeLimit(descale(x, PASS1_BITS + 3)) inlined
      final int dcval =
          rl[((workspace[wsBase + 0] + roundD) >> shiftD) & rmask];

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

    /* Even part: reverse the even part of the forward DCT. */
    /* The rotator is sqrt(2)*c(-6). */

    z2 = w2;
    z3 = w6;

    z1 = (z2 + z3) * _fix0_541196100;
    tmp2 = z1 + z3 * (-_fix1_847759065);
    tmp3 = z1 + z2 * _fix0_765366865;

    final int w0 = workspace[wsBase + 0];
    tmp0 = (w0 + w4) << _constBits;
    tmp1 = (w0 - w4) << _constBits;

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    /* Odd part per figure 8; the matrix is unitary and hence its
     * transpose is its inverse.  i0..i3 are y7,y5,y3,y1 respectively.
     */

    tmp0 = w7;
    tmp1 = w5;
    tmp2 = w3;
    tmp3 = w1;

    z1 = tmp0 + tmp3;
    z2 = tmp1 + tmp2;
    z3 = tmp0 + tmp2;
    z4 = tmp1 + tmp3;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp0 = tmp0 * _fix0_298631336; /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp1 = tmp1 * _fix2_053119869; /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp2 = tmp2 * _fix3_072711026; /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp3 = tmp3 * _fix1_501321110; /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223); /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447); /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560); /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644); /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    tmp0 += z1 + z3;
    tmp1 += z2 + z4;
    tmp2 += z2 + z3;
    tmp3 += z1 + z4;

    /* Final output stage: inputs are tmp10..tmp13, tmp0..tmp3 */

    // rangeLimit(descale(x, CONST_BITS + PASS1_BITS + 3)) inlined:
    // ((x + round) >> shift) & RANGE_MASK, then the range-limit table.
    outptr[outputCol + 0] = rl[((tmp10 + tmp3 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 7] = rl[((tmp10 - tmp3 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 1] = rl[((tmp11 + tmp2 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 6] = rl[((tmp11 - tmp2 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 2] = rl[((tmp12 + tmp1 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 5] = rl[((tmp12 - tmp1 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 3] = rl[((tmp13 + tmp0 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 4] = rl[((tmp13 - tmp0 + roundF) >> shiftF) & rmask];
  }
}

/// 12-bit specialization of [jpegIdctIslow] (PASS1_BITS = 1, mirroring the
/// C wrapper compile of jidctint.c at BITS_IN_JSAMPLE=12).
///
/// [coefBlock] is the input coefficient block (List<int> of length 64).
/// [quantTable] is the dequantization table (List<int> of length 64).
/// [outputBuf] is the output sample array (List<List<int>>).
/// [outputCol] is the starting column offset in the output array.
void jpegIdctIslow12(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  int tmp0, tmp1, tmp2, tmp3;
  int tmp10, tmp11, tmp12, tmp13;
  int z1, z2, z3, z4, z5;

  // Monomorphize the hot loops: coefficient blocks are always Int16List
  // (jmemmgr), islow multiplier tables are Int32List (jddctmgr), and the
  // range-limit tables are Uint16List at both precisions.
  final Int16List coef = coefBlock as Int16List;
  final Int32List quant = quantTable as Int32List;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;

  // Compile-time descale constants (PASS1_BITS = 1, CONST_BITS = 13; the
  // 12-bit specialization keeps the hot path free of variable shifts, as
  // C does by compiling jidctint.c per precision).
  const int pass1Bits = 1;
  const int shift1 = 12; // CONST_BITS - PASS1_BITS (pass-1 descale)
  const int round1 = 2048;
  const int shiftD = 4; // PASS1_BITS + 3 (DC shortcut descale)
  const int roundD = 8;
  const int shiftF = 17; // CONST_BITS + PASS1_BITS + 3 (final descale)
  const int roundF = 65536;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace1;

  /* Pass 1: process columns from input, store into work array. */
  /* Note results are scaled up by sqrt(8) compared to a true IDCT; */
  /* furthermore, we scale the results by 2**PASS1_BITS. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    /* Due to quantization, we will usually find that many of the input
     * coefficients are zero, especially the AC terms.  We can exploit this
     * by short-circuiting the IDCT calculation for any column in which all
     * the AC terms are zero.  In that case each output is equal to the
     * DC coefficient (with scale factor as needed).
     */

    // Load the column's coefficients once; the zero test and the compute
    // path below share these locals instead of re-reading the block.
    final int c1 = coef[ctr + dctSize * 1];
    final int c2 = coef[ctr + dctSize * 2];
    final int c3 = coef[ctr + dctSize * 3];
    final int c4 = coef[ctr + dctSize * 4];
    final int c5 = coef[ctr + dctSize * 5];
    final int c6 = coef[ctr + dctSize * 6];
    final int c7 = coef[ctr + dctSize * 7];

    if (c1 == 0 &&
        c2 == 0 &&
        c3 == 0 &&
        c4 == 0 &&
        c5 == 0 &&
        c6 == 0 &&
        c7 == 0) {
      /* AC terms all zero */
      final int dcval =
          (coef[ctr + dctSize * 0] * quant[ctr + dctSize * 0]) << pass1Bits;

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

    /* Even part: reverse the even part of the forward DCT. */
    /* The rotator is sqrt(2)*c(-6). */

    z2 = c2 * quant[ctr + dctSize * 2];
    z3 = c6 * quant[ctr + dctSize * 6];

    z1 = (z2 + z3) * _fix0_541196100;
    tmp2 = z1 + z3 * (-_fix1_847759065);
    tmp3 = z1 + z2 * _fix0_765366865;

    z2 = coef[ctr + dctSize * 0] * quant[ctr + dctSize * 0];
    z3 = c4 * quant[ctr + dctSize * 4];

    tmp0 = (z2 + z3) << _constBits;
    tmp1 = (z2 - z3) << _constBits;

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    /* Odd part per figure 8; the matrix is unitary and hence its
     * transpose is its inverse.  i0..i3 are y7,y5,y3,y1 respectively.
     */

    tmp0 = c7 * quant[ctr + dctSize * 7];
    tmp1 = c5 * quant[ctr + dctSize * 5];
    tmp2 = c3 * quant[ctr + dctSize * 3];
    tmp3 = c1 * quant[ctr + dctSize * 1];

    z1 = tmp0 + tmp3;
    z2 = tmp1 + tmp2;
    z3 = tmp0 + tmp2;
    z4 = tmp1 + tmp3;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp0 = tmp0 * _fix0_298631336; /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp1 = tmp1 * _fix2_053119869; /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp2 = tmp2 * _fix3_072711026; /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp3 = tmp3 * _fix1_501321110; /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223); /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447); /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560); /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644); /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    tmp0 += z1 + z3;
    tmp1 += z2 + z4;
    tmp2 += z2 + z3;
    tmp3 += z1 + z4;

    /* Final output stage: inputs are tmp10..tmp13, tmp0..tmp3 */

    // descale(x, CONST_BITS - PASS1_BITS) inlined
    workspace[ctr + dctSize * 0] = (tmp10 + tmp3 + round1) >> shift1;
    workspace[ctr + dctSize * 7] = (tmp10 - tmp3 + round1) >> shift1;
    workspace[ctr + dctSize * 1] = (tmp11 + tmp2 + round1) >> shift1;
    workspace[ctr + dctSize * 6] = (tmp11 - tmp2 + round1) >> shift1;
    workspace[ctr + dctSize * 2] = (tmp12 + tmp1 + round1) >> shift1;
    workspace[ctr + dctSize * 5] = (tmp12 - tmp1 + round1) >> shift1;
    workspace[ctr + dctSize * 3] = (tmp13 + tmp0 + round1) >> shift1;
    workspace[ctr + dctSize * 4] = (tmp13 - tmp0 + round1) >> shift1;
  }

  /* Pass 2: process rows from work array, store into output array. */
  /* Note that we must descale the results by a factor of 8 == 2**3, */
  /* and also undo the PASS1_BITS scaling. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    final int wsBase = ctr * dctSize;
    final Uint16List outptr = outputBuf[ctr] as Uint16List;

    /* Rows of zeroes can be exploited in the same way as we did with columns. */

    // Load the row once; shared by the zero test and the compute path.
    final int w1 = workspace[wsBase + 1];
    final int w2 = workspace[wsBase + 2];
    final int w3 = workspace[wsBase + 3];
    final int w4 = workspace[wsBase + 4];
    final int w5 = workspace[wsBase + 5];
    final int w6 = workspace[wsBase + 6];
    final int w7 = workspace[wsBase + 7];

    if (w1 == 0 &&
        w2 == 0 &&
        w3 == 0 &&
        w4 == 0 &&
        w5 == 0 &&
        w6 == 0 &&
        w7 == 0) {
      /* AC terms all zero */
      // rangeLimit(descale(x, PASS1_BITS + 3)) inlined
      final int dcval =
          rl[((workspace[wsBase + 0] + roundD) >> shiftD) & rmask];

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

    /* Even part: reverse the even part of the forward DCT. */
    /* The rotator is sqrt(2)*c(-6). */

    z2 = w2;
    z3 = w6;

    z1 = (z2 + z3) * _fix0_541196100;
    tmp2 = z1 + z3 * (-_fix1_847759065);
    tmp3 = z1 + z2 * _fix0_765366865;

    final int w0 = workspace[wsBase + 0];
    tmp0 = (w0 + w4) << _constBits;
    tmp1 = (w0 - w4) << _constBits;

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    /* Odd part per figure 8; the matrix is unitary and hence its
     * transpose is its inverse.  i0..i3 are y7,y5,y3,y1 respectively.
     */

    tmp0 = w7;
    tmp1 = w5;
    tmp2 = w3;
    tmp3 = w1;

    z1 = tmp0 + tmp3;
    z2 = tmp1 + tmp2;
    z3 = tmp0 + tmp2;
    z4 = tmp1 + tmp3;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp0 = tmp0 * _fix0_298631336; /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp1 = tmp1 * _fix2_053119869; /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp2 = tmp2 * _fix3_072711026; /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp3 = tmp3 * _fix1_501321110; /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223); /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447); /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560); /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644); /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    tmp0 += z1 + z3;
    tmp1 += z2 + z4;
    tmp2 += z2 + z3;
    tmp3 += z1 + z4;

    /* Final output stage: inputs are tmp10..tmp13, tmp0..tmp3 */

    // rangeLimit(descale(x, CONST_BITS + PASS1_BITS + 3)) inlined:
    // ((x + round) >> shift) & RANGE_MASK, then the range-limit table.
    outptr[outputCol + 0] = rl[((tmp10 + tmp3 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 7] = rl[((tmp10 - tmp3 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 1] = rl[((tmp11 + tmp2 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 6] = rl[((tmp11 - tmp2 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 2] = rl[((tmp12 + tmp1 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 5] = rl[((tmp12 - tmp1 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 3] = rl[((tmp13 + tmp0 + roundF) >> shiftF) & rmask];
    outptr[outputCol + 4] = rl[((tmp13 - tmp0 + roundF) >> shiftF) & rmask];
  }
}

// Module-level IDCT work arrays (see notes at each use site).
final Int32List _workspace1 = Int32List(dctSize2);
