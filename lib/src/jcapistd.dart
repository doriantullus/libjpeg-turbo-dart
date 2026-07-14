/*
 * jcapistd.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2022, 2024, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains application interface code for the compression half
 * of the JPEG library.  These are the "standard" API routines that are
 * used in the normal full-compression case.  They are not used by a
 * transcoding-only application.  Note that if an application links in
 * jpeg_start_compress, it will end up linking in the entire compressor.
 * We thus must separate this file from jcapimin.dart to avoid linking the
 * whole compression library into a transcoder.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jcapimin.dart';
import 'jcinit.dart';

/// Compression initialization.
/// Before calling this, all parameters and a data destination must be set up.
///
/// We require a write_all_tables parameter as a failsafe check when writing
/// multiple datastreams from the same compression object.  Since prior runs
/// will have left all the tables marked sent_table=TRUE, a subsequent run
/// would emit an abbreviated stream (no tables) by default.  This may be what
/// is wanted, but for safety's sake it should not be the default behavior:
/// programmers should have to make a deliberate choice to emit abbreviated
/// images.  Therefore the documentation and examples should encourage people
/// to pass write_all_tables=TRUE; then it will take active thought to do the
/// wrong thing.
void jpegStartCompress(JpegCompress cinfo, bool writeAllTables) {
  if (cinfo.globalState != cStateStart) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  if (writeAllTables) {
    jpegSuppressTables(cinfo, false); // mark all tables to be written
  }

  // (Re)initialize error mgr and destination modules
  cinfo.err!.resetErrorMgr!(cinfo.err!);
  cinfo.dest!.initDestination!(cinfo);
  // Perform master selection of active modules
  jinitCompressMaster(cinfo);
  // Set up for the first pass
  cinfo.master!.prepareForPass!(cinfo);
  // Ready for application to drive first pass through jpeg_write_scanlines
  // or jpeg_write_raw_data.
  cinfo.nextScanline = 0;
  cinfo.globalState = cinfo.rawDataIn ? cStateRawOk : cStateScanning;
}

/// Write some scanlines of data to the JPEG compressor.
///
/// The return value will be the number of lines actually written.
/// This should be less than the supplied num_lines only in case that
/// the data destination module has requested suspension of the compressor,
/// or if more than image_height scanlines are passed in.
///
/// Note: we warn about excess calls to jpeg_write_scanlines() since
/// this likely signals an application programmer error.  However,
/// excess scanlines passed in the last valid call are *silently* ignored,
/// so that the application need not adjust num_lines for end-of-image
/// when using a multiple-scanline buffer.
int jpegWriteScanlines(JpegCompress cinfo, JSampArray scanlines, int numLines) {
  int rowsLeft;

  // Check data precision
  if (cinfo.master!.lossless) {
    if (cinfo.dataPrecision > 16 || cinfo.dataPrecision < 2) {
      errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
    }
  } else {
    if (cinfo.dataPrecision != 8 && cinfo.dataPrecision != 12) {
      errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
    }
  }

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

  // Give master control module another chance if this is first call to
  // jpeg_write_scanlines.  This lets output of the frame/scan headers be
  // delayed so that application can write COM, etc, markers between
  // jpeg_start_compress and jpeg_write_scanlines.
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

/// Finish JPEG compression (standard version).
/// This just delegates to jpeg_finish_compress in jcapimin.dart.
void jpegFinishCompressStd(JpegCompress cinfo) {
  jpegFinishCompress(cinfo);
}
