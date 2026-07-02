/*
 * jutils.dart
 *
 * Dart port of jutils.c
 * Tables and miscellaneous utility routines needed for both
 * compression and decompression.
 *
 * Copyright (C) 1991-1996 Thomas G. Lane
 * libjpeg-turbo Modifications: Copyright (C) 2022 D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

import 'dart:typed_data';

import 'jpeglib.dart';

/// jpeg_natural_order[i] is the natural-order position of the i'th element
/// of zigzag order. Extra entries for safety in decoder.
/// Int32List so the entropy coders' inner loops get typed indexed loads.
final Int32List jpegNaturalOrder = Int32List.fromList([
  0,  1,  8, 16,  9,  2,  3, 10,
  17, 24, 32, 25, 18, 11,  4,  5,
  12, 19, 26, 33, 40, 48, 41, 34,
  27, 20, 13,  6,  7, 14, 21, 28,
  35, 42, 49, 56, 57, 50, 43, 36,
  29, 22, 15, 23, 30, 37, 44, 51,
  58, 59, 52, 45, 38, 31, 39, 46,
  53, 60, 61, 54, 47, 55, 62, 63,
  63, 63, 63, 63, 63, 63, 63, 63, // extra entries for safety in decoder
  63, 63, 63, 63, 63, 63, 63, 63
]);

/// Compute a/b rounded up to next integer, ie, ceil(a/b).
/// Assumes a >= 0, b > 0.
int jdivRoundUp(int a, int b) {
  return (a + b - 1) ~/ b;
}

/// Compute a rounded up to next multiple of b, ie, ceil(a/b)*b.
/// Assumes a >= 0, b > 0.
int jroundUp(int a, int b) {
  a += b - 1;
  return a - (a % b);
}

/// Copy some rows of samples from one place to another.
/// num_rows rows are copied from input_array[source_row++]
/// to output_array[dest_row++]; these areas may overlap for duplication.
void jcopySampleRows(JSampArray inputArray, int sourceRow,
                     JSampArray outputArray, int destRow,
                     int numRows, int numCols) {
  for (int row = 0; row < numRows; row++) {
    final src = inputArray[sourceRow + row];
    final dst = outputArray[destRow + row];
    final int n = numCols < dst.length ? numCols : dst.length;
    // Typed fast paths for the common row representations (Uint16List
    // internal rows, Uint8List user rows); same semantics as the generic
    // element-copy loop.
    if (dst is Uint16List && src is Uint16List) {
      dst.setRange(0, n, src);
    } else if (dst is Uint16List && src is Uint8List) {
      for (int i = 0; i < n; i++) {
        dst[i] = src[i];
      }
    } else if (dst is Uint8List && src is Uint16List) {
      for (int i = 0; i < n; i++) {
        dst[i] = src[i];
      }
    } else {
      for (int i = 0; i < n; i++) {
        dst[i] = src[i];
      }
    }
  }
}

/// Copy a row of coefficient blocks from one place to another.
void jcopyBlockRow(JBlockRow inputRow, JBlockRow outputRow, int numBlocks) {
  for (int i = 0; i < numBlocks; i++) {
    final src = inputRow[i];
    final dst = outputRow[i];
    for (int j = 0; j < dctSize2 && j < dst.length; j++) {
      dst[j] = src[j];
    }
  }
}

/// Zero out a chunk of memory (Dart lists are auto-zeroed on creation,
/// but this is provided for API compatibility).
void jzeroFar(List<int> target, int count) {
  for (int i = 0; i < count && i < target.length; i++) {
    target[i] = 0;
  }
}