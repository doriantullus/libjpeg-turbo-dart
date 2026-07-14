/*
 * jidct_red.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1998, Thomas G. Lane.
 * Modification developed 2002-2018 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015, 2022, 2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains inverse-DCT routines that produce reduced-size output:
 * 1x1 through 16x16 samples from an 8x8 DCT block.
 *
 * The implementation is based on the Loeffler, Ligtenberg and Moschytz (LL&M)
 * algorithm used in jidctint.c.  See jidctint.c for additional comments.
 */

import 'dart:typed_data';

import 'jdct.dart';

// ============================================================
// Scaling constants (same as jidctint.c)
// ============================================================

const int _constBits = 13;

// PASS1_BITS is per-precision (2 at 8-bit, 1 at 12-bit; jidctred.c:45-52 —
// scaling is the same as in jidctint.c).  All descale amounts in this file
// are expressed in terms of PASS1_BITS; each kernel hoists it once from the
// per-invocation context (bound by the jddctmgr wrappers) into a local.

// ============================================================
// Pre-calculated constants for CONST_BITS == 13
// ============================================================

const int _fix0_211164243 = 1730; // FIX(0.211164243)
const int _fix0_509795579 = 4176; // FIX(0.509795579)
const int _fix0_601344887 = 4926; // FIX(0.601344887)
const int _fix0_720959822 = 5906; // FIX(0.720959822)
const int _fix0_765366865 = 6270; // FIX(0.765366865)
const int _fix0_850430095 = 6967; // FIX(0.850430095)
const int _fix0_899976223 = 7373; // FIX(0.899976223)
const int _fix1_061594337 = 8697; // FIX(1.061594337)
const int _fix1_272758580 = 10426; // FIX(1.272758580)
const int _fix1_451774981 = 11893; // FIX(1.451774981)
const int _fix1_847759065 = 15137; // FIX(1.847759065)
const int _fix2_172734803 = 17799; // FIX(2.172734803)
const int _fix2_562915447 = 20995; // FIX(2.562915447)
const int _fix3_624509785 = 29692; // FIX(3.624509785)

// Additional constants used by 12x12 and larger
const int _fix0_541196100 = 4433; // FIX(0.541196100)

/// Dequantize a coefficient by multiplying it by the multiplier-table entry.
int _dequantize(int coef, int quantval) {
  return coef * quantval;
}

// ============================================================
// 1x1 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 1x1 output block.
void jpegIdct1x1(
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
  /* We hardly need an inverse DCT routine for this: just take the
   * average sample value, which is one-eighth of the DC coefficient.
   */
  int dcval = _dequantize(coefBlock[0], quantTable[0]);
  dcval = descale(dcval, 3);

  outputBuf[0][outputCol] = rangeLimitP(rl, rmask, dcval);
}

// ============================================================
// 2x2 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 2x2 output block.
void jpegIdct2x2(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp0, tmp10, z1;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace1;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    /* Don't bother to process columns 2,4,6 */
    if (ctr == 2 || ctr == 4 || ctr == 6) continue;

    if (coefBlock[ctr + dctSize * 1] == 0 &&
        coefBlock[ctr + dctSize * 3] == 0 &&
        coefBlock[ctr + dctSize * 5] == 0 &&
        coefBlock[ctr + dctSize * 7] == 0) {
      /* AC terms all zero */
      int dcval = _dequantize(
        coefBlock[ctr + dctSize * 0],
        quantTable[ctr + dctSize * 0],
      );
      dcval = dcval << pass1Bits;

      workspace[ctr + dctSize * 0] = dcval;
      workspace[ctr + dctSize * 1] = dcval;
      continue;
    }

    /* Even part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    tmp10 = z1 << (_constBits + 2);

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );
    tmp0 = z1 * (-_fix0_720959822); /* sqrt(2) * ( c7-c5+c3-c1) */
    z1 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    tmp0 += z1 * _fix0_850430095; /* sqrt(2) * (-c1+c3+c5+c7) */
    z1 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    tmp0 += z1 * (-_fix1_272758580); /* sqrt(2) * (-c1+c3-c5-c7) */
    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    tmp0 += z1 * _fix3_624509785; /* sqrt(2) * ( c1+c3+c5+c7) */

    /* Final output stage */

    workspace[ctr + dctSize * 0] = descale(
      tmp10 + tmp0,
      _constBits - pass1Bits + 2,
    );
    workspace[ctr + dctSize * 1] = descale(
      tmp10 - tmp0,
      _constBits - pass1Bits + 2,
    );
  }

  /* Pass 2: process 2 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 2; ctr++) {
    final int wsBase = ctr * dctSize;
    final List<int> outptr = outputBuf[ctr];

    if (workspace[wsBase + 1] == 0 &&
        workspace[wsBase + 3] == 0 &&
        workspace[wsBase + 5] == 0 &&
        workspace[wsBase + 7] == 0) {
      /* AC terms all zero */
      int dcval = rangeLimitP(
        rl,
        rmask,
        descale(workspace[wsBase + 0], pass1Bits + 3),
      );

      outptr[outputCol + 0] = dcval;
      outptr[outputCol + 1] = dcval;
      continue;
    }

    /* Even part */

    tmp10 = workspace[wsBase + 0] << (_constBits + 2);

    /* Odd part */

    tmp0 =
        workspace[wsBase + 7] * (-_fix0_720959822) +
        workspace[wsBase + 5] * _fix0_850430095 +
        workspace[wsBase + 3] * (-_fix1_272758580) +
        workspace[wsBase + 1] * _fix3_624509785;

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      descale(tmp10 + tmp0, _constBits + pass1Bits + 3 + 2),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      descale(tmp10 - tmp0, _constBits + pass1Bits + 3 + 2),
    );
  }
}

// ============================================================
// 3x3 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 3x3 output block.
void jpegIdct3x3(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp0, tmp2, tmp10, tmp12;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace2;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 3; ctr++) {
    /* Even part */

    tmp0 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    tmp0 = tmp0 << _constBits;
    /* Add fudge factor here for final descale. */
    tmp0 += 1 << (_constBits - pass1Bits - 1);
    tmp2 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    tmp12 = tmp2 * fix(0.707106781, _constBits); /* c2 */
    tmp10 = tmp0 + tmp12;
    tmp2 = tmp0 - tmp12 - tmp12;

    /* Odd part */

    tmp12 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    tmp0 = tmp12 * fix(1.224744871, _constBits); /* c1 */

    /* Final output stage */

    workspace[ctr + 3 * 0] = (tmp10 + tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 3 * 2] = (tmp10 - tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 3 * 1] = tmp2 >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 3 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 3; ctr++) {
    final int wsBase = ctr * 3;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    tmp0 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    tmp0 = tmp0 << _constBits;
    tmp2 = workspace[wsBase + 2];
    tmp12 = tmp2 * fix(0.707106781, _constBits); /* c2 */
    tmp10 = tmp0 + tmp12;
    tmp2 = tmp0 - tmp12 - tmp12;

    /* Odd part */

    tmp12 = workspace[wsBase + 1];
    tmp0 = tmp12 * fix(1.224744871, _constBits); /* c1 */

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp10 + tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp10 - tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      tmp2 >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 4x4 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 4x4 output block.
void jpegIdct4x4(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp0, tmp2, tmp10, tmp12;
  int z1, z2, z3, z4;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace3;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < dctSize; ctr++) {
    /* Don't bother to process column 4, because second pass won't use it */
    if (ctr == 4) continue;

    if (coefBlock[ctr + dctSize * 1] == 0 &&
        coefBlock[ctr + dctSize * 2] == 0 &&
        coefBlock[ctr + dctSize * 3] == 0 &&
        coefBlock[ctr + dctSize * 5] == 0 &&
        coefBlock[ctr + dctSize * 6] == 0 &&
        coefBlock[ctr + dctSize * 7] == 0) {
      /* AC terms all zero */
      int dcval = _dequantize(
        coefBlock[ctr + dctSize * 0],
        quantTable[ctr + dctSize * 0],
      );
      dcval = dcval << pass1Bits;

      workspace[ctr + dctSize * 0] = dcval;
      workspace[ctr + dctSize * 1] = dcval;
      workspace[ctr + dctSize * 2] = dcval;
      workspace[ctr + dctSize * 3] = dcval;
      continue;
    }

    /* Even part */

    tmp0 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    tmp0 = tmp0 << (_constBits + 1);

    z2 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );

    tmp2 = z2 * _fix1_847759065 + z3 * (-_fix0_765366865);

    tmp10 = tmp0 + tmp2;
    tmp12 = tmp0 - tmp2;

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );

    tmp0 =
        z1 * (-_fix0_211164243) + /* sqrt(2) * ( c3-c1) */
        z2 * _fix1_451774981 + /* sqrt(2) * ( c3+c7) */
        z3 * (-_fix2_172734803) + /* sqrt(2) * (-c1-c5) */
        z4 * _fix1_061594337; /* sqrt(2) * ( c5+c7) */

    tmp2 =
        z1 * (-_fix0_509795579) + /* sqrt(2) * (c7-c5) */
        z2 * (-_fix0_601344887) + /* sqrt(2) * (c5-c1) */
        z3 * _fix0_899976223 + /* sqrt(2) * (c3-c7) */
        z4 * _fix2_562915447; /* sqrt(2) * (c1+c3) */

    /* Final output stage */

    workspace[ctr + dctSize * 0] = descale(
      tmp10 + tmp2,
      _constBits - pass1Bits + 1,
    );
    workspace[ctr + dctSize * 3] = descale(
      tmp10 - tmp2,
      _constBits - pass1Bits + 1,
    );
    workspace[ctr + dctSize * 1] = descale(
      tmp12 + tmp0,
      _constBits - pass1Bits + 1,
    );
    workspace[ctr + dctSize * 2] = descale(
      tmp12 - tmp0,
      _constBits - pass1Bits + 1,
    );
  }

  /* Pass 2: process 4 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 4; ctr++) {
    final int wsBase = ctr * dctSize;
    final List<int> outptr = outputBuf[ctr];

    if (workspace[wsBase + 1] == 0 &&
        workspace[wsBase + 2] == 0 &&
        workspace[wsBase + 3] == 0 &&
        workspace[wsBase + 5] == 0 &&
        workspace[wsBase + 6] == 0 &&
        workspace[wsBase + 7] == 0) {
      /* AC terms all zero */
      int dcval = rangeLimitP(
        rl,
        rmask,
        descale(workspace[wsBase + 0], pass1Bits + 3),
      );

      outptr[outputCol + 0] = dcval;
      outptr[outputCol + 1] = dcval;
      outptr[outputCol + 2] = dcval;
      outptr[outputCol + 3] = dcval;
      continue;
    }

    /* Even part */

    tmp0 = workspace[wsBase + 0] << (_constBits + 1);

    tmp2 =
        workspace[wsBase + 2] * _fix1_847759065 +
        workspace[wsBase + 6] * (-_fix0_765366865);

    tmp10 = tmp0 + tmp2;
    tmp12 = tmp0 - tmp2;

    /* Odd part */

    z1 = workspace[wsBase + 7];
    z2 = workspace[wsBase + 5];
    z3 = workspace[wsBase + 3];
    z4 = workspace[wsBase + 1];

    tmp0 =
        z1 * (-_fix0_211164243) +
        z2 * _fix1_451774981 +
        z3 * (-_fix2_172734803) +
        z4 * _fix1_061594337;

    tmp2 =
        z1 * (-_fix0_509795579) +
        z2 * (-_fix0_601344887) +
        z3 * _fix0_899976223 +
        z4 * _fix2_562915447;

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      descale(tmp10 + tmp2, _constBits + pass1Bits + 3 + 1),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      descale(tmp10 - tmp2, _constBits + pass1Bits + 3 + 1),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      descale(tmp12 + tmp0, _constBits + pass1Bits + 3 + 1),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      descale(tmp12 - tmp0, _constBits + pass1Bits + 3 + 1),
    );
  }
}

// ============================================================
// 5x5 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 5x5 output block.
void jpegIdct5x5(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp0, tmp1, tmp10, tmp11, tmp12;
  int z1, z2, z3;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace4;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 5; ctr++) {
    /* Even part */

    tmp12 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    tmp12 = tmp12 << _constBits;
    /* Add fudge factor here for final descale. */
    tmp12 += 1 << (_constBits - pass1Bits - 1);
    tmp0 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    tmp1 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    z1 = (tmp0 + tmp1) * fix(0.790569415, _constBits); /* (c2+c4)/2 */
    z2 = (tmp0 - tmp1) * fix(0.353553391, _constBits); /* (c2-c4)/2 */
    z3 = tmp12 + z2;
    tmp10 = z3 + z1;
    tmp11 = z3 - z1;
    tmp12 -= z2 << 2;

    /* Odd part */

    z2 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );

    z1 = (z2 + z3) * fix(0.831253876, _constBits); /* c3 */
    tmp0 = z1 + z2 * fix(0.513743148, _constBits); /* c1-c3 */
    tmp1 = z1 - z3 * fix(2.176250899, _constBits); /* c1+c3 */

    /* Final output stage */

    workspace[ctr + 5 * 0] = (tmp10 + tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 5 * 4] = (tmp10 - tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 5 * 1] = (tmp11 + tmp1) >> (_constBits - pass1Bits);
    workspace[ctr + 5 * 3] = (tmp11 - tmp1) >> (_constBits - pass1Bits);
    workspace[ctr + 5 * 2] = tmp12 >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 5 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 5; ctr++) {
    final int wsBase = ctr * 5;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    tmp12 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    tmp12 = tmp12 << _constBits;
    tmp0 = workspace[wsBase + 2];
    tmp1 = workspace[wsBase + 4];
    z1 = (tmp0 + tmp1) * fix(0.790569415, _constBits); /* (c2+c4)/2 */
    z2 = (tmp0 - tmp1) * fix(0.353553391, _constBits); /* (c2-c4)/2 */
    z3 = tmp12 + z2;
    tmp10 = z3 + z1;
    tmp11 = z3 - z1;
    tmp12 -= z2 << 2;

    /* Odd part */

    z2 = workspace[wsBase + 1];
    z3 = workspace[wsBase + 3];

    z1 = (z2 + z3) * fix(0.831253876, _constBits); /* c3 */
    tmp0 = z1 + z2 * fix(0.513743148, _constBits); /* c1-c3 */
    tmp1 = z1 - z3 * fix(2.176250899, _constBits); /* c1+c3 */

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp10 + tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp10 - tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp11 + tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp11 - tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      tmp12 >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 6x6 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 6x6 output block.
void jpegIdct6x6(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp0, tmp1, tmp2, tmp10, tmp11, tmp12;
  int z1, z2, z3;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace5;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 6; ctr++) {
    /* Even part */

    tmp0 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    tmp0 = tmp0 << _constBits;
    /* Add fudge factor here for final descale. */
    tmp0 += 1 << (_constBits - pass1Bits - 1);
    tmp2 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    tmp10 = tmp2 * fix(0.707106781, _constBits); /* c4 */
    tmp1 = tmp0 + tmp10;
    tmp11 = (tmp0 - tmp10 - tmp10) >> (_constBits - pass1Bits);
    tmp10 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    tmp0 = tmp10 * fix(1.224744871, _constBits); /* c2 */
    tmp10 = tmp1 + tmp0;
    tmp12 = tmp1 - tmp0;

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    tmp1 = (z1 + z3) * fix(0.366025404, _constBits); /* c5 */
    tmp0 = tmp1 + ((z1 + z2) << _constBits);
    tmp2 = tmp1 + ((z3 - z2) << _constBits);
    tmp1 = (z1 - z2 - z3) << pass1Bits;

    /* Final output stage */

    workspace[ctr + 6 * 0] = (tmp10 + tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 6 * 5] = (tmp10 - tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 6 * 1] = tmp11 + tmp1;
    workspace[ctr + 6 * 4] = tmp11 - tmp1;
    workspace[ctr + 6 * 2] = (tmp12 + tmp2) >> (_constBits - pass1Bits);
    workspace[ctr + 6 * 3] = (tmp12 - tmp2) >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 6 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 6; ctr++) {
    final int wsBase = ctr * 6;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    tmp0 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    tmp0 = tmp0 << _constBits;
    tmp2 = workspace[wsBase + 4];
    tmp10 = tmp2 * fix(0.707106781, _constBits); /* c4 */
    tmp1 = tmp0 + tmp10;
    tmp11 = tmp0 - tmp10 - tmp10;
    tmp10 = workspace[wsBase + 2];
    tmp0 = tmp10 * fix(1.224744871, _constBits); /* c2 */
    tmp10 = tmp1 + tmp0;
    tmp12 = tmp1 - tmp0;

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z3 = workspace[wsBase + 5];
    tmp1 = (z1 + z3) * fix(0.366025404, _constBits); /* c5 */
    tmp0 = tmp1 + ((z1 + z2) << _constBits);
    tmp2 = tmp1 + ((z3 - z2) << _constBits);
    tmp1 = (z1 - z2 - z3) << _constBits;

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp10 + tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      (tmp10 - tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp11 + tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp11 - tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp12 + tmp2) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp12 - tmp2) >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 7x7 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 7x7 output block.
void jpegIdct7x7(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp0, tmp1, tmp2, tmp10, tmp11, tmp12, tmp13;
  int z1, z2, z3;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace6;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 7; ctr++) {
    /* Even part */

    tmp13 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    tmp13 = tmp13 << _constBits;
    /* Add fudge factor here for final descale. */
    tmp13 += 1 << (_constBits - pass1Bits - 1);

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );

    tmp10 = (z2 - z3) * fix(0.881747734, _constBits); /* c4 */
    tmp12 = (z1 - z2) * fix(0.314692123, _constBits); /* c6 */
    tmp11 =
        tmp10 +
        tmp12 +
        tmp13 -
        z2 * fix(1.841218003, _constBits); /* c2+c4-c6 */
    tmp0 = z1 + z3;
    z2 -= tmp0;
    tmp0 = tmp0 * fix(1.274162392, _constBits) + tmp13; /* c2 */
    tmp10 += tmp0 - z3 * fix(0.077722536, _constBits); /* c2-c4-c6 */
    tmp12 += tmp0 - z1 * fix(2.470602249, _constBits); /* c2+c4+c6 */
    tmp13 += z2 * fix(1.414213562, _constBits); /* c0 */

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );

    tmp1 = (z1 + z2) * fix(0.935414347, _constBits); /* (c3+c1-c5)/2 */
    tmp2 = (z1 - z2) * fix(0.170262339, _constBits); /* (c3+c5-c1)/2 */
    tmp0 = tmp1 - tmp2;
    tmp1 += tmp2;
    tmp2 = (z2 + z3) * (-fix(1.378756276, _constBits)); /* -c1 */
    tmp1 += tmp2;
    z2 = (z1 + z3) * fix(0.613604268, _constBits); /* c5 */
    tmp0 += z2;
    tmp2 += z2 + z3 * fix(1.870828693, _constBits); /* c3+c1-c5 */

    /* Final output stage */

    workspace[ctr + 7 * 0] = (tmp10 + tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 7 * 6] = (tmp10 - tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 7 * 1] = (tmp11 + tmp1) >> (_constBits - pass1Bits);
    workspace[ctr + 7 * 5] = (tmp11 - tmp1) >> (_constBits - pass1Bits);
    workspace[ctr + 7 * 2] = (tmp12 + tmp2) >> (_constBits - pass1Bits);
    workspace[ctr + 7 * 4] = (tmp12 - tmp2) >> (_constBits - pass1Bits);
    workspace[ctr + 7 * 3] = tmp13 >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 7 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 7; ctr++) {
    final int wsBase = ctr * 7;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    tmp13 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    tmp13 = tmp13 << _constBits;

    z1 = workspace[wsBase + 2];
    z2 = workspace[wsBase + 4];
    z3 = workspace[wsBase + 6];

    tmp10 = (z2 - z3) * fix(0.881747734, _constBits); /* c4 */
    tmp12 = (z1 - z2) * fix(0.314692123, _constBits); /* c6 */
    tmp11 =
        tmp10 +
        tmp12 +
        tmp13 -
        z2 * fix(1.841218003, _constBits); /* c2+c4-c6 */
    tmp0 = z1 + z3;
    z2 -= tmp0;
    tmp0 = tmp0 * fix(1.274162392, _constBits) + tmp13; /* c2 */
    tmp10 += tmp0 - z3 * fix(0.077722536, _constBits); /* c2-c4-c6 */
    tmp12 += tmp0 - z1 * fix(2.470602249, _constBits); /* c2+c4+c6 */
    tmp13 += z2 * fix(1.414213562, _constBits); /* c0 */

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z3 = workspace[wsBase + 5];

    tmp1 = (z1 + z2) * fix(0.935414347, _constBits); /* (c3+c1-c5)/2 */
    tmp2 = (z1 - z2) * fix(0.170262339, _constBits); /* (c3+c5-c1)/2 */
    tmp0 = tmp1 - tmp2;
    tmp1 += tmp2;
    tmp2 = (z2 + z3) * (-fix(1.378756276, _constBits)); /* -c1 */
    tmp1 += tmp2;
    z2 = (z1 + z3) * fix(0.613604268, _constBits); /* c5 */
    tmp0 += z2;
    tmp2 += z2 + z3 * fix(1.870828693, _constBits); /* c3+c1-c5 */

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp10 + tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      (tmp10 - tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp11 + tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      (tmp11 - tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp12 + tmp2) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp12 - tmp2) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      tmp13 >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 9x9 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 9x9 output block.
void jpegIdct9x9(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp0, tmp1, tmp2, tmp3, tmp10, tmp11, tmp12, tmp13, tmp14;
  int z1, z2, z3, z4;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace7;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 8; ctr++) {
    /* Even part */

    tmp0 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    tmp0 = tmp0 << _constBits;
    /* Add fudge factor here for final descale. */
    tmp0 += 1 << (_constBits - pass1Bits - 1);

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );

    tmp3 = z3 * fix(0.707106781, _constBits); /* c6 */
    tmp1 = tmp0 + tmp3;
    tmp2 = tmp0 - tmp3 - tmp3;

    tmp0 = (z1 - z2) * fix(0.707106781, _constBits); /* c6 */
    tmp11 = tmp2 + tmp0;
    tmp14 = tmp2 - tmp0 - tmp0;

    tmp0 = (z1 + z2) * fix(1.328926049, _constBits); /* c2 */
    tmp2 = z1 * fix(1.083350441, _constBits); /* c4 */
    tmp3 = z2 * fix(0.245575608, _constBits); /* c8 */

    tmp10 = tmp1 + tmp0 - tmp3;
    tmp12 = tmp1 - tmp0 + tmp2;
    tmp13 = tmp1 - tmp2 + tmp3;

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );

    z2 = z2 * (-fix(1.224744871, _constBits)); /* -c3 */

    tmp2 = (z1 + z3) * fix(0.909038955, _constBits); /* c5 */
    tmp3 = (z1 + z4) * fix(0.483689525, _constBits); /* c7 */
    tmp0 = tmp2 + tmp3 - z2;
    tmp1 = (z3 - z4) * fix(1.392728481, _constBits); /* c1 */
    tmp2 += z2 - tmp1;
    tmp3 += z2 + tmp1;
    tmp1 = (z1 - z3 - z4) * fix(1.224744871, _constBits); /* c3 */

    /* Final output stage */

    workspace[ctr + 8 * 0] = (tmp10 + tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 8] = (tmp10 - tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 1] = (tmp11 + tmp1) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 7] = (tmp11 - tmp1) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 2] = (tmp12 + tmp2) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 6] = (tmp12 - tmp2) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 3] = (tmp13 + tmp3) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 5] = (tmp13 - tmp3) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 4] = tmp14 >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 9 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 9; ctr++) {
    final int wsBase = ctr * 8;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    tmp0 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    tmp0 = tmp0 << _constBits;

    z1 = workspace[wsBase + 2];
    z2 = workspace[wsBase + 4];
    z3 = workspace[wsBase + 6];

    tmp3 = z3 * fix(0.707106781, _constBits); /* c6 */
    tmp1 = tmp0 + tmp3;
    tmp2 = tmp0 - tmp3 - tmp3;

    tmp0 = (z1 - z2) * fix(0.707106781, _constBits); /* c6 */
    tmp11 = tmp2 + tmp0;
    tmp14 = tmp2 - tmp0 - tmp0;

    tmp0 = (z1 + z2) * fix(1.328926049, _constBits); /* c2 */
    tmp2 = z1 * fix(1.083350441, _constBits); /* c4 */
    tmp3 = z2 * fix(0.245575608, _constBits); /* c8 */

    tmp10 = tmp1 + tmp0 - tmp3;
    tmp12 = tmp1 - tmp0 + tmp2;
    tmp13 = tmp1 - tmp2 + tmp3;

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z3 = workspace[wsBase + 5];
    z4 = workspace[wsBase + 7];

    z2 = z2 * (-fix(1.224744871, _constBits)); /* -c3 */

    tmp2 = (z1 + z3) * fix(0.909038955, _constBits); /* c5 */
    tmp3 = (z1 + z4) * fix(0.483689525, _constBits); /* c7 */
    tmp0 = tmp2 + tmp3 - z2;
    tmp1 = (z3 - z4) * fix(1.392728481, _constBits); /* c1 */
    tmp2 += z2 - tmp1;
    tmp3 += z2 + tmp1;
    tmp1 = (z1 - z3 - z4) * fix(1.224744871, _constBits); /* c3 */

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp10 + tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 8] = rangeLimitP(
      rl,
      rmask,
      (tmp10 - tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp11 + tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 7] = rangeLimitP(
      rl,
      rmask,
      (tmp11 - tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp12 + tmp2) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      (tmp12 - tmp2) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp13 + tmp3) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      (tmp13 - tmp3) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      tmp14 >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 10x10 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 10x10 output block.
void jpegIdct10x10(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp10, tmp11, tmp12, tmp13, tmp14;
  int tmp20, tmp21, tmp22, tmp23, tmp24;
  int z1, z2, z3, z4, z5;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace8;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 8; ctr++) {
    /* Even part */

    z3 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    z3 = z3 << _constBits;
    /* Add fudge factor here for final descale. */
    z3 += 1 << (_constBits - pass1Bits - 1);
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    z1 = z4 * fix(1.144122806, _constBits); /* c4 */
    z2 = z4 * fix(0.437016024, _constBits); /* c8 */
    tmp10 = z3 + z1;
    tmp11 = z3 - z2;

    tmp22 =
        (z3 - ((z1 - z2) << 1)) >>
        (_constBits - pass1Bits); /* c0 = (c4-c8)*2 */

    z2 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );

    z1 = (z2 + z3) * fix(0.831253876, _constBits); /* c6 */
    tmp12 = z1 + z2 * fix(0.513743148, _constBits); /* c2-c6 */
    tmp13 = z1 - z3 * fix(2.176250899, _constBits); /* c2+c6 */

    tmp20 = tmp10 + tmp12;
    tmp24 = tmp10 - tmp12;
    tmp21 = tmp11 + tmp13;
    tmp23 = tmp11 - tmp13;

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );

    tmp11 = z2 + z4;
    tmp13 = z2 - z4;

    tmp12 = tmp13 * fix(0.309016994, _constBits); /* (c3-c7)/2 */
    z5 = z3 << _constBits;

    z2 = tmp11 * fix(0.951056516, _constBits); /* (c3+c7)/2 */
    z4 = z5 + tmp12;

    tmp10 = z1 * fix(1.396802247, _constBits) + z2 + z4; /* c1 */
    tmp14 = z1 * fix(0.221231742, _constBits) - z2 + z4; /* c9 */

    z2 = tmp11 * fix(0.587785252, _constBits); /* (c1-c9)/2 */
    z4 = z5 - tmp12 - (tmp13 << (_constBits - 1));

    tmp12 = (z1 - tmp13 - z3) << pass1Bits;

    tmp11 = z1 * fix(1.260073511, _constBits) - z2 - z4; /* c3 */
    tmp13 = z1 * fix(0.642039522, _constBits) - z2 + z4; /* c7 */

    /* Final output stage */

    workspace[ctr + 8 * 0] = (tmp20 + tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 9] = (tmp20 - tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 1] = (tmp21 + tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 8] = (tmp21 - tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 2] = tmp22 + tmp12;
    workspace[ctr + 8 * 7] = tmp22 - tmp12;
    workspace[ctr + 8 * 3] = (tmp23 + tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 6] = (tmp23 - tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 4] = (tmp24 + tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 5] = (tmp24 - tmp14) >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 10 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 10; ctr++) {
    final int wsBase = ctr * 8;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    z3 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    z3 = z3 << _constBits;
    z4 = workspace[wsBase + 4];
    z1 = z4 * fix(1.144122806, _constBits); /* c4 */
    z2 = z4 * fix(0.437016024, _constBits); /* c8 */
    tmp10 = z3 + z1;
    tmp11 = z3 - z2;

    tmp22 = z3 - ((z1 - z2) << 1); /* c0 = (c4-c8)*2 */

    z2 = workspace[wsBase + 2];
    z3 = workspace[wsBase + 6];

    z1 = (z2 + z3) * fix(0.831253876, _constBits); /* c6 */
    tmp12 = z1 + z2 * fix(0.513743148, _constBits); /* c2-c6 */
    tmp13 = z1 - z3 * fix(2.176250899, _constBits); /* c2+c6 */

    tmp20 = tmp10 + tmp12;
    tmp24 = tmp10 - tmp12;
    tmp21 = tmp11 + tmp13;
    tmp23 = tmp11 - tmp13;

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z3 = workspace[wsBase + 5];
    z3 = z3 << _constBits;
    z4 = workspace[wsBase + 7];

    tmp11 = z2 + z4;
    tmp13 = z2 - z4;

    tmp12 = tmp13 * fix(0.309016994, _constBits); /* (c3-c7)/2 */

    z2 = tmp11 * fix(0.951056516, _constBits); /* (c3+c7)/2 */
    z4 = z3 + tmp12;

    tmp10 = z1 * fix(1.396802247, _constBits) + z2 + z4; /* c1 */
    tmp14 = z1 * fix(0.221231742, _constBits) - z2 + z4; /* c9 */

    z2 = tmp11 * fix(0.587785252, _constBits); /* (c1-c9)/2 */
    z4 = z3 - tmp12 - (tmp13 << (_constBits - 1));

    tmp12 = ((z1 - tmp13) << _constBits) - z3;

    tmp11 = z1 * fix(1.260073511, _constBits) - z2 - z4; /* c3 */
    tmp13 = z1 * fix(0.642039522, _constBits) - z2 + z4; /* c7 */

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp20 + tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 9] = rangeLimitP(
      rl,
      rmask,
      (tmp20 - tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp21 + tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 8] = rangeLimitP(
      rl,
      rmask,
      (tmp21 - tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp22 + tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 7] = rangeLimitP(
      rl,
      rmask,
      (tmp22 - tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp23 + tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      (tmp23 - tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp24 + tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      (tmp24 - tmp14) >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 11x11 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing an 11x11 output block.
void jpegIdct11x11(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp10, tmp11, tmp12, tmp13, tmp14;
  int tmp20, tmp21, tmp22, tmp23, tmp24, tmp25;
  int z1, z2, z3, z4;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace9;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 8; ctr++) {
    /* Even part */

    tmp10 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    tmp10 = tmp10 << _constBits;
    /* Add fudge factor here for final descale. */
    tmp10 += 1 << (_constBits - pass1Bits - 1);

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );

    tmp20 = (z2 - z3) * fix(2.546640132, _constBits); /* c2+c4 */
    tmp23 = (z2 - z1) * fix(0.430815045, _constBits); /* c2-c6 */
    z4 = z1 + z3;
    tmp24 = z4 * (-fix(1.155664402, _constBits)); /* -(c2-c10) */
    z4 -= z2;
    tmp25 = tmp10 + z4 * fix(1.356927976, _constBits); /* c2 */
    tmp21 =
        tmp20 +
        tmp23 +
        tmp25 -
        z2 * fix(1.821790775, _constBits); /* c2+c4+c10-c6 */
    tmp20 += tmp25 + z3 * fix(2.115825087, _constBits); /* c4+c6 */
    tmp23 += tmp25 - z1 * fix(1.513598477, _constBits); /* c6+c8 */
    tmp24 += tmp25;
    tmp22 = tmp24 - z3 * fix(0.788749120, _constBits); /* c8+c10 */
    tmp24 +=
        z2 * fix(1.944413522, _constBits) - /* c2+c8 */
        z1 * fix(1.390975730, _constBits); /* c4+c10 */
    tmp25 = tmp10 - z4 * fix(1.414213562, _constBits); /* c0 */

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );

    tmp11 = z1 + z2;
    tmp14 = (tmp11 + z3 + z4) * fix(0.398430003, _constBits); /* c9 */
    tmp11 = tmp11 * fix(0.887983902, _constBits); /* c3-m9 */
    tmp12 = (z1 + z3) * fix(0.670361295, _constBits); /* c5-c9 */
    tmp13 = tmp14 + (z1 + z4) * fix(0.366151574, _constBits); /* c7-c9 */
    tmp10 =
        tmp11 +
        tmp12 +
        tmp13 -
        z1 * fix(0.923107866, _constBits); /* c7+c5+c3-c1-2*c9 */
    z1 = tmp14 - (z2 + z3) * fix(1.163011579, _constBits); /* c7+c9 */
    tmp11 += z1 + z2 * fix(2.073276588, _constBits); /* c1+c7+3*c9-c3 */
    tmp12 += z1 - z3 * fix(1.192193623, _constBits); /* c3+c5-c7-c9 */
    z1 = (z2 + z4) * (-fix(1.798248910, _constBits)); /* -(c1+c9) */
    tmp11 += z1;
    tmp13 += z1 + z4 * fix(2.102458632, _constBits); /* c1+c5+c9-c7 */
    tmp14 +=
        z2 * (-fix(1.467221301, _constBits)) + /* -(c5+c9) */
        z3 * fix(1.001388905, _constBits) - /* c1-c9 */
        z4 * fix(1.684843907, _constBits); /* c3+c9 */

    /* Final output stage */

    workspace[ctr + 8 * 0] = (tmp20 + tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 10] = (tmp20 - tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 1] = (tmp21 + tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 9] = (tmp21 - tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 2] = (tmp22 + tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 8] = (tmp22 - tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 3] = (tmp23 + tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 7] = (tmp23 - tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 4] = (tmp24 + tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 6] = (tmp24 - tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 5] = tmp25 >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 11 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 11; ctr++) {
    final int wsBase = ctr * 8;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    tmp10 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    tmp10 = tmp10 << _constBits;

    z1 = workspace[wsBase + 2];
    z2 = workspace[wsBase + 4];
    z3 = workspace[wsBase + 6];

    tmp20 = (z2 - z3) * fix(2.546640132, _constBits); /* c2+c4 */
    tmp23 = (z2 - z1) * fix(0.430815045, _constBits); /* c2-c6 */
    z4 = z1 + z3;
    tmp24 = z4 * (-fix(1.155664402, _constBits)); /* -(c2-c10) */
    z4 -= z2;
    tmp25 = tmp10 + z4 * fix(1.356927976, _constBits); /* c2 */
    tmp21 =
        tmp20 +
        tmp23 +
        tmp25 -
        z2 * fix(1.821790775, _constBits); /* c2+c4+c10-c6 */
    tmp20 += tmp25 + z3 * fix(2.115825087, _constBits); /* c4+c6 */
    tmp23 += tmp25 - z1 * fix(1.513598477, _constBits); /* c6+c8 */
    tmp24 += tmp25;
    tmp22 = tmp24 - z3 * fix(0.788749120, _constBits); /* c8+c10 */
    tmp24 +=
        z2 * fix(1.944413522, _constBits) - /* c2+c8 */
        z1 * fix(1.390975730, _constBits); /* c4+c10 */
    tmp25 = tmp10 - z4 * fix(1.414213562, _constBits); /* c0 */

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z3 = workspace[wsBase + 5];
    z4 = workspace[wsBase + 7];

    tmp11 = z1 + z2;
    tmp14 = (tmp11 + z3 + z4) * fix(0.398430003, _constBits); /* c9 */
    tmp11 = tmp11 * fix(0.887983902, _constBits); /* c3-c9 */
    tmp12 = (z1 + z3) * fix(0.670361295, _constBits); /* c5-c9 */
    tmp13 = tmp14 + (z1 + z4) * fix(0.366151574, _constBits); /* c7-c9 */
    tmp10 =
        tmp11 +
        tmp12 +
        tmp13 -
        z1 * fix(0.923107866, _constBits); /* c7+c5+c3-c1-2*c9 */
    z1 = tmp14 - (z2 + z3) * fix(1.163011579, _constBits); /* c7+c9 */
    tmp11 += z1 + z2 * fix(2.073276588, _constBits); /* c1+c7+3*c9-c3 */
    tmp12 += z1 - z3 * fix(1.192193623, _constBits); /* c3+c5-c7-c9 */
    z1 = (z2 + z4) * (-fix(1.798248910, _constBits)); /* -(c1+c9) */
    tmp11 += z1;
    tmp13 += z1 + z4 * fix(2.102458632, _constBits); /* c1+c5+c9-c7 */
    tmp14 +=
        z2 * (-fix(1.467221301, _constBits)) + /* -(c5+c9) */
        z3 * fix(1.001388905, _constBits) - /* c1-c9 */
        z4 * fix(1.684843907, _constBits); /* c3+c9 */

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp20 + tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 10] = rangeLimitP(
      rl,
      rmask,
      (tmp20 - tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp21 + tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 9] = rangeLimitP(
      rl,
      rmask,
      (tmp21 - tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp22 + tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 8] = rangeLimitP(
      rl,
      rmask,
      (tmp22 - tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp23 + tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 7] = rangeLimitP(
      rl,
      rmask,
      (tmp23 - tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp24 + tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      (tmp24 - tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      tmp25 >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 12x12 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 12x12 output block.
void jpegIdct12x12(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp10, tmp11, tmp12, tmp13, tmp14, tmp15;
  int tmp20, tmp21, tmp22, tmp23, tmp24, tmp25;
  int z1, z2, z3, z4;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace10;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 8; ctr++) {
    /* Even part */

    z3 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    z3 = z3 << _constBits;
    /* Add fudge factor here for final descale. */
    z3 += 1 << (_constBits - pass1Bits - 1);

    z4 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    z4 = z4 * fix(1.224744871, _constBits); /* c4 */

    tmp10 = z3 + z4;
    tmp11 = z3 - z4;

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z4 = z1 * fix(1.366025404, _constBits); /* c2 */
    z1 = z1 << _constBits;
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );
    z2 = z2 << _constBits;

    tmp12 = z1 - z2;

    tmp21 = z3 + tmp12;
    tmp24 = z3 - tmp12;

    tmp12 = z4 + z2;

    tmp20 = tmp10 + tmp12;
    tmp25 = tmp10 - tmp12;

    tmp12 = z4 - z1 - z2;

    tmp22 = tmp11 + tmp12;
    tmp23 = tmp11 - tmp12;

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );

    tmp11 = z2 * fix(1.306562965, _constBits); /* c3 */
    tmp14 = z2 * (-_fix0_541196100); /* -c9 */

    tmp10 = z1 + z3;
    tmp15 = (tmp10 + z4) * fix(0.860918669, _constBits); /* c7 */
    tmp12 = tmp15 + tmp10 * fix(0.261052384, _constBits); /* c5-c7 */
    tmp10 = tmp12 + tmp11 + z1 * fix(0.280143716, _constBits); /* c1-c5 */
    tmp13 = (z3 + z4) * (-fix(1.045510580, _constBits)); /* -(c7+c11) */
    tmp12 +=
        tmp13 + tmp14 - z3 * fix(1.478575242, _constBits); /* c1+c5-c7-c11 */
    tmp13 += tmp15 - tmp11 + z4 * fix(1.586706681, _constBits); /* c1+c11 */
    tmp15 +=
        tmp14 -
        z1 * fix(0.676326758, _constBits) - /* c7-c11 */
        z4 * fix(1.982889723, _constBits); /* c5+c7 */

    z1 -= z4;
    z2 -= z3;
    z3 = (z1 + z2) * _fix0_541196100; /* c9 */
    tmp11 = z3 + z1 * _fix0_765366865; /* c3-c9 */
    tmp14 = z3 - z2 * _fix1_847759065; /* c3+c9 */

    /* Final output stage */

    workspace[ctr + 8 * 0] = (tmp20 + tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 11] = (tmp20 - tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 1] = (tmp21 + tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 10] = (tmp21 - tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 2] = (tmp22 + tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 9] = (tmp22 - tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 3] = (tmp23 + tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 8] = (tmp23 - tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 4] = (tmp24 + tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 7] = (tmp24 - tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 5] = (tmp25 + tmp15) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 6] = (tmp25 - tmp15) >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 12 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 12; ctr++) {
    final int wsBase = ctr * 8;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    z3 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    z3 = z3 << _constBits;

    z4 = workspace[wsBase + 4];
    z4 = z4 * fix(1.224744871, _constBits); /* c4 */

    tmp10 = z3 + z4;
    tmp11 = z3 - z4;

    z1 = workspace[wsBase + 2];
    z4 = z1 * fix(1.366025404, _constBits); /* c2 */
    z1 = z1 << _constBits;
    z2 = workspace[wsBase + 6];
    z2 = z2 << _constBits;

    tmp12 = z1 - z2;

    tmp21 = z3 + tmp12;
    tmp24 = z3 - tmp12;

    tmp12 = z4 + z2;

    tmp20 = tmp10 + tmp12;
    tmp25 = tmp10 - tmp12;

    tmp12 = z4 - z1 - z2;

    tmp22 = tmp11 + tmp12;
    tmp23 = tmp11 - tmp12;

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z3 = workspace[wsBase + 5];
    z4 = workspace[wsBase + 7];

    tmp11 = z2 * fix(1.306562965, _constBits); /* c3 */
    tmp14 = z2 * (-_fix0_541196100); /* -c9 */

    tmp10 = z1 + z3;
    tmp15 = (tmp10 + z4) * fix(0.860918669, _constBits); /* c7 */
    tmp12 = tmp15 + tmp10 * fix(0.261052384, _constBits); /* c5-c7 */
    tmp10 = tmp12 + tmp11 + z1 * fix(0.280143716, _constBits); /* c1-c5 */
    tmp13 = (z3 + z4) * (-fix(1.045510580, _constBits)); /* -(c7+c11) */
    tmp12 +=
        tmp13 + tmp14 - z3 * fix(1.478575242, _constBits); /* c1+c5-c7-c11 */
    tmp13 += tmp15 - tmp11 + z4 * fix(1.586706681, _constBits); /* c1+c11 */
    tmp15 +=
        tmp14 -
        z1 * fix(0.676326758, _constBits) - /* c7-c11 */
        z4 * fix(1.982889723, _constBits); /* c5+c7 */

    z1 -= z4;
    z2 -= z3;
    z3 = (z1 + z2) * _fix0_541196100; /* c9 */
    tmp11 = z3 + z1 * _fix0_765366865; /* c3-c9 */
    tmp14 = z3 - z2 * _fix1_847759065; /* c3+c9 */

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp20 + tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 11] = rangeLimitP(
      rl,
      rmask,
      (tmp20 - tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp21 + tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 10] = rangeLimitP(
      rl,
      rmask,
      (tmp21 - tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp22 + tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 9] = rangeLimitP(
      rl,
      rmask,
      (tmp22 - tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp23 + tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 8] = rangeLimitP(
      rl,
      rmask,
      (tmp23 - tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp24 + tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 7] = rangeLimitP(
      rl,
      rmask,
      (tmp24 - tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      (tmp25 + tmp15) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      (tmp25 - tmp15) >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 13x13 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 13x13 output block.
void jpegIdct13x13(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp10, tmp11, tmp12, tmp13, tmp14, tmp15;
  int tmp20, tmp21, tmp22, tmp23, tmp24, tmp25, tmp26;
  int z1, z2, z3, z4;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace11;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 8; ctr++) {
    /* Even part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    z1 = z1 << _constBits;
    /* Add fudge factor here for final descale. */
    z1 += 1 << (_constBits - pass1Bits - 1);

    z2 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );

    tmp10 = z3 + z4;
    tmp11 = z3 - z4;

    tmp12 = tmp10 * fix(1.155388986, _constBits); /* (c4+c6)/2 */
    tmp13 = tmp11 * fix(0.096834934, _constBits) + z1; /* (c4-c6)/2 */

    tmp20 = z2 * fix(1.373119086, _constBits) + tmp12 + tmp13; /* c2 */
    tmp22 = z2 * fix(0.501487041, _constBits) - tmp12 + tmp13; /* c10 */

    tmp12 = tmp10 * fix(0.316450131, _constBits); /* (c8-c12)/2 */
    tmp13 = tmp11 * fix(0.486914739, _constBits) + z1; /* (c8+c12)/2 */

    tmp21 = z2 * fix(1.058554052, _constBits) - tmp12 + tmp13; /* c6 */
    tmp25 = z2 * (-fix(1.252223920, _constBits)) + tmp12 + tmp13; /* c4 */

    tmp12 = tmp10 * fix(0.435816023, _constBits); /* (c2-c10)/2 */
    tmp13 = tmp11 * fix(0.937303064, _constBits) - z1; /* (c2+c10)/2 */

    tmp23 = z2 * (-fix(0.170464608, _constBits)) - tmp12 - tmp13; /* c12 */
    tmp24 = z2 * (-fix(0.803364869, _constBits)) + tmp12 - tmp13; /* c8 */

    tmp26 = (tmp11 - z2) * fix(1.414213562, _constBits) + z1; /* c0 */

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );

    tmp11 = (z1 + z2) * fix(1.322312651, _constBits); /* c3 */
    tmp12 = (z1 + z3) * fix(1.163874945, _constBits); /* c5 */
    tmp15 = z1 + z4;
    tmp13 = tmp15 * fix(0.937797057, _constBits); /* c7 */
    tmp10 =
        tmp11 +
        tmp12 +
        tmp13 -
        z1 * fix(2.020082300, _constBits); /* c7+c5+c3-c1 */
    tmp14 = (z2 + z3) * (-fix(0.338443458, _constBits)); /* -c11 */
    tmp11 += tmp14 + z2 * fix(0.837223564, _constBits); /* c5+c9+c11-c3 */
    tmp12 += tmp14 - z3 * fix(1.572116027, _constBits); /* c1+c5-c9-c11 */
    tmp14 = (z2 + z4) * (-fix(1.163874945, _constBits)); /* -c5 */
    tmp11 += tmp14;
    tmp13 += tmp14 + z4 * fix(2.205608352, _constBits); /* c3+c5+c9-c7 */
    tmp14 = (z3 + z4) * (-fix(0.657217813, _constBits)); /* -c9 */
    tmp12 += tmp14;
    tmp13 += tmp14;
    tmp15 = tmp15 * fix(0.338443458, _constBits); /* c11 */
    tmp14 =
        tmp15 +
        z1 * fix(0.318774355, _constBits) - /* c9-c11 */
        z2 * fix(0.466105296, _constBits); /* c1-c7 */
    z1 = (z3 - z2) * fix(0.937797057, _constBits); /* c7 */
    tmp14 += z1;
    tmp15 +=
        z1 +
        z3 * fix(0.384515595, _constBits) - /* c3-c7 */
        z4 * fix(1.742345811, _constBits); /* c1+c11 */

    /* Final output stage */

    workspace[ctr + 8 * 0] = (tmp20 + tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 12] = (tmp20 - tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 1] = (tmp21 + tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 11] = (tmp21 - tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 2] = (tmp22 + tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 10] = (tmp22 - tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 3] = (tmp23 + tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 9] = (tmp23 - tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 4] = (tmp24 + tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 8] = (tmp24 - tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 5] = (tmp25 + tmp15) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 7] = (tmp25 - tmp15) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 6] = tmp26 >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 13 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 13; ctr++) {
    final int wsBase = ctr * 8;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    z1 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    z1 = z1 << _constBits;

    z2 = workspace[wsBase + 2];
    z3 = workspace[wsBase + 4];
    z4 = workspace[wsBase + 6];

    tmp10 = z3 + z4;
    tmp11 = z3 - z4;

    tmp12 = tmp10 * fix(1.155388986, _constBits); /* (c4+c6)/2 */
    tmp13 = tmp11 * fix(0.096834934, _constBits) + z1; /* (c4-c6)/2 */

    tmp20 = z2 * fix(1.373119086, _constBits) + tmp12 + tmp13; /* c2 */
    tmp22 = z2 * fix(0.501487041, _constBits) - tmp12 + tmp13; /* c10 */

    tmp12 = tmp10 * fix(0.316450131, _constBits); /* (c8-c12)/2 */
    tmp13 = tmp11 * fix(0.486914739, _constBits) + z1; /* (c8+c12)/2 */

    tmp21 = z2 * fix(1.058554052, _constBits) - tmp12 + tmp13; /* c6 */
    tmp25 = z2 * (-fix(1.252223920, _constBits)) + tmp12 + tmp13; /* c4 */

    tmp12 = tmp10 * fix(0.435816023, _constBits); /* (c2-c10)/2 */
    tmp13 = tmp11 * fix(0.937303064, _constBits) - z1; /* (c2+c10)/2 */

    tmp23 = z2 * (-fix(0.170464608, _constBits)) - tmp12 - tmp13; /* c12 */
    tmp24 = z2 * (-fix(0.803364869, _constBits)) + tmp12 - tmp13; /* c8 */

    tmp26 = (tmp11 - z2) * fix(1.414213562, _constBits) + z1; /* c0 */

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z3 = workspace[wsBase + 5];
    z4 = workspace[wsBase + 7];

    tmp11 = (z1 + z2) * fix(1.322312651, _constBits); /* c3 */
    tmp12 = (z1 + z3) * fix(1.163874945, _constBits); /* c5 */
    tmp15 = z1 + z4;
    tmp13 = tmp15 * fix(0.937797057, _constBits); /* c7 */
    tmp10 =
        tmp11 +
        tmp12 +
        tmp13 -
        z1 * fix(2.020082300, _constBits); /* c7+c5+c3-c1 */
    tmp14 = (z2 + z3) * (-fix(0.338443458, _constBits)); /* -c11 */
    tmp11 += tmp14 + z2 * fix(0.837223564, _constBits); /* c5+c9+c11-c3 */
    tmp12 += tmp14 - z3 * fix(1.572116027, _constBits); /* c1+c5-c9-c11 */
    tmp14 = (z2 + z4) * (-fix(1.163874945, _constBits)); /* -c5 */
    tmp11 += tmp14;
    tmp13 += tmp14 + z4 * fix(2.205608352, _constBits); /* c3+c5+c9-c7 */
    tmp14 = (z3 + z4) * (-fix(0.657217813, _constBits)); /* -c9 */
    tmp12 += tmp14;
    tmp13 += tmp14;
    tmp15 = tmp15 * fix(0.338443458, _constBits); /* c11 */
    tmp14 =
        tmp15 +
        z1 * fix(0.318774355, _constBits) - /* c9-c11 */
        z2 * fix(0.466105296, _constBits); /* c1-c7 */
    z1 = (z3 - z2) * fix(0.937797057, _constBits); /* c7 */
    tmp14 += z1;
    tmp15 +=
        z1 +
        z3 * fix(0.384515595, _constBits) - /* c3-c7 */
        z4 * fix(1.742345811, _constBits); /* c1+c11 */

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp20 + tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 12] = rangeLimitP(
      rl,
      rmask,
      (tmp20 - tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp21 + tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 11] = rangeLimitP(
      rl,
      rmask,
      (tmp21 - tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp22 + tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 10] = rangeLimitP(
      rl,
      rmask,
      (tmp22 - tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp23 + tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 9] = rangeLimitP(
      rl,
      rmask,
      (tmp23 - tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp24 + tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 8] = rangeLimitP(
      rl,
      rmask,
      (tmp24 - tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      (tmp25 + tmp15) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 7] = rangeLimitP(
      rl,
      rmask,
      (tmp25 - tmp15) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      tmp26 >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 14x14 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 14x14 output block.
void jpegIdct14x14(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp10, tmp11, tmp12, tmp13, tmp14, tmp15, tmp16;
  int tmp20, tmp21, tmp22, tmp23, tmp24, tmp25, tmp26;
  int z1, z2, z3, z4;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace12;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 8; ctr++) {
    /* Even part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    z1 = z1 << _constBits;
    /* Add fudge factor here for final descale. */
    z1 += 1 << (_constBits - pass1Bits - 1);
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    z2 = z4 * fix(1.274162392, _constBits); /* c4 */
    z3 = z4 * fix(0.314692123, _constBits); /* c12 */
    z4 = z4 * fix(0.881747734, _constBits); /* c8 */

    tmp10 = z1 + z2;
    tmp11 = z1 + z3;
    tmp12 = z1 - z4;

    tmp23 =
        (z1 - ((z2 + z3 - z4) << 1)) >>
        (_constBits - pass1Bits); /* c0 = (c4+c12-c8)*2 */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );

    z3 = (z1 + z2) * fix(1.105676686, _constBits); /* c6 */

    tmp13 = z3 + z1 * fix(0.273079590, _constBits); /* c2-c6 */
    tmp14 = z3 - z2 * fix(1.719280954, _constBits); /* c6+c10 */
    tmp15 =
        z1 * fix(0.613604268, _constBits) - /* c10 */
        z2 * fix(1.378756276, _constBits); /* c2 */

    tmp20 = tmp10 + tmp13;
    tmp26 = tmp10 - tmp13;
    tmp21 = tmp11 + tmp14;
    tmp25 = tmp11 - tmp14;
    tmp22 = tmp12 + tmp15;
    tmp24 = tmp12 - tmp15;

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );
    tmp13 = z4 << _constBits;

    tmp14 = z1 + z3;
    tmp11 = (z1 + z2) * fix(1.334852607, _constBits); /* c3 */
    tmp12 = tmp14 * fix(1.197448846, _constBits); /* c5 */
    tmp10 =
        tmp11 +
        tmp12 +
        tmp13 -
        z1 * fix(1.126980169, _constBits); /* c3+c5-c1 */
    tmp14 = tmp14 * fix(0.752406978, _constBits); /* c9 */
    tmp16 = tmp14 - z1 * fix(1.061150426, _constBits); /* c9+c11-c13 */
    z1 -= z2;
    tmp15 = z1 * fix(0.467085129, _constBits) - tmp13; /* c11 */
    tmp16 += tmp15;
    z1 += z4;
    z4 = (z2 + z3) * (-fix(0.158341681, _constBits)) - tmp13; /* -c13 */
    tmp11 += z4 - z2 * fix(0.424103948, _constBits); /* c3-c9-c13 */
    tmp12 += z4 - z3 * fix(2.373959773, _constBits); /* c3+c5-c13 */
    z4 = (z3 - z2) * fix(1.405321284, _constBits); /* c1 */
    tmp14 += z4 + tmp13 - z3 * fix(1.6906431334, _constBits); /* c1+c9-c11 */
    tmp15 += z4 + z2 * fix(0.674957567, _constBits); /* c1+c11-c5 */

    tmp13 = (z1 - z3) << pass1Bits;

    /* Final output stage */

    workspace[ctr + 8 * 0] = (tmp20 + tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 13] = (tmp20 - tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 1] = (tmp21 + tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 12] = (tmp21 - tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 2] = (tmp22 + tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 11] = (tmp22 - tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 3] = tmp23 + tmp13;
    workspace[ctr + 8 * 10] = tmp23 - tmp13;
    workspace[ctr + 8 * 4] = (tmp24 + tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 9] = (tmp24 - tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 5] = (tmp25 + tmp15) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 8] = (tmp25 - tmp15) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 6] = (tmp26 + tmp16) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 7] = (tmp26 - tmp16) >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 14 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 14; ctr++) {
    final int wsBase = ctr * 8;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    z1 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    z1 = z1 << _constBits;
    z4 = workspace[wsBase + 4];
    z2 = z4 * fix(1.274162392, _constBits); /* c4 */
    z3 = z4 * fix(0.314692123, _constBits); /* c12 */
    z4 = z4 * fix(0.881747734, _constBits); /* c8 */

    tmp10 = z1 + z2;
    tmp11 = z1 + z3;
    tmp12 = z1 - z4;

    tmp23 = z1 - ((z2 + z3 - z4) << 1); /* c0 = (c4+c12-c8)*2 */

    z1 = workspace[wsBase + 2];
    z2 = workspace[wsBase + 6];

    z3 = (z1 + z2) * fix(1.105676686, _constBits); /* c6 */

    tmp13 = z3 + z1 * fix(0.273079590, _constBits); /* c2-c6 */
    tmp14 = z3 - z2 * fix(1.719280954, _constBits); /* c6+c10 */
    tmp15 =
        z1 * fix(0.613604268, _constBits) - /* c10 */
        z2 * fix(1.378756276, _constBits); /* c2 */

    tmp20 = tmp10 + tmp13;
    tmp26 = tmp10 - tmp13;
    tmp21 = tmp11 + tmp14;
    tmp25 = tmp11 - tmp14;
    tmp22 = tmp12 + tmp15;
    tmp24 = tmp12 - tmp15;

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z3 = workspace[wsBase + 5];
    z4 = workspace[wsBase + 7];
    z4 = z4 << _constBits;

    tmp14 = z1 + z3;
    tmp11 = (z1 + z2) * fix(1.334852607, _constBits); /* c3 */
    tmp12 = tmp14 * fix(1.197448846, _constBits); /* c5 */
    tmp10 =
        tmp11 + tmp12 + z4 - z1 * fix(1.126980169, _constBits); /* c3+c5-c1 */
    tmp14 = tmp14 * fix(0.752406978, _constBits); /* c9 */
    tmp16 = tmp14 - z1 * fix(1.061150426, _constBits); /* c9+c11-c13 */
    z1 -= z2;
    tmp15 = z1 * fix(0.467085129, _constBits) - z4; /* c11 */
    tmp16 += tmp15;
    tmp13 = (z2 + z3) * (-fix(0.158341681, _constBits)) - z4; /* -c13 */
    tmp11 += tmp13 - z2 * fix(0.424103948, _constBits); /* c3-c9-c13 */
    tmp12 += tmp13 - z3 * fix(2.373959773, _constBits); /* c3+c5-c13 */
    tmp13 = (z3 - z2) * fix(1.405321284, _constBits); /* c1 */
    tmp14 += tmp13 + z4 - z3 * fix(1.6906431334, _constBits); /* c1+c9-c11 */
    tmp15 += tmp13 + z2 * fix(0.674957567, _constBits); /* c1+c11-c5 */

    tmp13 = ((z1 - z3) << _constBits) + z4;

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp20 + tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 13] = rangeLimitP(
      rl,
      rmask,
      (tmp20 - tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp21 + tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 12] = rangeLimitP(
      rl,
      rmask,
      (tmp21 - tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp22 + tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 11] = rangeLimitP(
      rl,
      rmask,
      (tmp22 - tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp23 + tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 10] = rangeLimitP(
      rl,
      rmask,
      (tmp23 - tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp24 + tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 9] = rangeLimitP(
      rl,
      rmask,
      (tmp24 - tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      (tmp25 + tmp15) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 8] = rangeLimitP(
      rl,
      rmask,
      (tmp25 - tmp15) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      (tmp26 + tmp16) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 7] = rangeLimitP(
      rl,
      rmask,
      (tmp26 - tmp16) >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 15x15 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 15x15 output block.
void jpegIdct15x15(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp10, tmp11, tmp12, tmp13, tmp14, tmp15, tmp16;
  int tmp20, tmp21, tmp22, tmp23, tmp24, tmp25, tmp26, tmp27;
  int z1, z2, z3, z4;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace13;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 8; ctr++) {
    /* Even part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    z1 = z1 << _constBits;
    /* Add fudge factor here for final descale. */
    z1 += 1 << (_constBits - pass1Bits - 1);

    z2 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );

    tmp10 = z4 * fix(0.437016024, _constBits); /* c12 */
    tmp11 = z4 * fix(1.144122806, _constBits); /* c6 */

    tmp12 = z1 - tmp10;
    tmp13 = z1 + tmp11;
    z1 -= (tmp11 - tmp10) << 1; /* c0 = (c6-c12)*2 */

    z4 = z2 - z3;
    z3 += z2;
    tmp10 = z3 * fix(1.337628990, _constBits); /* (c2+c4)/2 */
    tmp11 = z4 * fix(0.045680613, _constBits); /* (c2-c4)/2 */
    z2 = z2 * fix(1.439773946, _constBits); /* c4+c14 */

    tmp20 = tmp13 + tmp10 + tmp11;
    tmp23 = tmp12 - tmp10 + tmp11 + z2;

    tmp10 = z3 * fix(0.547059574, _constBits); /* (c8+c14)/2 */
    tmp11 = z4 * fix(0.399234004, _constBits); /* (c8-c14)/2 */

    tmp25 = tmp13 - tmp10 - tmp11;
    tmp26 = tmp12 + tmp10 - tmp11 - z2;

    tmp10 = z3 * fix(0.790569415, _constBits); /* (c6+c12)/2 */
    tmp11 = z4 * fix(0.353553391, _constBits); /* (c6-c12)/2 */

    tmp21 = tmp12 + tmp10 + tmp11;
    tmp24 = tmp13 - tmp10 + tmp11;
    tmp11 += tmp11;
    tmp22 = z1 + tmp11; /* c10 = c6-c12 */
    tmp27 = z1 - tmp11 - tmp11; /* c0 = (c6-c12)*2 */

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    z3 = z4 * fix(1.224744871, _constBits); /* c5 */
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );

    tmp13 = z2 - z4;
    tmp15 = (z1 + tmp13) * fix(0.831253876, _constBits); /* c9 */
    tmp11 = tmp15 + z1 * fix(0.513743148, _constBits); /* c3-c9 */
    tmp14 = tmp15 - tmp13 * fix(2.176250899, _constBits); /* c3+c9 */

    tmp13 = z2 * (-fix(0.831253876, _constBits)); /* -c9 */
    tmp15 = z2 * (-fix(1.344997024, _constBits)); /* -c3 */
    z2 = z1 - z4;
    tmp12 = z3 + z2 * fix(1.406466353, _constBits); /* c1 */

    tmp10 = tmp12 + z4 * fix(2.457431844, _constBits) - tmp15; /* c1+c7 */
    tmp16 = tmp12 - z1 * fix(1.112434820, _constBits) + tmp13; /* c1-c13 */
    tmp12 = z2 * fix(1.224744871, _constBits) - z3; /* c5 */
    z2 = (z1 + z4) * fix(0.575212477, _constBits); /* c11 */
    tmp13 += z2 + z1 * fix(0.475753014, _constBits) - z3; /* c7-c11 */
    tmp15 += z2 - z4 * fix(0.869244010, _constBits) + z3; /* c11+c13 */

    /* Final output stage */

    workspace[ctr + 8 * 0] = (tmp20 + tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 14] = (tmp20 - tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 1] = (tmp21 + tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 13] = (tmp21 - tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 2] = (tmp22 + tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 12] = (tmp22 - tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 3] = (tmp23 + tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 11] = (tmp23 - tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 4] = (tmp24 + tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 10] = (tmp24 - tmp14) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 5] = (tmp25 + tmp15) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 9] = (tmp25 - tmp15) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 6] = (tmp26 + tmp16) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 8] = (tmp26 - tmp16) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 7] = tmp27 >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 15 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 15; ctr++) {
    final int wsBase = ctr * 8;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    z1 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    z1 = z1 << _constBits;

    z2 = workspace[wsBase + 2];
    z3 = workspace[wsBase + 4];
    z4 = workspace[wsBase + 6];

    tmp10 = z4 * fix(0.437016024, _constBits); /* c12 */
    tmp11 = z4 * fix(1.144122806, _constBits); /* c6 */

    tmp12 = z1 - tmp10;
    tmp13 = z1 + tmp11;
    z1 -= (tmp11 - tmp10) << 1; /* c0 = (c6-c12)*2 */

    z4 = z2 - z3;
    z3 += z2;
    tmp10 = z3 * fix(1.337628990, _constBits); /* (c2+c4)/2 */
    tmp11 = z4 * fix(0.045680613, _constBits); /* (c2-c4)/2 */
    z2 = z2 * fix(1.439773946, _constBits); /* c4+c14 */

    tmp20 = tmp13 + tmp10 + tmp11;
    tmp23 = tmp12 - tmp10 + tmp11 + z2;

    tmp10 = z3 * fix(0.547059574, _constBits); /* (c8+c14)/2 */
    tmp11 = z4 * fix(0.399234004, _constBits); /* (c8-c14)/2 */

    tmp25 = tmp13 - tmp10 - tmp11;
    tmp26 = tmp12 + tmp10 - tmp11 - z2;

    tmp10 = z3 * fix(0.790569415, _constBits); /* (c6+c12)/2 */
    tmp11 = z4 * fix(0.353553391, _constBits); /* (c6-c12)/2 */

    tmp21 = tmp12 + tmp10 + tmp11;
    tmp24 = tmp13 - tmp10 + tmp11;
    tmp11 += tmp11;
    tmp22 = z1 + tmp11; /* c10 = c6-c12 */
    tmp27 = z1 - tmp11 - tmp11; /* c0 = (c6-c12)*2 */

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z4 = workspace[wsBase + 5];
    z3 = z4 * fix(1.224744871, _constBits); /* c5 */
    z4 = workspace[wsBase + 7];

    tmp13 = z2 - z4;
    tmp15 = (z1 + tmp13) * fix(0.831253876, _constBits); /* c9 */
    tmp11 = tmp15 + z1 * fix(0.513743148, _constBits); /* c3-c9 */
    tmp14 = tmp15 - tmp13 * fix(2.176250899, _constBits); /* c3+c9 */

    tmp13 = z2 * (-fix(0.831253876, _constBits)); /* -c9 */
    tmp15 = z2 * (-fix(1.344997024, _constBits)); /* -c3 */
    z2 = z1 - z4;
    tmp12 = z3 + z2 * fix(1.406466353, _constBits); /* c1 */

    tmp10 = tmp12 + z4 * fix(2.457431844, _constBits) - tmp15; /* c1+c7 */
    tmp16 = tmp12 - z1 * fix(1.112434820, _constBits) + tmp13; /* c1-c13 */
    tmp12 = z2 * fix(1.224744871, _constBits) - z3; /* c5 */
    z2 = (z1 + z4) * fix(0.575212477, _constBits); /* c11 */
    tmp13 += z2 + z1 * fix(0.475753014, _constBits) - z3; /* c7-c11 */
    tmp15 += z2 - z4 * fix(0.869244010, _constBits) + z3; /* c11+c13 */

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp20 + tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 14] = rangeLimitP(
      rl,
      rmask,
      (tmp20 - tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp21 + tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 13] = rangeLimitP(
      rl,
      rmask,
      (tmp21 - tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp22 + tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 12] = rangeLimitP(
      rl,
      rmask,
      (tmp22 - tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp23 + tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 11] = rangeLimitP(
      rl,
      rmask,
      (tmp23 - tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp24 + tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 10] = rangeLimitP(
      rl,
      rmask,
      (tmp24 - tmp14) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      (tmp25 + tmp15) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 9] = rangeLimitP(
      rl,
      rmask,
      (tmp25 - tmp15) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      (tmp26 + tmp16) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 8] = rangeLimitP(
      rl,
      rmask,
      (tmp26 - tmp16) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 7] = rangeLimitP(
      rl,
      rmask,
      tmp27 >> (_constBits + pass1Bits + 3),
    );
  }
}

// ============================================================
// 16x16 IDCT
// ============================================================

/// Perform dequantization and inverse DCT, producing a 16x16 output block.
void jpegIdct16x16(
  List<int> coefBlock,
  List<int> quantTable,
  List<List<int>> outputBuf,
  int outputCol,
) {
  // Hoist the per-invocation precision context into locals: the
  // module-level values are mutable globals and per-sample reads of
  // them cost measurably (see jidct_islow for the const-specialized
  // treatment of the full-size kernel).
  final int pass1Bits = currentPass1Bits;
  final Uint16List rl = currentRangeLimitTbl;
  final int rmask = currentRangeMask;
  int tmp0, tmp1, tmp2, tmp3, tmp10, tmp11, tmp12, tmp13;
  int tmp20, tmp21, tmp22, tmp23, tmp24, tmp25, tmp26, tmp27;
  int z1, z2, z3, z4;

  // Reused across calls; safe because Dart isolates are single-threaded
  // and every entry read below is written first (C uses a stack array).
  final Int32List workspace = _workspace14;

  /* Pass 1: process columns from input, store into work array. */

  for (int ctr = 0; ctr < 8; ctr++) {
    /* Even part */

    tmp0 = _dequantize(
      coefBlock[ctr + dctSize * 0],
      quantTable[ctr + dctSize * 0],
    );
    tmp0 = tmp0 << _constBits;
    /* Add fudge factor here for final descale. */
    tmp0 += 1 << (_constBits - pass1Bits - 1);

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 4],
      quantTable[ctr + dctSize * 4],
    );
    tmp1 = z1 * fix(1.306562965, _constBits); /* c4[16] = c2[8] */
    tmp2 = z1 * _fix0_541196100; /* c12[16] = c6[8] */

    tmp10 = tmp0 + tmp1;
    tmp11 = tmp0 - tmp1;
    tmp12 = tmp0 + tmp2;
    tmp13 = tmp0 - tmp2;

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 2],
      quantTable[ctr + dctSize * 2],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 6],
      quantTable[ctr + dctSize * 6],
    );
    z3 = z1 - z2;
    z4 = z3 * fix(0.275899379, _constBits); /* c14[16] = c7[8] */
    z3 = z3 * fix(1.387039845, _constBits); /* c2[16] = c1[8] */

    tmp0 = z3 + z2 * _fix2_562915447; /* (c6+c2)[16] = (c3+c1)[8] */
    tmp1 = z4 + z1 * _fix0_899976223; /* (c6-c14)[16] = (c3-c7)[8] */
    tmp2 =
        z3 - z1 * fix(0.601344887, _constBits); /* (c2-c10)[16] = (c1-c5)[8] */
    tmp3 = z4 - z2 * _fix0_509795579; /* (c10-c14)[16] = (c5-c7)[8] */

    tmp20 = tmp10 + tmp0;
    tmp27 = tmp10 - tmp0;
    tmp21 = tmp12 + tmp1;
    tmp26 = tmp12 - tmp1;
    tmp22 = tmp13 + tmp2;
    tmp25 = tmp13 - tmp2;
    tmp23 = tmp11 + tmp3;
    tmp24 = tmp11 - tmp3;

    /* Odd part */

    z1 = _dequantize(
      coefBlock[ctr + dctSize * 1],
      quantTable[ctr + dctSize * 1],
    );
    z2 = _dequantize(
      coefBlock[ctr + dctSize * 3],
      quantTable[ctr + dctSize * 3],
    );
    z3 = _dequantize(
      coefBlock[ctr + dctSize * 5],
      quantTable[ctr + dctSize * 5],
    );
    z4 = _dequantize(
      coefBlock[ctr + dctSize * 7],
      quantTable[ctr + dctSize * 7],
    );

    tmp11 = z1 + z3;

    tmp1 = (z1 + z2) * fix(1.353318001, _constBits); /* c3 */
    tmp2 = tmp11 * fix(1.247225013, _constBits); /* c5 */
    tmp3 = (z1 + z4) * fix(1.093201867, _constBits); /* c7 */
    tmp10 = (z1 - z4) * fix(0.897167586, _constBits); /* c9 */
    tmp11 = tmp11 * fix(0.666655658, _constBits); /* c11 */
    tmp12 = (z1 - z2) * fix(0.410524528, _constBits); /* c13 */
    tmp0 =
        tmp1 +
        tmp2 +
        tmp3 -
        z1 * fix(2.286341144, _constBits); /* c7+c5+c3-c1 */
    tmp13 =
        tmp10 +
        tmp11 +
        tmp12 -
        z1 * fix(1.835730603, _constBits); /* c9+c11+c13-c15 */
    z1 = (z2 + z3) * fix(0.138617169, _constBits); /* c15 */
    tmp1 += z1 + z2 * fix(0.071888074, _constBits); /* c9+c11-c3-c15 */
    tmp2 += z1 - z3 * fix(1.125726048, _constBits); /* c5+c7+c15-c3 */
    z1 = (z3 - z2) * fix(1.407403738, _constBits); /* c1 */
    tmp11 += z1 - z3 * fix(0.766367282, _constBits); /* c1+c11-c9-c13 */
    tmp12 += z1 + z2 * fix(1.971951411, _constBits); /* c1+c5+c13-c7 */
    z2 += z4;
    z1 = z2 * (-fix(0.666655658, _constBits)); /* -c11 */
    tmp1 += z1;
    tmp3 += z1 + z4 * fix(1.065388962, _constBits); /* c3+c11+c15-c7 */
    z2 = z2 * (-fix(1.247225013, _constBits)); /* -c5 */
    tmp10 += z2 + z4 * fix(3.141271809, _constBits); /* c1+c5+c9-c13 */
    tmp12 += z2;
    z2 = (z3 + z4) * (-fix(1.353318001, _constBits)); /* -c3 */
    tmp2 += z2;
    tmp3 += z2;
    z2 = (z4 - z3) * fix(0.410524528, _constBits); /* c13 */
    tmp10 += z2;
    tmp11 += z2;

    /* Final output stage */

    workspace[ctr + 8 * 0] = (tmp20 + tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 15] = (tmp20 - tmp0) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 1] = (tmp21 + tmp1) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 14] = (tmp21 - tmp1) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 2] = (tmp22 + tmp2) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 13] = (tmp22 - tmp2) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 3] = (tmp23 + tmp3) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 12] = (tmp23 - tmp3) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 4] = (tmp24 + tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 11] = (tmp24 - tmp10) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 5] = (tmp25 + tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 10] = (tmp25 - tmp11) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 6] = (tmp26 + tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 9] = (tmp26 - tmp12) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 7] = (tmp27 + tmp13) >> (_constBits - pass1Bits);
    workspace[ctr + 8 * 8] = (tmp27 - tmp13) >> (_constBits - pass1Bits);
  }

  /* Pass 2: process 16 rows from work array, store into output array. */

  for (int ctr = 0; ctr < 16; ctr++) {
    final int wsBase = ctr * 8;
    final List<int> outptr = outputBuf[ctr];

    /* Even part */

    /* Add fudge factor here for final descale. */
    tmp0 = workspace[wsBase + 0] + (1 << (pass1Bits + 2));
    tmp0 = tmp0 << _constBits;

    z1 = workspace[wsBase + 4];
    tmp1 = z1 * fix(1.306562965, _constBits); /* c4[16] = c2[8] */
    tmp2 = z1 * _fix0_541196100; /* c12[16] = c6[8] */

    tmp10 = tmp0 + tmp1;
    tmp11 = tmp0 - tmp1;
    tmp12 = tmp0 + tmp2;
    tmp13 = tmp0 - tmp2;

    z1 = workspace[wsBase + 2];
    z2 = workspace[wsBase + 6];
    z3 = z1 - z2;
    z4 = z3 * fix(0.275899379, _constBits); /* c14[16] = c7[8] */
    z3 = z3 * fix(1.387039845, _constBits); /* c2[16] = c1[8] */

    tmp0 = z3 + z2 * _fix2_562915447; /* (c6+c2)[16] = (c3+c1)[8] */
    tmp1 = z4 + z1 * _fix0_899976223; /* (c6-c14)[16] = (c3-c7)[8] */
    tmp2 =
        z3 - z1 * fix(0.601344887, _constBits); /* (c2-c10)[16] = (c1-c5)[8] */
    tmp3 = z4 - z2 * _fix0_509795579; /* (c10-c14)[16] = (c5-c7)[8] */

    tmp20 = tmp10 + tmp0;
    tmp27 = tmp10 - tmp0;
    tmp21 = tmp12 + tmp1;
    tmp26 = tmp12 - tmp1;
    tmp22 = tmp13 + tmp2;
    tmp25 = tmp13 - tmp2;
    tmp23 = tmp11 + tmp3;
    tmp24 = tmp11 - tmp3;

    /* Odd part */

    z1 = workspace[wsBase + 1];
    z2 = workspace[wsBase + 3];
    z3 = workspace[wsBase + 5];
    z4 = workspace[wsBase + 7];

    tmp11 = z1 + z3;

    tmp1 = (z1 + z2) * fix(1.353318001, _constBits); /* c3 */
    tmp2 = tmp11 * fix(1.247225013, _constBits); /* c5 */
    tmp3 = (z1 + z4) * fix(1.093201867, _constBits); /* c7 */
    tmp10 = (z1 - z4) * fix(0.897167586, _constBits); /* c9 */
    tmp11 = tmp11 * fix(0.666655658, _constBits); /* c11 */
    tmp12 = (z1 - z2) * fix(0.410524528, _constBits); /* c13 */
    tmp0 =
        tmp1 +
        tmp2 +
        tmp3 -
        z1 * fix(2.286341144, _constBits); /* c7+c5+c3-c1 */
    tmp13 =
        tmp10 +
        tmp11 +
        tmp12 -
        z1 * fix(1.835730603, _constBits); /* c9+c11+c13-c15 */
    z1 = (z2 + z3) * fix(0.138617169, _constBits); /* c15 */
    tmp1 += z1 + z2 * fix(0.071888074, _constBits); /* c9+c11-c3-c15 */
    tmp2 += z1 - z3 * fix(1.125726048, _constBits); /* c5+c7+c15-c3 */
    z1 = (z3 - z2) * fix(1.407403738, _constBits); /* c1 */
    tmp11 += z1 - z3 * fix(0.766367282, _constBits); /* c1+c11-b9-c13 */
    tmp12 += z1 + z2 * fix(1.971951411, _constBits); /* c1+c5+c13-c7 */
    z2 += z4;
    z1 = z2 * (-fix(0.666655658, _constBits)); /* -c11 */
    tmp1 += z1;
    tmp3 += z1 + z4 * fix(1.065388962, _constBits); /* c3+c11+c15-c7 */
    z2 = z2 * (-fix(1.247225013, _constBits)); /* -c5 */
    tmp10 += z2 + z4 * fix(3.141271809, _constBits); /* c1+c5+c9-c13 */
    tmp12 += z2;
    z2 = (z3 + z4) * (-fix(1.353318001, _constBits)); /* -c3 */
    tmp2 += z2;
    tmp3 += z2;
    z2 = (z4 - z3) * fix(0.410524528, _constBits); /* c13 */
    tmp10 += z2;
    tmp11 += z2;

    /* Final output stage */

    outptr[outputCol + 0] = rangeLimitP(
      rl,
      rmask,
      (tmp20 + tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 15] = rangeLimitP(
      rl,
      rmask,
      (tmp20 - tmp0) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 1] = rangeLimitP(
      rl,
      rmask,
      (tmp21 + tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 14] = rangeLimitP(
      rl,
      rmask,
      (tmp21 - tmp1) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 2] = rangeLimitP(
      rl,
      rmask,
      (tmp22 + tmp2) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 13] = rangeLimitP(
      rl,
      rmask,
      (tmp22 - tmp2) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 3] = rangeLimitP(
      rl,
      rmask,
      (tmp23 + tmp3) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 12] = rangeLimitP(
      rl,
      rmask,
      (tmp23 - tmp3) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 4] = rangeLimitP(
      rl,
      rmask,
      (tmp24 + tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 11] = rangeLimitP(
      rl,
      rmask,
      (tmp24 - tmp10) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 5] = rangeLimitP(
      rl,
      rmask,
      (tmp25 + tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 10] = rangeLimitP(
      rl,
      rmask,
      (tmp25 - tmp11) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 6] = rangeLimitP(
      rl,
      rmask,
      (tmp26 + tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 9] = rangeLimitP(
      rl,
      rmask,
      (tmp26 - tmp12) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 7] = rangeLimitP(
      rl,
      rmask,
      (tmp27 + tmp13) >> (_constBits + pass1Bits + 3),
    );
    outptr[outputCol + 8] = rangeLimitP(
      rl,
      rmask,
      (tmp27 - tmp13) >> (_constBits + pass1Bits + 3),
    );
  }
}

// Module-level IDCT work arrays (see notes at each use site).
final Int32List _workspace1 = Int32List(dctSize * 2);
final Int32List _workspace2 = Int32List(3 * 3);
final Int32List _workspace3 = Int32List(dctSize * 4);
final Int32List _workspace4 = Int32List(5 * 5);
final Int32List _workspace5 = Int32List(6 * 6);
final Int32List _workspace6 = Int32List(7 * 7);
final Int32List _workspace7 = Int32List(8 * 9);
final Int32List _workspace8 = Int32List(8 * 10);
final Int32List _workspace9 = Int32List(8 * 11);
final Int32List _workspace10 = Int32List(8 * 12);
final Int32List _workspace11 = Int32List(8 * 13);
final Int32List _workspace12 = Int32List(8 * 14);
final Int32List _workspace13 = Int32List(8 * 15);
final Int32List _workspace14 = Int32List(8 * 16);
