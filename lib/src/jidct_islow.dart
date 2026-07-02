/*
 * jidct_islow.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1998, Thomas G. Lane.
 * Modification developed 2002-2018 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015, 2020, 2022, 2026, D. R. Commander.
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
const int _pass1Bits = 2;

// ============================================================
// Pre-calculated constants for CONST_BITS == 13
// ============================================================

const int _fix0_298631336 = 2446;   // FIX(0.298631336)
const int _fix0_390180644 = 3196;   // FIX(0.390180644)
const int _fix0_541196100 = 4433;   // FIX(0.541196100)
const int _fix0_765366865 = 6270;   // FIX(0.765366865)
const int _fix0_899976223 = 7373;   // FIX(0.899976223)
const int _fix1_175875602 = 9633;   // FIX(1.175875602)
const int _fix1_501321110 = 12299;  // FIX(1.501321110)
const int _fix1_847759065 = 15137;  // FIX(1.847759065)
const int _fix1_961570560 = 16069;  // FIX(1.961570560)
const int _fix2_053119869 = 16819;  // FIX(2.053119869)
const int _fix2_562915447 = 20995;  // FIX(2.562915447)
const int _fix3_072711026 = 25172;  // FIX(3.072711026)

/// Dequantize a coefficient by multiplying it by the multiplier-table entry.
int _dequantize(int coef, int quantval) {
  return coef * quantval;
}

/// Perform dequantization and inverse DCT on one block of coefficients.
///
/// [coefBlock] is the input coefficient block (List<int> of length 64).
/// [quantTable] is the dequantization table (List<int> of length 64).
/// [outputBuf] is the output sample array (List<List<int>>).
/// [outputCol] is the starting column offset in the output array.
void jpegIdctIslow(List<int> coefBlock, List<int> quantTable,
    List<List<int>> outputBuf, int outputCol) {
  int tmp0, tmp1, tmp2, tmp3;
  int tmp10, tmp11, tmp12, tmp13;
  int z1, z2, z3, z4, z5;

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

    if (coefBlock[ctr + dctSize * 1] == 0 &&
        coefBlock[ctr + dctSize * 2] == 0 &&
        coefBlock[ctr + dctSize * 3] == 0 &&
        coefBlock[ctr + dctSize * 4] == 0 &&
        coefBlock[ctr + dctSize * 5] == 0 &&
        coefBlock[ctr + dctSize * 6] == 0 &&
        coefBlock[ctr + dctSize * 7] == 0) {
      /* AC terms all zero */
      int dcval = _dequantize(
          coefBlock[ctr + dctSize * 0], quantTable[ctr + dctSize * 0]);
      dcval = dcval << _pass1Bits;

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

    z2 = _dequantize(coefBlock[ctr + dctSize * 2], quantTable[ctr + dctSize * 2]);
    z3 = _dequantize(coefBlock[ctr + dctSize * 6], quantTable[ctr + dctSize * 6]);

    z1 = (z2 + z3) * _fix0_541196100;
    tmp2 = z1 + z3 * (-_fix1_847759065);
    tmp3 = z1 + z2 * _fix0_765366865;

    z2 = _dequantize(coefBlock[ctr + dctSize * 0], quantTable[ctr + dctSize * 0]);
    z3 = _dequantize(coefBlock[ctr + dctSize * 4], quantTable[ctr + dctSize * 4]);

    tmp0 = (z2 + z3) << _constBits;
    tmp1 = (z2 - z3) << _constBits;

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    /* Odd part per figure 8; the matrix is unitary and hence its
     * transpose is its inverse.  i0..i3 are y7,y5,y3,y1 respectively.
     */

    tmp0 = _dequantize(coefBlock[ctr + dctSize * 7], quantTable[ctr + dctSize * 7]);
    tmp1 = _dequantize(coefBlock[ctr + dctSize * 5], quantTable[ctr + dctSize * 5]);
    tmp2 = _dequantize(coefBlock[ctr + dctSize * 3], quantTable[ctr + dctSize * 3]);
    tmp3 = _dequantize(coefBlock[ctr + dctSize * 1], quantTable[ctr + dctSize * 1]);

    z1 = tmp0 + tmp3;
    z2 = tmp1 + tmp2;
    z3 = tmp0 + tmp2;
    z4 = tmp1 + tmp3;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp0 = tmp0 * _fix0_298631336;  /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp1 = tmp1 * _fix2_053119869;  /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp2 = tmp2 * _fix3_072711026;  /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp3 = tmp3 * _fix1_501321110;  /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223);   /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447);   /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560);   /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644);   /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    tmp0 += z1 + z3;
    tmp1 += z2 + z4;
    tmp2 += z2 + z3;
    tmp3 += z1 + z4;

    /* Final output stage: inputs are tmp10..tmp13, tmp0..tmp3 */

    workspace[ctr + dctSize * 0] = descale(tmp10 + tmp3, _constBits - _pass1Bits);
    workspace[ctr + dctSize * 7] = descale(tmp10 - tmp3, _constBits - _pass1Bits);
    workspace[ctr + dctSize * 1] = descale(tmp11 + tmp2, _constBits - _pass1Bits);
    workspace[ctr + dctSize * 6] = descale(tmp11 - tmp2, _constBits - _pass1Bits);
    workspace[ctr + dctSize * 2] = descale(tmp12 + tmp1, _constBits - _pass1Bits);
    workspace[ctr + dctSize * 5] = descale(tmp12 - tmp1, _constBits - _pass1Bits);
    workspace[ctr + dctSize * 3] = descale(tmp13 + tmp0, _constBits - _pass1Bits);
    workspace[ctr + dctSize * 4] = descale(tmp13 - tmp0, _constBits - _pass1Bits);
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
      int dcval = rangeLimit(
          descale(workspace[wsBase + 0], _pass1Bits + 3));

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

    z2 = workspace[wsBase + 2];
    z3 = workspace[wsBase + 6];

    z1 = (z2 + z3) * _fix0_541196100;
    tmp2 = z1 + z3 * (-_fix1_847759065);
    tmp3 = z1 + z2 * _fix0_765366865;

    tmp0 = (workspace[wsBase + 0] + workspace[wsBase + 4]) << _constBits;
    tmp1 = (workspace[wsBase + 0] - workspace[wsBase + 4]) << _constBits;

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    /* Odd part per figure 8; the matrix is unitary and hence its
     * transpose is its inverse.  i0..i3 are y7,y5,y3,y1 respectively.
     */

    tmp0 = workspace[wsBase + 7];
    tmp1 = workspace[wsBase + 5];
    tmp2 = workspace[wsBase + 3];
    tmp3 = workspace[wsBase + 1];

    z1 = tmp0 + tmp3;
    z2 = tmp1 + tmp2;
    z3 = tmp0 + tmp2;
    z4 = tmp1 + tmp3;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp0 = tmp0 * _fix0_298631336;  /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp1 = tmp1 * _fix2_053119869;  /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp2 = tmp2 * _fix3_072711026;  /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp3 = tmp3 * _fix1_501321110;  /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223);   /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447);   /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560);   /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644);   /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    tmp0 += z1 + z3;
    tmp1 += z2 + z4;
    tmp2 += z2 + z3;
    tmp3 += z1 + z4;

    /* Final output stage: inputs are tmp10..tmp13, tmp0..tmp3 */

    outptr[outputCol + 0] = rangeLimit(
        descale(tmp10 + tmp3, _constBits + _pass1Bits + 3));
    outptr[outputCol + 7] = rangeLimit(
        descale(tmp10 - tmp3, _constBits + _pass1Bits + 3));
    outptr[outputCol + 1] = rangeLimit(
        descale(tmp11 + tmp2, _constBits + _pass1Bits + 3));
    outptr[outputCol + 6] = rangeLimit(
        descale(tmp11 - tmp2, _constBits + _pass1Bits + 3));
    outptr[outputCol + 2] = rangeLimit(
        descale(tmp12 + tmp1, _constBits + _pass1Bits + 3));
    outptr[outputCol + 5] = rangeLimit(
        descale(tmp12 - tmp1, _constBits + _pass1Bits + 3));
    outptr[outputCol + 3] = rangeLimit(
        descale(tmp13 + tmp0, _constBits + _pass1Bits + 3));
    outptr[outputCol + 4] = rangeLimit(
        descale(tmp13 - tmp0, _constBits + _pass1Bits + 3));
  }
}
// Module-level IDCT work arrays (see notes at each use site).
final Int32List _workspace1 = Int32List(dctSize2);
