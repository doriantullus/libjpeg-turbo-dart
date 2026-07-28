/*
 * jcapimin.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1998, Thomas G. Lane.
 * Modified 2003-2010 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2022, 2024-2025, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains application interface code for the compression half
 * of the JPEG library.  These are the "minimum" API routines that may be
 * needed in either the normal full-compression case or the transcoding-only
 * case.
 *
 * Most of the routines intended to be called directly by an application
 * are in this file or in jcapistd.dart.  But also see jcparam.dart for
 * parameter-setup helper routines, jcomapi.dart for routines shared by
 * compression and decompression, and jctrans.dart for the transcoding case.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jconfig.dart';
import 'jerror.dart';
import 'jplatform.dart';
import 'jmemmgr.dart';
import 'jcomapi.dart';
import 'jcparam.dart';
import 'jcmarker.dart';
import 'jutils.dart';

/// Initialization of a JPEG compression object.
/// The error manager must already be set up (in case memory manager fails).
///
/// Throws [JpegUnsupportedRuntimeError] when running on a JavaScript
/// (dart2js) build, which lacks the 64-bit integer semantics the encoder
/// requires. On the web, compile to WebAssembly instead.
void jpegCreateCompress(JpegCompress cinfo, [int? version, int? structsize]) {
  // Guard against runtimes without 64-bit integers (dart2js). Compile-time
  // constant off-web, so this folds away on the VM and on dart2wasm.
  checkRuntimeSupported();
  // Guard against version mismatches between library and caller.
  cinfo.mem = null; // so jpeg_destroy knows mem mgr not called
  final ver = version ?? jpegLibVersion;
  if (ver != jpegLibVersion) {
    errexit2(cinfo, JMessageCode.jerrBadLibVersion, jpegLibVersion, ver);
  }
  // In Dart we don't check structsize; just note it for compatibility.

  // For debugging purposes, we zero the whole master structure.
  // But the application has already set the err pointer, and may have set
  // client_data, so we have to save and restore those fields.
  final err = cinfo.err;
  final clientData = cinfo.clientData;
  // Reset all fields of cinfo (simulating memset).
  cinfo.imageWidth = 0;
  cinfo.imageHeight = 0;
  cinfo.inputComponents = 0;
  cinfo.inColorSpace = JColorSpace.unknown;
  cinfo.inputGamma = 1.0;
  cinfo.dataPrecision = 8;
  cinfo.globalState = 0;
  cinfo.isDecompressor = false;
  cinfo.err = err;
  cinfo.clientData = clientData;

  // Initialize a memory manager instance for this object
  jinitMemoryMgr(cinfo);

  // Zero out pointers to permanent structures.
  cinfo.progress = null;
  cinfo.dest = null;
  cinfo.compInfo = [];

  for (int i = 0; i < numQuantTbls; i++) {
    cinfo.quantTblPtrs[i] = null;
    cinfo.qScaleFactor[i] = 100;
  }

  for (int i = 0; i < numHuffTbls; i++) {
    cinfo.dcHuffTblPtrs[i] = null;
    cinfo.acHuffTblPtrs[i] = null;
  }

  // Must do it here for emit_dqt in case jpeg_write_tables is used
  cinfo.blockSize = dctSize;
  cinfo.naturalOrder = jpegNaturalOrder;
  cinfo.limSe = dctSize2 - 1;

  cinfo.inputGamma = 1.0; // in case application forgets
  cinfo.dataPrecision = 8; // BITS_IN_JSAMPLE

  // OK, I'm ready
  cinfo.globalState = cStateStart;

  // The master struct is used to store extension parameters, so we allocate it
  // here.
  cinfo.master = JpegCompMaster();
}

/// Convenience wrapper: jpeg_create_compress(cinfo)
void jpegCreateCompressSimple(JpegCompress cinfo) {
  jpegCreateCompress(cinfo);
}

/// Destruction of a JPEG compression object.
void jpegDestroyCompress(JpegCompress cinfo) {
  jpegDestroy(cinfo); // use common routine
}

/// Abort processing of a JPEG compression operation,
/// but don't destroy the object itself.
void jpegAbortCompress(JpegCompress cinfo) {
  jpegAbort(cinfo); // use common routine
}

/// Forcibly suppress or un-suppress all quantization and Huffman tables.
/// Marks all currently defined tables as already written (if suppress)
/// or not written (if !suppress).  This will control whether they get emitted
/// by a subsequent jpeg_start_compress call.
void jpegSuppressTables(JpegCompress cinfo, bool suppress) {
  for (int i = 0; i < numQuantTbls; i++) {
    final qtbl = cinfo.quantTblPtrs[i];
    if (qtbl != null) qtbl.sentTable = suppress;
  }

  for (int i = 0; i < numHuffTbls; i++) {
    final htbl = cinfo.dcHuffTblPtrs[i];
    if (htbl != null) htbl.sentTable = suppress;
    final htbl2 = cinfo.acHuffTblPtrs[i];
    if (htbl2 != null) htbl2.sentTable = suppress;
  }
}

/// Finish JPEG compression.
///
/// If a multipass operating mode was selected, this may do a great deal of
/// work including most of the actual output.
void jpegFinishCompress(JpegCompress cinfo) {
  int imcuRow;

  if (cinfo.globalState == cStateScanning || cinfo.globalState == cStateRawOk) {
    // Terminate first pass
    if (cinfo.nextScanline < cinfo.imageHeight) {
      errexit(cinfo, JMessageCode.jerrTooLittleData);
    }
    cinfo.master!.finishPass!(cinfo);
  } else if (cinfo.globalState != cStateWrcoefs) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Perform any remaining passes
  while (!cinfo.master!.isLastPass) {
    cinfo.master!.prepareForPass!(cinfo);
    for (imcuRow = 0; imcuRow < cinfo.totalImcuRows; imcuRow++) {
      if (cinfo.progress != null) {
        cinfo.progress!.passCounter = imcuRow;
        cinfo.progress!.passLimit = cinfo.totalImcuRows;
        cinfo.progress!.progressMonitor!(cinfo);
      }
      // We bypass the main controller and invoke coef controller directly;
      // all work is being done from the coefficient buffer.
      if (cinfo.coef!.compressData == null) {
        errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
      }
      if (!cinfo.coef!.compressData!(cinfo, null)) {
        errexit(cinfo, JMessageCode.jerrCantSuspend);
      }
    }
    cinfo.master!.finishPass!(cinfo);
  }

  // Write EOI, do final cleanup
  cinfo.marker!.writeFileTrailer!(cinfo);
  cinfo.dest!.termDestination!(cinfo);
  // We can use jpeg_abort to release memory and reset global_state
  jpegAbort(cinfo);
}

/// Write a special marker.
/// This is only recommended for writing COM or APPn markers.
/// Must be called after jpeg_start_compress() and before
/// first call to jpeg_write_scanlines() or jpeg_write_raw_data().
void jpegWriteMarker(
  JpegCompress cinfo,
  int marker,
  List<int> dataptr,
  int datalen,
) {
  if (cinfo.nextScanline != 0 ||
      (cinfo.globalState != cStateScanning &&
          cinfo.globalState != cStateRawOk &&
          cinfo.globalState != cStateWrcoefs)) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  cinfo.marker!.writeMarkerHeader!(cinfo, marker, datalen);
  for (int i = 0; i < datalen; i++) {
    cinfo.marker!.writeMarkerByte!(cinfo, dataptr[i]);
  }
}

/// Same as jpeg_write_marker, but piecemeal.
void jpegWriteMHeader(JpegCompress cinfo, int marker, int datalen) {
  if (cinfo.nextScanline != 0 ||
      (cinfo.globalState != cStateScanning &&
          cinfo.globalState != cStateRawOk &&
          cinfo.globalState != cStateWrcoefs)) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  cinfo.marker!.writeMarkerHeader!(cinfo, marker, datalen);
}

void jpegWriteMByte(JpegCompress cinfo, int val) {
  cinfo.marker!.writeMarkerByte!(cinfo, val);
}

/// Alternate compression function: just write an abbreviated table file.
/// Before calling this, all parameters and a data destination must be set up.
///
/// jpeg_write_tables has the side effect of marking all tables written
/// (same as jpeg_suppress_tables(..., TRUE)).  Thus a subsequent start_compress
/// will not re-emit the tables unless it is passed write_all_tables=TRUE.
void jpegWriteTables(JpegCompress cinfo) {
  if (cinfo.globalState != cStateStart) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // (Re)initialize error mgr and destination modules
  cinfo.err!.resetErrorMgr!(cinfo.err!);
  cinfo.dest!.initDestination!(cinfo);
  // Initialize the marker writer ... bit of a crock to do it here.
  jinitMarkerWriter(cinfo);
  // Write them tables!
  cinfo.marker!.writeTablesOnly!(cinfo);
  // And clean up.
  cinfo.dest!.termDestination!(cinfo);
  // In Dart we don't call jpeg_abort here to avoid freeing memory that
  // applications might have allocated from the library memory manager.
}

/// Write some scanlines of data to the JPEG compressor (minimum API version).
/// This is the version used in the transcoding path; the standard version
/// is in jcapistd.dart.
int jpegWriteScanlinesMin(
  JpegCompress cinfo,
  JSampArray scanlines,
  int numLines,
) {
  int rowsLeft;

  if (cinfo.globalState != cStateScanning) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }
  if (cinfo.nextScanline >= cinfo.imageHeight) {
    warnms(cinfo, JMessageCode.jwrnTooMuchData);
  }

  // Call progress monitor hook if present
  if (cinfo.progress != null) {
    cinfo.progress!.passCounter = cinfo.nextScanline;
    cinfo.progress!.passLimit = cinfo.imageHeight;
    cinfo.progress!.progressMonitor!(cinfo);
  }

  // Give master control module another chance if this is first call
  if (cinfo.master!.callPassStartup) {
    cinfo.master!.passStartup!(cinfo);
  }

  // Ignore any extra scanlines at bottom of image.
  rowsLeft = cinfo.imageHeight - cinfo.nextScanline;
  if (numLines > rowsLeft) numLines = rowsLeft;

  final rowCtr = [0];
  if (cinfo.main!.processData == null) {
    errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }
  cinfo.main!.processData!(cinfo, scanlines, rowCtr, numLines);
  cinfo.nextScanline += rowCtr[0];
  return rowCtr[0];
}

/// Alternate entry point to write raw data.
/// Processes exactly one iMCU row per call, unless suspended.
int jpegWriteRawData(JpegCompress cinfo, JSampImage data, int numLines) {
  int linesPerImcuRow;

  if (cinfo.master!.lossless) {
    errexit(cinfo, JMessageCode.jerrNotimpl);
  }

  if (cinfo.globalState != cStateRawOk) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }
  if (cinfo.nextScanline >= cinfo.imageHeight) {
    warnms(cinfo, JMessageCode.jwrnTooMuchData);
    return 0;
  }

  // Call progress monitor hook if present
  if (cinfo.progress != null) {
    cinfo.progress!.passCounter = cinfo.nextScanline;
    cinfo.progress!.passLimit = cinfo.imageHeight;
    cinfo.progress!.progressMonitor!(cinfo);
  }

  // Give master control module another chance if this is first call
  if (cinfo.master!.callPassStartup) {
    cinfo.master!.passStartup!(cinfo);
  }

  // Verify that at least one iMCU row has been passed.
  linesPerImcuRow = cinfo.maxVSampFactor * dctSize;
  if (numLines < linesPerImcuRow) {
    errexit(cinfo, JMessageCode.jerrBufferSize);
  }

  // Directly compress the row.
  if (cinfo.coef!.compressData == null) {
    errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
  }
  if (!cinfo.coef!.compressData!(cinfo, data)) {
    // If compressor did not consume the whole row, suspend processing.
    return 0;
  }

  // OK, we processed one iMCU row.
  cinfo.nextScanline += linesPerImcuRow;
  return linesPerImcuRow;
}

/// Set defaults (delegates to jcparam.dart).
/// This is here for API completeness; the real implementation is in jcparam.dart.
void jpegSetDefaultsMin(JpegCompress cinfo) {
  jpegSetDefaults(cinfo);
}

/// Copy critical parameters from a decompression object to a compression
/// object.  This is used by the transcoding path.
void jpegCopyCriticalParameters(JpegCompress cinfo, JpegDecompress srcinfo) {
  int i;

  // Image dimensions
  cinfo.imageWidth = srcinfo.imageWidth;
  cinfo.imageHeight = srcinfo.imageHeight;
  cinfo.dataPrecision = srcinfo.dataPrecision;
  cinfo.inColorSpace = srcinfo.jpegColorSpace;
  cinfo.inputComponents = srcinfo.numComponents;

  // Copy quantization tables
  for (i = 0; i < numQuantTbls; i++) {
    if (srcinfo.quantTblPtrs[i] != null) {
      if (cinfo.quantTblPtrs[i] == null) {
        cinfo.quantTblPtrs[i] = jpegAllocQuantTable(cinfo);
      }
      final src = srcinfo.quantTblPtrs[i]!;
      final dst = cinfo.quantTblPtrs[i]!;
      for (int j = 0; j < dctSize2; j++) {
        dst.quantval[j] = src.quantval[j];
      }
      dst.sentTable = src.sentTable;
    }
  }

  // Copy Huffman tables
  for (i = 0; i < numHuffTbls; i++) {
    if (srcinfo.dcHuffTblPtrs[i] != null) {
      if (cinfo.dcHuffTblPtrs[i] == null) {
        cinfo.dcHuffTblPtrs[i] = jpegAllocHuffTable(cinfo);
      }
      final src = srcinfo.dcHuffTblPtrs[i]!;
      final dst = cinfo.dcHuffTblPtrs[i]!;
      for (int j = 0; j < 17; j++) {
        dst.bits[j] = src.bits[j];
      }
      for (int j = 0; j < 256; j++) {
        dst.huffval[j] = src.huffval[j];
      }
      dst.sentTable = src.sentTable;
    }
    if (srcinfo.acHuffTblPtrs[i] != null) {
      if (cinfo.acHuffTblPtrs[i] == null) {
        cinfo.acHuffTblPtrs[i] = jpegAllocHuffTable(cinfo);
      }
      final src = srcinfo.acHuffTblPtrs[i]!;
      final dst = cinfo.acHuffTblPtrs[i]!;
      for (int j = 0; j < 17; j++) {
        dst.bits[j] = src.bits[j];
      }
      for (int j = 0; j < 256; j++) {
        dst.huffval[j] = src.huffval[j];
      }
      dst.sentTable = src.sentTable;
    }
  }

  // Copy arithmetic coding conditioning
  for (i = 0; i < numArithTbls; i++) {
    cinfo.arithDcL[i] = srcinfo.arithDcL[i];
    cinfo.arithDcU[i] = srcinfo.arithDcU[i];
    cinfo.arithAcK[i] = srcinfo.arithAcK[i];
  }

  // Copy restart interval
  cinfo.restartInterval = srcinfo.restartInterval;

  // Copy component info
  cinfo.numComponents = srcinfo.numComponents;
  if (cinfo.compInfo.isEmpty) {
    cinfo.compInfo = List<JpegComponentInfo>.generate(
      maxComponents,
      (_) => JpegComponentInfo(),
    );
  }
  for (i = 0; i < srcinfo.numComponents; i++) {
    final src = srcinfo.compInfo[i];
    final dst = cinfo.compInfo[i];
    dst.componentId = src.componentId;
    dst.hSampFactor = src.hSampFactor;
    dst.vSampFactor = src.vSampFactor;
    dst.quantTblNo = src.quantTblNo;
    dst.dcTblNo = src.dcTblNo;
    dst.acTblNo = src.acTblNo;
  }
}
