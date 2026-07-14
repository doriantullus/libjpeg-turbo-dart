/*
 * jaricom.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Developed 1997-2009 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2015, 2018, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains probability estimation tables for common use in
 * arithmetic entropy encoding and decoding routines.
 *
 * This data represents Table D.2 in
 * Recommendation ITU-T T.81 (1992) | ISO/IEC 10918-1:1994 and Table 24 in
 * Recommendation ITU-T T.82 (1993) | ISO/IEC 11544:1993.
 */

import 'dart:typed_data';

// The following packing formula specifies the layout of the four components
// into the compact JLONG representation.
// Note that this formula must match the actual arithmetic encoder
// and decoder implementation. The implementation has to be changed
// if this formula is changed.
// The current organization is leaned on Markus Kuhn's JBIG
// implementation (jbig_tab.c).
//
// Packed layout (32 bits):
//   Bits 16-31: Qe_Value
//   Bits  8-15: Next_Index_MPS
//   Bit     7: Switch_MPS
//   Bits  0-6: Next_Index_LPS

/// Pack a probability estimation table entry, mirroring the C `V` macro.
///
/// [qe] is the Qe value, [nextLps] is the next index for LPS,
/// [nextMps] is the next index for MPS, [switchMps] is the switch flag.
int _v(int qe, int nextLps, int nextMps, int switchMps) {
  return (qe << 16) | (nextMps << 8) | (switchMps << 7) | nextLps;
}

/// The JPEG arithmetic coding probability estimation table.
///
/// Each entry packs four fields:
/// - Qe_Value (bits 16-31) — the probability estimate for the LPS
/// - Next_Index_MPS (bits 8-15) — next state index after coding MPS
/// - Switch_MPS (bit 7) — whether to exchange LPS/MPS after coding LPS
/// - Next_Index_LPS (bits 0-6) — next state index after coding LPS
///
/// Index 113 is used for fixed probability estimate of 0.5
/// as recommended in Section 10.3 Table 5 of ITU-T Rec. T.851.
final Int32List jpegAritab = Int32List.fromList(<int>[
  // Index, Qe_Value, Next_Index_LPS, Next_Index_MPS, Switch_MPS
  _v(0x5a1d, 1, 1, 1), // 0
  _v(0x2586, 14, 2, 0), // 1
  _v(0x1114, 16, 3, 0), // 2
  _v(0x080b, 18, 4, 0), // 3
  _v(0x03d8, 20, 5, 0), // 4
  _v(0x01da, 23, 6, 0), // 5
  _v(0x00e5, 25, 7, 0), // 6
  _v(0x006f, 28, 8, 0), // 7
  _v(0x0036, 30, 9, 0), // 8
  _v(0x001a, 33, 10, 0), // 9
  _v(0x000d, 35, 11, 0), // 10
  _v(0x0006, 9, 12, 0), // 11
  _v(0x0003, 10, 13, 0), // 12
  _v(0x0001, 12, 13, 0), // 13
  _v(0x5a7f, 15, 15, 1), // 14
  _v(0x3f25, 36, 16, 0), // 15
  _v(0x2cf2, 38, 17, 0), // 16
  _v(0x207c, 39, 18, 0), // 17
  _v(0x17b9, 40, 19, 0), // 18
  _v(0x1182, 42, 20, 0), // 19
  _v(0x0cef, 43, 21, 0), // 20
  _v(0x09a1, 45, 22, 0), // 21
  _v(0x072f, 46, 23, 0), // 22
  _v(0x055c, 48, 24, 0), // 23
  _v(0x0406, 49, 25, 0), // 24
  _v(0x0303, 51, 26, 0), // 25
  _v(0x0240, 52, 27, 0), // 26
  _v(0x01b1, 54, 28, 0), // 27
  _v(0x0144, 56, 29, 0), // 28
  _v(0x00f5, 57, 30, 0), // 29
  _v(0x00b7, 59, 31, 0), // 30
  _v(0x008a, 60, 32, 0), // 31
  _v(0x0068, 62, 33, 0), // 32
  _v(0x004e, 63, 34, 0), // 33
  _v(0x003b, 32, 35, 0), // 34
  _v(0x002c, 33, 9, 0), // 35
  _v(0x5ae1, 37, 37, 1), // 36
  _v(0x484c, 64, 38, 0), // 37
  _v(0x3a0d, 65, 39, 0), // 38
  _v(0x2ef1, 67, 40, 0), // 39
  _v(0x261f, 68, 41, 0), // 40
  _v(0x1f33, 69, 42, 0), // 41
  _v(0x19a8, 70, 43, 0), // 42
  _v(0x1518, 72, 44, 0), // 43
  _v(0x1177, 73, 45, 0), // 44
  _v(0x0e74, 74, 46, 0), // 45
  _v(0x0bfb, 75, 47, 0), // 46
  _v(0x09f8, 77, 48, 0), // 47
  _v(0x0861, 78, 49, 0), // 48
  _v(0x0706, 79, 50, 0), // 49
  _v(0x05cd, 48, 51, 0), // 50
  _v(0x04de, 50, 52, 0), // 51
  _v(0x040f, 50, 53, 0), // 52
  _v(0x0363, 51, 54, 0), // 53
  _v(0x02d4, 52, 55, 0), // 54
  _v(0x025c, 53, 56, 0), // 55
  _v(0x01f8, 54, 57, 0), // 56
  _v(0x01a4, 55, 58, 0), // 57
  _v(0x0160, 56, 59, 0), // 58
  _v(0x0125, 57, 60, 0), // 59
  _v(0x00f6, 58, 61, 0), // 60
  _v(0x00cb, 59, 62, 0), // 61
  _v(0x00ab, 61, 63, 0), // 62
  _v(0x008f, 61, 32, 0), // 63
  _v(0x5b12, 65, 65, 1), // 64
  _v(0x4d04, 80, 66, 0), // 65
  _v(0x412c, 81, 67, 0), // 66
  _v(0x37d8, 82, 68, 0), // 67
  _v(0x2fe8, 83, 69, 0), // 68
  _v(0x293c, 84, 70, 0), // 69
  _v(0x2379, 86, 71, 0), // 70
  _v(0x1edf, 87, 72, 0), // 71
  _v(0x1aa9, 87, 73, 0), // 72
  _v(0x174e, 72, 74, 0), // 73
  _v(0x1424, 72, 75, 0), // 74
  _v(0x119c, 74, 76, 0), // 75
  _v(0x0f6b, 74, 77, 0), // 76
  _v(0x0d51, 75, 78, 0), // 77
  _v(0x0bb6, 77, 79, 0), // 78
  _v(0x0a40, 77, 48, 0), // 79
  _v(0x5832, 80, 81, 1), // 80
  _v(0x4d1c, 88, 82, 0), // 81
  _v(0x438e, 89, 83, 0), // 82
  _v(0x3bdd, 90, 84, 0), // 83
  _v(0x34ee, 91, 85, 0), // 84
  _v(0x2eae, 92, 86, 0), // 85
  _v(0x299a, 93, 87, 0), // 86
  _v(0x2516, 86, 71, 0), // 87
  _v(0x5570, 88, 89, 1), // 88
  _v(0x4ca9, 95, 90, 0), // 89
  _v(0x44d9, 96, 91, 0), // 90
  _v(0x3e22, 97, 92, 0), // 91
  _v(0x3824, 99, 93, 0), // 92
  _v(0x32b4, 99, 94, 0), // 93
  _v(0x2e17, 93, 86, 0), // 94
  _v(0x56a8, 95, 96, 1), // 95
  _v(0x4f46, 101, 97, 0), // 96
  _v(0x47e5, 102, 98, 0), // 97
  _v(0x41cf, 103, 99, 0), // 98
  _v(0x3c3d, 104, 100, 0), // 99
  _v(0x375e, 99, 93, 0), // 100
  _v(0x5231, 105, 102, 0), // 101
  _v(0x4c0f, 106, 103, 0), // 102
  _v(0x4639, 107, 104, 0), // 103
  _v(0x415e, 103, 99, 0), // 104
  _v(0x5627, 105, 106, 1), // 105
  _v(0x50e7, 108, 107, 0), // 106
  _v(0x4b85, 109, 103, 0), // 107
  _v(0x5597, 110, 109, 0), // 108
  _v(0x504f, 111, 107, 0), // 109
  _v(0x5a10, 110, 111, 1), // 110
  _v(0x5522, 112, 109, 0), // 111
  _v(0x59eb, 112, 111, 1), // 112
  // This last entry is used for fixed probability estimate of 0.5
  // as recommended in Section 10.3 Table 5 of ITU-T Rec. T.851.
  _v(0x5a1d, 113, 113, 0), // 113
]);

/// Number of entries in [jpegAritab] (0..113 inclusive).
const int jpegAritabLen = 114;
