/*
 * jcomapi.dart
 *
 * Dart port of jcomapi.c
 * Application interface routines used for both compression and decompression.
 *
 * Copyright (C) 1994-1997 Thomas G. Lane
 * libjpeg-turbo Modifications: Copyright (C) 2024-2026 D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

import 'jpeglib.dart';

/// Abort processing of a JPEG compression or decompression operation,
/// but don't destroy the object itself.
void jpegAbort(JpegCommon cinfo) {
  if (cinfo.mem == null) return;

  // Releasing pools in reverse order
  for (int pool = jpoolNumPools - 1; pool > jpoolPermanent; pool--) {
    cinfo.mem!.freePool!(cinfo, pool);
  }

  // Reset overall state for possible reuse of object
  if (cinfo.isDecompressor) {
    cinfo.globalState = dStateStart;
    final dinfo = cinfo as JpegDecompress;
    dinfo.markerList = null;
    if (dinfo.master != null) {
      dinfo.master!.markerListEnd = null;
    }
  } else {
    cinfo.globalState = cStateStart;
  }
}

/// Destruction of a JPEG object.
void jpegDestroy(JpegCommon cinfo) {
  if (cinfo.mem != null) {
    cinfo.mem!.selfDestruct!(cinfo);
  }
  cinfo.mem = null;
  cinfo.globalState = 0;
}

/// Abort compression.
void jpegAbortCompress(JpegCompress cinfo) {
  jpegAbort(cinfo);
}

/// Abort decompression.
void jpegAbortDecompress(JpegDecompress cinfo) {
  jpegAbort(cinfo);
}

/// Destroy compress object.
void jpegDestroyCompress(JpegCompress cinfo) {
  jpegDestroy(cinfo);
}

/// Destroy decompress object.
void jpegDestroyDecompress(JpegDecompress cinfo) {
  jpegDestroy(cinfo);
}
