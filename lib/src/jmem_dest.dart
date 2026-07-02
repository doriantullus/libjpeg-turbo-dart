/*
 * jmem_dest.dart
 *
 * Memory-based destination manager for JPEG compression.
 * Mirrors jdatadst.c / jpeg_mem_dest from libjpeg-turbo.
 *
 * Copyright (C) 1994-1996, Thomas G. Lane
 * libjpeg-turbo Modifications: Copyright (C) 2010, 2024-2026, D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

import 'dart:typed_data';
import 'jpeglib.dart';

/// A growable output buffer used by the memory destination manager.
class _MemDestBuffer {
  Uint8List buf;
  int size;
  int used;

  _MemDestBuffer(int initialSize)
      : buf = Uint8List(initialSize),
        size = initialSize,
        used = 0;

  void ensureCapacity(int needed) {
    if (needed <= size) return;
    int newSize = size;
    while (newSize < needed) {
      newSize = (newSize * 2 < newSize) ? newSize + 65536 : newSize * 2;
    }
    final newBuf = Uint8List(newSize);
    newBuf.setRange(0, used, buf);
    buf = newBuf;
    size = newSize;
  }
}

/// Create a memory-based destination manager for [cinfo].
///
/// After compression finishes, call [jpegMemDestGetBuffer] to retrieve the
/// compressed JPEG bytes.
///
/// This mirrors `jpeg_mem_dest` from the C library.
void jpegMemDest(JpegCompress cinfo, int initialSize) {
  final dest = JpegDestinationMgr();
  final state = _MemDestBuffer(initialSize);

  // dest.buffer is always the backing store itself and dest.nextOutputByte
  // is an absolute offset into it.  (A sublist view must NOT be handed out
  // here: List.sublist copies in Dart, so bytes written after the first
  // flush would land in a detached copy and be lost.)
  dest.initDestination = (JpegCompress c) {
    state.used = 0;
    dest.buffer = state.buf;
    dest.nextOutputByte = 0;
    dest.freeInBuffer = state.size;
  };

  dest.emptyOutputBuffer = (JpegCompress c) {
    // Whole buffer is full (per the C protocol, the entire buffer must be
    // treated as written when this is called).  Grow and continue.
    state.used = state.size;
    state.ensureCapacity(state.size * 2);
    dest.buffer = state.buf;
    dest.nextOutputByte = state.used;
    dest.freeInBuffer = state.size - state.used;
    return true;
  };

  dest.termDestination = (JpegCompress c) {
    // Record how many bytes were actually written.
    state.used = dest.nextOutputByte;
  };

  cinfo.dest = dest;

  // Store the state on cinfo so we can retrieve it later.
  cinfo.clientData = state;
}

/// Retrieve the compressed JPEG bytes after [jpegFinishCompress].
///
/// This mirrors the pattern where `jpeg_mem_dest` gives you the buffer and
/// size after compression is done.
Uint8List jpegMemDestGetBuffer(JpegCompress cinfo) {
  final state = cinfo.clientData as _MemDestBuffer;
  return Uint8List.fromList(state.buf.sublist(0, state.used));
}