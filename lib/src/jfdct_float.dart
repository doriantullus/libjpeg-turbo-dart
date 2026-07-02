/*
 * jfdct_float.dart
 *
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * This file is part of the Independent JPEG Group's software.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains a floating-point implementation of the
 * forward DCT (Discrete Cosine Transform).
 *
 * This implementation should be more accurate than either of the integer
 * DCT implementations.  However, it may not give the same results on all
 * machines because of differences in roundoff behavior.  Speed will depend
 * on the hardware's floating point capacity.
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
 * The primary disadvantage of this method is that with a fixed-point
 * implementation, accuracy is lost due to imprecise representation of the
 * scaled quantization values.  However, that problem does not arise if
 * we use floating point arithmetic.
 */

import 'jdct.dart';

// ============================================================
// Floating-point constants
// ============================================================

const double _c4 = 0.707106781;   /* sqrt(2) * cos(4*pi/16) */
const double _c6 = 0.382683433;   /* sqrt(2) * cos(6*pi/16) */
const double _c2_minus_c6 = 0.541196100;
const double _c2_plus_c6 = 1.306562965;

/// Perform the forward DCT on one block of samples.
///
/// [data] is a List<double> of length 64 (8x8 block, row-major).
/// The DCT is performed in-place.  Inputs are signed (range ±CENTERJSAMPLE).
/// Outputs are scaled up by a factor of 8.
void jpegFdctFloat(List<double> data) {
  double tmp0, tmp1, tmp2, tmp3, tmp4, tmp5, tmp6, tmp7;
  double tmp10, tmp11, tmp12, tmp13;
  double z1, z2, z3, z4, z5, z11, z13;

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

    z1 = (tmp12 + tmp13) * _c4;  /* c4 */
    data[base + 2] = tmp13 + z1;  /* phase 5 */
    data[base + 6] = tmp13 - z1;

    /* Odd part */

    tmp10 = tmp4 + tmp5;  /* phase 2 */
    tmp11 = tmp5 + tmp6;
    tmp12 = tmp6 + tmp7;

    /* The rotator is modified from fig 4-8 to avoid extra negations. */
    z5 = (tmp10 - tmp12) * _c6;              /* c6 */
    z2 = _c2_minus_c6 * tmp10 + z5;          /* c2-c6 */
    z4 = _c2_plus_c6 * tmp12 + z5;           /* c2+c6 */
    z3 = tmp11 * _c4;                         /* c4 */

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

    z1 = (tmp12 + tmp13) * _c4;  /* c4 */
    data[col + dctSize * 2] = tmp13 + z1;  /* phase 5 */
    data[col + dctSize * 6] = tmp13 - z1;

    /* Odd part */

    tmp10 = tmp4 + tmp5;  /* phase 2 */
    tmp11 = tmp5 + tmp6;
    tmp12 = tmp6 + tmp7;

    /* The rotator is modified from fig 4-8 to avoid extra negations. */
    z5 = (tmp10 - tmp12) * _c6;              /* c6 */
    z2 = _c2_minus_c6 * tmp10 + z5;          /* c2-c6 */
    z4 = _c2_plus_c6 * tmp12 + z5;           /* c2+c6 */
    z3 = tmp11 * _c4;                         /* c4 */

    z11 = tmp7 + z3;  /* phase 5 */
    z13 = tmp7 - z3;

    data[col + dctSize * 5] = z13 + z2;  /* phase 6 */
    data[col + dctSize * 3] = z13 - z2;
    data[col + dctSize * 1] = z11 + z4;
    data[col + dctSize * 7] = z11 - z4;
  }
}