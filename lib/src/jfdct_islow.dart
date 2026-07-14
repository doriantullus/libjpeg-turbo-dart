/*
 * jfdct_islow.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015, 2020, 2022, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains a slower but more accurate integer implementation of the
 * forward DCT (Discrete Cosine Transform).
 *
 * A 2-D DCT can be done by 1-D DCT on each row followed by 1-D DCT
 * on each column.  Direct algorithms are also available, but they are
 * much more complex and seem not to be any faster when reduced to code.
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

/// 8-bit samples: CONST_BITS = 13, PASS1_BITS = 2
/// 12-bit samples: CONST_BITS = 13, PASS1_BITS = 1
/// (jfdctint.c:80-86; the FIX constants below depend only on CONST_BITS,
/// so both precisions share them.)  [jpegFdctIslow] uses the 8-bit
/// settings; [jpegFdctIslow12] mirrors the wrapper compile at
/// BITS_IN_JSAMPLE=12.
const int _constBits = 13;
const int _pass1Bits = 2;
const int _pass1Bits12 = 1;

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

/// Perform the forward DCT on one block of samples.
///
/// [data] is a List<int> of length 64 (8x8 block, row-major).
/// The DCT is performed in-place.  Inputs are signed (range ±CENTERJSAMPLE).
/// Outputs are scaled up by a factor of 8.
void jpegFdctIslow(List<int> data) {
  // The workspace is always an Int32List (allocated by jcdctmgr); dispatch
  // through a typed body so the inner loops are monomorphic.
  _fdctIslowTyped(data as Int32List);
}

void _fdctIslowTyped(Int32List data) {
  int tmp0, tmp1, tmp2, tmp3, tmp4, tmp5, tmp6, tmp7;
  int tmp10, tmp11, tmp12, tmp13;
  int z1, z2, z3, z4, z5;

  /* Pass 1: process rows. */
  /* Note results are scaled up by sqrt(8) compared to a true DCT; */
  /* furthermore, we scale the results by 2**PASS1_BITS. */

  for (int row = 0; row < dctSize; row++) {
    final int base = row * dctSize;

    tmp0 = data[base + 0] + data[base + 7];
    tmp7 = data[base + 0] - data[base + 7];
    tmp1 = data[base + 1] + data[base + 6];
    tmp6 = data[base + 1] - data[base + 6];
    tmp2 = data[base + 2] + data[base + 5];
    tmp5 = data[base + 2] - data[base + 5];
    tmp3 = data[base + 3] + data[base + 4];
    tmp4 = data[base + 3] - data[base + 4];

    /* Even part per LL&M figure 1 --- note that published figure is faulty;
     * rotator "sqrt(2)*c1" should be "sqrt(2)*c6".
     */

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    data[base + 0] = (tmp10 + tmp11) << _pass1Bits;
    data[base + 4] = (tmp10 - tmp11) << _pass1Bits;

    z1 = (tmp12 + tmp13) * _fix0_541196100;
    data[base + 2] = descale(
      z1 + tmp13 * _fix0_765366865,
      _constBits - _pass1Bits,
    );
    data[base + 6] = descale(
      z1 + tmp12 * (-_fix1_847759065),
      _constBits - _pass1Bits,
    );

    /* Odd part per figure 8 --- note paper omits factor of sqrt(2).
     * cK represents cos(K*pi/16).
     * i0..i3 in the paper are tmp4..tmp7 here.
     */

    z1 = tmp4 + tmp7;
    z2 = tmp5 + tmp6;
    z3 = tmp4 + tmp6;
    z4 = tmp5 + tmp7;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp4 = tmp4 * _fix0_298631336; /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp5 = tmp5 * _fix2_053119869; /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp6 = tmp6 * _fix3_072711026; /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp7 = tmp7 * _fix1_501321110; /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223); /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447); /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560); /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644); /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    data[base + 7] = descale(tmp4 + z1 + z3, _constBits - _pass1Bits);
    data[base + 5] = descale(tmp5 + z2 + z4, _constBits - _pass1Bits);
    data[base + 3] = descale(tmp6 + z2 + z3, _constBits - _pass1Bits);
    data[base + 1] = descale(tmp7 + z1 + z4, _constBits - _pass1Bits);
  }

  /* Pass 2: process columns.
   * We remove the PASS1_BITS scaling, but leave the results scaled up
   * by an overall factor of 8.
   */

  for (int col = 0; col < dctSize; col++) {
    tmp0 = data[col + dctSize * 0] + data[col + dctSize * 7];
    tmp7 = data[col + dctSize * 0] - data[col + dctSize * 7];
    tmp1 = data[col + dctSize * 1] + data[col + dctSize * 6];
    tmp6 = data[col + dctSize * 1] - data[col + dctSize * 6];
    tmp2 = data[col + dctSize * 2] + data[col + dctSize * 5];
    tmp5 = data[col + dctSize * 2] - data[col + dctSize * 5];
    tmp3 = data[col + dctSize * 3] + data[col + dctSize * 4];
    tmp4 = data[col + dctSize * 3] - data[col + dctSize * 4];

    /* Even part per LL&M figure 1 --- note that published figure is faulty;
     * rotator "sqrt(2)*c1" should be "sqrt(2)*c6".
     */

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    data[col + dctSize * 0] = descale(tmp10 + tmp11, _pass1Bits);
    data[col + dctSize * 4] = descale(tmp10 - tmp11, _pass1Bits);

    z1 = (tmp12 + tmp13) * _fix0_541196100;
    data[col + dctSize * 2] = descale(
      z1 + tmp13 * _fix0_765366865,
      _constBits + _pass1Bits,
    );
    data[col + dctSize * 6] = descale(
      z1 + tmp12 * (-_fix1_847759065),
      _constBits + _pass1Bits,
    );

    /* Odd part per figure 8 --- note paper omits factor of sqrt(2).
     * cK represents cos(K*pi/16).
     * i0..i3 in the paper are tmp4..tmp7 here.
     */

    z1 = tmp4 + tmp7;
    z2 = tmp5 + tmp6;
    z3 = tmp4 + tmp6;
    z4 = tmp5 + tmp7;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp4 = tmp4 * _fix0_298631336; /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp5 = tmp5 * _fix2_053119869; /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp6 = tmp6 * _fix3_072711026; /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp7 = tmp7 * _fix1_501321110; /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223); /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447); /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560); /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644); /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    data[col + dctSize * 7] = descale(tmp4 + z1 + z3, _constBits + _pass1Bits);
    data[col + dctSize * 5] = descale(tmp5 + z2 + z4, _constBits + _pass1Bits);
    data[col + dctSize * 3] = descale(tmp6 + z2 + z3, _constBits + _pass1Bits);
    data[col + dctSize * 1] = descale(tmp7 + z1 + z4, _constBits + _pass1Bits);
  }
}

/// Perform the forward DCT on one block of 12-bit samples.
///
/// Identical to [jpegFdctIslow] except PASS1_BITS = 1 (jfdctint.c compiled
/// at BITS_IN_JSAMPLE=12: "lose a little precision to avoid overflow"),
/// which changes the descale rounding at every stage and is therefore
/// required for bit-exactness with the C 12-bit build.  A separate function
/// keeps the 8-bit path's const-shift hot loop intact.
void jpegFdctIslow12(List<int> data) {
  _fdctIslow12Typed(data as Int32List);
}

void _fdctIslow12Typed(Int32List data) {
  int tmp0, tmp1, tmp2, tmp3, tmp4, tmp5, tmp6, tmp7;
  int tmp10, tmp11, tmp12, tmp13;
  int z1, z2, z3, z4, z5;

  /* Pass 1: process rows. */
  /* Note results are scaled up by sqrt(8) compared to a true DCT; */
  /* furthermore, we scale the results by 2**PASS1_BITS. */

  for (int row = 0; row < dctSize; row++) {
    final int base = row * dctSize;

    tmp0 = data[base + 0] + data[base + 7];
    tmp7 = data[base + 0] - data[base + 7];
    tmp1 = data[base + 1] + data[base + 6];
    tmp6 = data[base + 1] - data[base + 6];
    tmp2 = data[base + 2] + data[base + 5];
    tmp5 = data[base + 2] - data[base + 5];
    tmp3 = data[base + 3] + data[base + 4];
    tmp4 = data[base + 3] - data[base + 4];

    /* Even part per LL&M figure 1 --- note that published figure is faulty;
     * rotator "sqrt(2)*c1" should be "sqrt(2)*c6".
     */

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    data[base + 0] = (tmp10 + tmp11) << _pass1Bits12;
    data[base + 4] = (tmp10 - tmp11) << _pass1Bits12;

    z1 = (tmp12 + tmp13) * _fix0_541196100;
    data[base + 2] = descale(
      z1 + tmp13 * _fix0_765366865,
      _constBits - _pass1Bits12,
    );
    data[base + 6] = descale(
      z1 + tmp12 * (-_fix1_847759065),
      _constBits - _pass1Bits12,
    );

    /* Odd part per figure 8 --- note paper omits factor of sqrt(2).
     * cK represents cos(K*pi/16).
     * i0..i3 in the paper are tmp4..tmp7 here.
     */

    z1 = tmp4 + tmp7;
    z2 = tmp5 + tmp6;
    z3 = tmp4 + tmp6;
    z4 = tmp5 + tmp7;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp4 = tmp4 * _fix0_298631336; /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp5 = tmp5 * _fix2_053119869; /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp6 = tmp6 * _fix3_072711026; /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp7 = tmp7 * _fix1_501321110; /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223); /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447); /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560); /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644); /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    data[base + 7] = descale(tmp4 + z1 + z3, _constBits - _pass1Bits12);
    data[base + 5] = descale(tmp5 + z2 + z4, _constBits - _pass1Bits12);
    data[base + 3] = descale(tmp6 + z2 + z3, _constBits - _pass1Bits12);
    data[base + 1] = descale(tmp7 + z1 + z4, _constBits - _pass1Bits12);
  }

  /* Pass 2: process columns.
   * We remove the PASS1_BITS scaling, but leave the results scaled up
   * by an overall factor of 8.
   */

  for (int col = 0; col < dctSize; col++) {
    tmp0 = data[col + dctSize * 0] + data[col + dctSize * 7];
    tmp7 = data[col + dctSize * 0] - data[col + dctSize * 7];
    tmp1 = data[col + dctSize * 1] + data[col + dctSize * 6];
    tmp6 = data[col + dctSize * 1] - data[col + dctSize * 6];
    tmp2 = data[col + dctSize * 2] + data[col + dctSize * 5];
    tmp5 = data[col + dctSize * 2] - data[col + dctSize * 5];
    tmp3 = data[col + dctSize * 3] + data[col + dctSize * 4];
    tmp4 = data[col + dctSize * 3] - data[col + dctSize * 4];

    /* Even part per LL&M figure 1 --- note that published figure is faulty;
     * rotator "sqrt(2)*c1" should be "sqrt(2)*c6".
     */

    tmp10 = tmp0 + tmp3;
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    data[col + dctSize * 0] = descale(tmp10 + tmp11, _pass1Bits12);
    data[col + dctSize * 4] = descale(tmp10 - tmp11, _pass1Bits12);

    z1 = (tmp12 + tmp13) * _fix0_541196100;
    data[col + dctSize * 2] = descale(
      z1 + tmp13 * _fix0_765366865,
      _constBits + _pass1Bits12,
    );
    data[col + dctSize * 6] = descale(
      z1 + tmp12 * (-_fix1_847759065),
      _constBits + _pass1Bits12,
    );

    /* Odd part per figure 8 --- note paper omits factor of sqrt(2).
     * cK represents cos(K*pi/16).
     * i0..i3 in the paper are tmp4..tmp7 here.
     */

    z1 = tmp4 + tmp7;
    z2 = tmp5 + tmp6;
    z3 = tmp4 + tmp6;
    z4 = tmp5 + tmp7;
    z5 = (z3 + z4) * _fix1_175875602; /* sqrt(2) * c3 */

    tmp4 = tmp4 * _fix0_298631336; /* sqrt(2) * (-c1+c3+c5-c7) */
    tmp5 = tmp5 * _fix2_053119869; /* sqrt(2) * ( c1+c3-c5+c7) */
    tmp6 = tmp6 * _fix3_072711026; /* sqrt(2) * ( c1+c3+c5-c7) */
    tmp7 = tmp7 * _fix1_501321110; /* sqrt(2) * ( c1+c3-c5-c7) */
    z1 = z1 * (-_fix0_899976223); /* sqrt(2) * ( c7-c3) */
    z2 = z2 * (-_fix2_562915447); /* sqrt(2) * (-c1-c3) */
    z3 = z3 * (-_fix1_961570560); /* sqrt(2) * (-c3-c5) */
    z4 = z4 * (-_fix0_390180644); /* sqrt(2) * ( c5-c3) */

    z3 += z5;
    z4 += z5;

    data[col + dctSize * 7] = descale(
      tmp4 + z1 + z3,
      _constBits + _pass1Bits12,
    );
    data[col + dctSize * 5] = descale(
      tmp5 + z2 + z4,
      _constBits + _pass1Bits12,
    );
    data[col + dctSize * 3] = descale(
      tmp6 + z2 + z3,
      _constBits + _pass1Bits12,
    );
    data[col + dctSize * 1] = descale(
      tmp7 + z1 + z4,
      _constBits + _pass1Bits12,
    );
  }
}
