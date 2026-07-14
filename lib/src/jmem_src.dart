/*
 * jmem_src.dart
 *
 * Memory-based source manager for JPEG decompression.
 * Mirrors jdatasrc.c / jpeg_mem_src from libjpeg-turbo.
 *
 * Copyright (C) 1994-1996, Thomas G. Lane
 * libjpeg-turbo Modifications: Copyright (C) 2010, 2024-2026, D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

import 'dart:typed_data';
import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jdmarker.dart' show jpegResyncToRestart;

/// Create a memory-based source manager for [cinfo].
///
/// [jpegBuf] is the complete JPEG data to decompress.
///
/// This mirrors `jpeg_mem_src` from the C library.
void jpegMemSrc(JpegDecompress cinfo, Uint8List jpegBuf) {
  final src = JpegSourceMgr();

  src.initSource = (JpegDecompress c) {
    src.buffer = jpegBuf;
    src.nextInputByte = 0;
    src.bytesInBuffer = jpegBuf.length;
  };

  src.fillInputBuffer = (JpegDecompress c) {
    // The whole JPEG data is expected to reside in the supplied memory
    // buffer, so any request for more data beyond that is a premature EOF.
    // Insert a fake EOI marker so the decompressor can produce a
    // best-effort image (mirrors fill_mem_input_buffer in jdatasrc.c,
    // which returns TRUE — returning false would mean "suspend").
    warnms(c, JMessageCode.jwrnJpegEof);
    src.buffer = Uint8List.fromList([0xFF, 0xD9]); // EOI marker
    src.nextInputByte = 0;
    src.bytesInBuffer = 2;
    return true;
  };

  src.skipInputData = (JpegDecompress c, int numBytes) {
    if (numBytes > src.bytesInBuffer) {
      src.nextInputByte = src.bytesInBuffer;
      src.bytesInBuffer = 0;
    } else {
      src.nextInputByte += numBytes;
      src.bytesInBuffer -= numBytes;
    }
  };

  src.resyncToRestart = jpegResyncToRestart; // use default method

  src.termSource = (JpegDecompress c) {
    // Nothing to do for memory source.
  };

  cinfo.src = src;
}
