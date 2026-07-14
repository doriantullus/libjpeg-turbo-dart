/*
 * jcicc.dart
 *
 * Copyright (C) 1997-1998, Thomas G. Lane, Todd Newman.
 * Copyright (C) 2017, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file provides code to write International Color Consortium (ICC) device
 * profiles embedded in JFIF JPEG image files.  The ICC has defined a standard
 * for including such data in JPEG "APP2" markers.  The code given here does
 * not know anything about the internal structure of the ICC profile data; it
 * just knows how to embed the profile data in a JPEG file while writing it.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';

// ============================================================
// Constants
// ============================================================

/// JPEG marker code for ICC profiles (APP2)
const int _iccMarker = jpegApp0 + 2;

/// Size of non-profile data in APP2 marker (identifying string + seq info)
const int _iccOverheadLen = 14;

/// Maximum data length of a JPEG marker
const int _maxBytesInMarker = 65533;

/// Maximum profile data bytes that fit in a single APP2 marker
const int _maxDataBytesInMarker = _maxBytesInMarker - _iccOverheadLen;

// ============================================================
// Public API
// ============================================================

/// Write the given ICC profile data into a JPEG file.
///
/// This routine writes the given ICC profile data into a JPEG file.  It *must*
/// be called AFTER calling jpeg_start_compress() and BEFORE the first call to
/// jpeg_write_scanlines().  (This ordering ensures that the APP2 marker(s)
/// will appear after the SOI and JFIF or Adobe markers, but before all else.)
///
/// [cinfo] - The compression object.
/// [iccDataPtr] - The ICC profile data bytes.
/// [iccDataLen] - Length of the ICC profile data.
void jpegWriteIccProfile(
  JpegCompress cinfo,
  List<int> iccDataPtr,
  int iccDataLen,
) {
  int numMarkers; // total number of markers we'll write
  int curMarker = 1; // per spec, counting starts at 1
  int length; // number of bytes to write in this marker
  int dataOffset = 0;

  if (iccDataPtr.isEmpty || iccDataLen == 0) {
    errexit(cinfo, JMessageCode.jerrBufferSize);
  }
  if (cinfo.globalState < cStateScanning) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Calculate the number of markers we'll need, rounding up of course
  numMarkers = iccDataLen ~/ _maxDataBytesInMarker;
  if (numMarkers * _maxDataBytesInMarker != iccDataLen) {
    numMarkers++;
  }

  while (iccDataLen > 0) {
    // length of profile to put in this marker
    length = iccDataLen;
    if (length > _maxDataBytesInMarker) {
      length = _maxDataBytesInMarker;
    }
    iccDataLen -= length;

    // Write the JPEG marker header (APP2 code and marker length)
    cinfo.marker!.writeMarkerHeader!(
      cinfo,
      _iccMarker,
      length + _iccOverheadLen,
    );

    // Write the marker identifying string "ICC_PROFILE" (null-terminated).
    // We code it in this less-than-transparent way so that the code works
    // even if the local character set is not ASCII.
    cinfo.marker!.writeMarkerByte!(cinfo, 0x49);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x43);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x43);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x5F);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x50);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x52);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x4F);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x46);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x49);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x4C);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x45);
    cinfo.marker!.writeMarkerByte!(cinfo, 0x0);

    // Add the sequencing info
    cinfo.marker!.writeMarkerByte!(cinfo, curMarker);
    cinfo.marker!.writeMarkerByte!(cinfo, numMarkers);

    // Add the profile data
    for (int i = 0; i < length; i++) {
      cinfo.marker!.writeMarkerByte!(cinfo, iccDataPtr[dataOffset + i]);
    }
    dataOffset += length;
    curMarker++;
  }
}
