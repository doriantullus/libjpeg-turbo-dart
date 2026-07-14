/*
 * jdtrans.dart
 *
 * Dart port of jdtrans.c
 * Library routines for transcoding decompression (reading raw DCT
 * coefficient arrays from an input JPEG file).
 *
 * Copyright (C) 1995-1997 Thomas G. Lane
 * libjpeg-turbo Modifications: Copyright (C) 2020, 2022 D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jdmaster.dart' show jdecompCalcFrameGeometry, jpegCoreOutputDimensions;
import 'jdcoefct.dart' show jinitDCoefController;
import 'jdhuff.dart' show jinitHuffDecoder;
import 'jdphuff.dart' show jinitPhuffDecoder;
import 'jdarith.dart' show jinitArithDecoder;

/// Read the coefficient arrays from a JPEG file.
/// jpeg_read_header must be completed before calling this.
/// Returns the list of virtual array descriptors, or null if suspended.
List<JvirtBarrayPtr?>? jpegReadCoefficients(JpegDecompress cinfo) {
  if (cinfo.master != null && cinfo.master!.lossless) {
    errexit(cinfo, JMessageCode.jerrNotimpl);
  }

  if (cinfo.globalState == dStateReady) {
    // First call: initialize active modules
    _transdecodeMasterSelection(cinfo);
    cinfo.globalState = dStateRdcoefs;
  }

  if (cinfo.globalState == dStateRdcoefs) {
    // Absorb whole file into the coef buffer
    for (;;) {
      // Call progress monitor hook if present
      // if (cinfo.progress != null) cinfo.progress!.progressMonitor!(cinfo);

      // Absorb some more input
      final retcode = cinfo.inputctl!.consumeInput!(cinfo);
      if (retcode == jpegSuspended) return null;
      if (retcode == jpegReachedEoi) break;
    }
    // Set state so that jpeg_finish_decompress does the right thing
    cinfo.globalState = dStateStopping;
  }

  // At this point we should be in state DSTATE_STOPPING if being used
  // standalone, or in state DSTATE_BUFIMAGE if being invoked to get access
  // to the coefficients during a full buffered-image-mode decompression.
  if ((cinfo.globalState == dStateStopping ||
          cinfo.globalState == dStateBufimage) &&
      cinfo.bufferedImage) {
    return cinfo.coef!.coefArrays;
  }

  // Oops, improper usage
  errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
}

/// Master selection of decompression modules for transcoding.
void _transdecodeMasterSelection(JpegDecompress cinfo) {
  // This is effectively a buffered-image operation.
  cinfo.bufferedImage = true;

  // Compute output image dimensions and related values
  // (C: jpeg_core_output_dimensions, JPEG_LIB_VERSION >= 80).
  jpegCoreOutputDimensions(cinfo);

  // Compute image geometry (block dimensions, iMCU rows, MCU structure).
  jdecompCalcFrameGeometry(cinfo);

  // Entropy decoding: either Huffman or arithmetic coding.
  if (cinfo.arithCode) {
    jinitArithDecoder(cinfo);
  } else {
    if (cinfo.progressiveMode) {
      jinitPhuffDecoder(cinfo);
    } else {
      jinitHuffDecoder(cinfo);
    }
  }

  // Always get a full-image coefficient buffer.
  jinitDCoefController(cinfo, true);

  // We can now tell the memory manager to allocate virtual arrays.
  cinfo.mem!.realizeVirtArrays!(cinfo);

  // Initialize input side of decompressor to consume first scan.
  cinfo.inputctl!.startInputPass!(cinfo);
}
