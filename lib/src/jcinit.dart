/*
 * jcinit.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1997, Thomas G. Lane.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2020, 2022, 2024, 2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains initialization logic for the JPEG compressor.
 * This routine is in charge of selecting the modules to be executed and
 * making an initialization call to each one.
 *
 * Logically, this code belongs in jcmaster.dart.  It's split out because
 * linking this routine implies linking the entire compression library.
 * For a transcoding-only application, we want to be able to use jcmaster.dart
 * without linking in the whole library.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jcmaster.dart';
import 'jccolor.dart';
import 'jcsample.dart';
import 'jcprepct.dart';
import 'jcdctmgr.dart';
import 'jccoefct.dart';
import 'jcmainct.dart';
import 'jcmarker.dart';
import 'jchuff.dart';
import 'jcphuff.dart';
import 'jcarith.dart';
import 'jclossls.dart';
import 'jclhuff.dart';
import 'jcdiffct.dart' show jinitCDiffController;

/// Master selection of compression modules.
/// This is done once at the start of processing an image.  We determine
/// which modules will be used and give them appropriate initialization calls.
void jinitCompressMaster(JpegCompress cinfo) {
  // Initialize master control (includes parameter checking/processing)
  jinitCMasterControl(cinfo, false /* full compression */);

  // Preprocessing
  if (!cinfo.rawDataIn) {
    jinitColorConverter(cinfo);
    jinitDownsampler(cinfo);
    jinitCPrepController(cinfo, false /* never need full buffer here */);
  }

  if (cinfo.master!.lossless) {
    // Prediction, sample differencing, and point transform
    jinitLosslessCompressor(cinfo);
    // Entropy encoding: arithmetic coding is not supported for lossless
    if (cinfo.arithCode) {
      errexit(cinfo, JMessageCode.jerrNotimpl);
    }
    jinitLhuffEncoder(cinfo);

    // Need a full-image difference buffer in any multi-pass mode.
    jinitCDiffController(cinfo,
        cinfo.numScans > 1 || cinfo.optimizeCoding);
  } else {
    // Forward DCT
    jinitForwardDct(cinfo);

    // Entropy encoding: either Huffman or arithmetic coding.
    if (cinfo.arithCode) {
      jinitArithEncoder(cinfo);
    } else {
      if (cinfo.progressiveMode) {
        jinitPhuffEncoder(cinfo);
      } else {
        jinitHuffEncoder(cinfo);
      }
    }

    // Need a full-image coefficient buffer in any multi-pass mode.
    jinitCCoefController(cinfo,
        cinfo.numScans > 1 || cinfo.optimizeCoding);
  }

  jinitCMainController(cinfo, false /* never need full buffer here */);

  jinitMarkerWriter(cinfo);

  // We can now tell the memory manager to allocate virtual arrays.
  cinfo.mem!.realizeVirtArrays!(cinfo);

  // Write the datastream header (SOI) immediately.
  // Frame and scan headers are postponed till later.
  // This lets application insert special markers after the SOI.
  cinfo.marker!.writeFileHeader!(cinfo);
}