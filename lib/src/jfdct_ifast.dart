/*
 * jfdct_ifast.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains a fast, not so accurate integer implementation of the
 * forward DCT (Discrete Cosine Transform).
 *
 * A 2-D DCT can be done by 1-D DCT on each row followed by 1-D DCT
 * on each column.  Direct algorithms are also available, but they are
 * much more complex and seem not to be any faster when reduced to code.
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

import 'jdct.dart';

// ============================================================
// Scaling constants
// ============================================================

const int _constBits = 8;

// ============================================================
// Pre-calculated constants for CONST_BITS == 8
// ============================================================

const int _fix0_382683433 = 98;   // FIX(0.382683433)
const int _fix0_541196100 = 139;  // FIX(0.541196100)
const int _fix0_707106781 = 181;  // FIX(0.707106781)
const int _fix1_306562965 = 334;  // FIX(1.306562965)

/// Multiply a variable by a constant, and immediately descale to yield a
/// result.  We omit the addition in a descaling shift (inaccurate rounding).
int _multiply(int var_, int const_) {
  return (var_ * const_) >> _constBits;
}

/// Perform the forward DCT on one block of samples.
///
/// [data] is a List<int> of length 64 (8x8 block, row-major).
/// The DCT is performed in-place.  Inputs are signed (range ±CENTERJSAMPLE).
/// Outputs are scaled up by a factor of 8.
void jpegFdctIfast(List<int> data) {
  int tmp0, tmp1, tmp2, tmp3, tmp4, tmp5, tmp6, tmp7;
  int tmp10, tmp11, tmp12, tmp13;
  int z1, z2, z3, z4, z5, z11, z13;

  /* Pass 1: process rows. */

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

    /* Even part */

    tmp10 = tmp0 + tmp3;  /* phase 2 */
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    data[base + 0] = tmp10 + tmp11;  /* phase 3 */
    data[base + 4] = tmp10 - tmp11;

    z1 = _multiply(tmp12 + tmp13, _fix0_707106781);  /* c4 */
    data[base + 2] = tmp13 + z1;  /* phase 5 */
    data[base + 6] = tmp13 - z1;

    /* Odd part */

    tmp10 = tmp4 + tmp5;  /* phase 2 */
    tmp11 = tmp5 + tmp6;
    tmp12 = tmp6 + tmp7;

    /* The rotator is modified from fig 4-8 to avoid extra negations. */
    z5 = _multiply(tmp10 - tmp12, _fix0_382683433);  /* c6 */
    z2 = _multiply(tmp10, _fix0_541196100) + z5;    /* c2-c6 */
    z4 = _multiply(tmp12, _fix1_306562965) + z5;    /* c2+c6 */
    z3 = _multiply(tmp11, _fix0_707106781);         /* c4 */

    z11 = tmp7 + z3;  /* phase 5 */
    z13 = tmp7 - z3;

    data[base + 5] = z13 + z2;  /* phase 6 */
    data[base + 3] = z13 - z2;
    data[base + 1] = z11 + z4;
    data[base + 7] = z11 - z4;
  }

  /* Pass 2: process columns. */

  for (int col = 0; col < dctSize; col++) {
    tmp0 = data[col + dctSize * 0] + data[col + dctSize * 7];
    tmp7 = data[col + dctSize * 0] - data[col + dctSize * 7];
    tmp1 = data[col + dctSize * 1] + data[col + dctSize * 6];
    tmp6 = data[col + dctSize * 1] - data[col + dctSize * 6];
    tmp2 = data[col + dctSize * 2] + data[col + dctSize * 5];
    tmp5 = data[col + dctSize * 2] - data[col + dctSize * 5];
    tmp3 = data[col + dctSize * 3] + data[col + dctSize * 4];
    tmp4 = data[col + dctSize * 3] - data[col + dctSize * 4];

    /* Even part */

    tmp10 = tmp0 + tmp3;  /* phase 2 */
    tmp13 = tmp0 - tmp3;
    tmp11 = tmp1 + tmp2;
    tmp12 = tmp1 - tmp2;

    data[col + dctSize * 0] = tmp10 + tmp11;  /* phase 3 */
    data[col + dctSize * 4] = tmp10 - tmp11;

    z1 = _multiply(tmp12 + tmp13, _fix0_707106781);  /* c4 */
    data[col + dctSize * 2] = tmp13 + z1;  /* phase 5 */
    data[col + dctSize * 6] = tmp13 - z1;

    /* Odd part */

    tmp10 = tmp4 + tmp5;  /* phase 2 */
    tmp11 = tmp5 + tmp6;
    tmp12 = tmp6 + tmp7;

    /* The rotator is modified from fig 4-8 to avoid extra negations. */
    z5 = _multiply(tmp10 - tmp12, _fix0_382683433);  /* c6 */
    z2 = _multiply(tmp10, _fix0_541196100) + z5;    /* c2-c6 */
    z4 = _multiply(tmp12, _fix1_306562965) + z5;    /* c2+c6 */
    z3 = _multiply(tmp11, _fix0_707106781);          /* c4 */

    z11 = tmp7 + z3;  /* phase 5 */
    z13 = tmp7 - z3;

    data[col + dctSize * 5] = z13 + z2;  /* phase 6 */
    data[col + dctSize * 3] = z13 - z2;
    data[col + dctSize * 1] = z11 + z4;
    data[col + dctSize * 7] = z11 - z4;
  }
}