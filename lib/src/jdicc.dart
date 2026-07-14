/*
 * jdicc.dart
 *
 * Copyright (C) 1997-1998, Thomas G. Lane, Todd Newman.
 * Copyright (C) 2017, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file provides code to read International Color Consortium (ICC) device
 * profiles embedded in JFIF JPEG image files.  The ICC has defined a standard
 * for including such data in JPEG "APP2" markers.  The code given here does
 * not know anything about the internal structure of the ICC profile data; it
 * just knows how to get the profile data from a JPEG file while reading it.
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

/// Sufficient since marker numbers are bytes
const int _maxSeqNo = 255;

// ============================================================
// Internal helpers
// ============================================================

/// Handy subroutine to test whether a saved marker is an ICC profile marker.
bool _markerIsIcc(JpegSavedMarker marker) {
  return marker.marker == _iccMarker &&
      marker.dataLength >= _iccOverheadLen &&
      // verify the identifying string
      marker.data[0] == 0x49 &&
      marker.data[1] == 0x43 &&
      marker.data[2] == 0x43 &&
      marker.data[3] == 0x5F &&
      marker.data[4] == 0x50 &&
      marker.data[5] == 0x52 &&
      marker.data[6] == 0x4F &&
      marker.data[7] == 0x46 &&
      marker.data[8] == 0x49 &&
      marker.data[9] == 0x4C &&
      marker.data[10] == 0x45 &&
      marker.data[11] == 0x0;
}

// ============================================================
// Public API
// ============================================================

/// Read the ICC profile data from a JPEG file being decompressed.
///
/// See if there was an ICC profile in the JPEG file being read; if so,
/// reassemble and return the profile data.
///
/// Returns `true` if an ICC profile was found, `false` if not.
/// If `true` is returned, [cinfo.iccProfileData] is set to the profile data
/// bytes and [cinfo.iccProfileDataLen] is set to its length.
///
/// IMPORTANT: the data at [cinfo.iccProfileData] is freshly allocated and
/// should be released by the caller when no longer needed (set to null).
bool jpegReadIccProfile(JpegDecompress cinfo) {
  int numMarkers = 0;
  int seqNo;
  List<int> iccData = [];
  int totalLength;

  // marker_present[seq_no] = 1 if marker found
  List<int> markerPresent = List<int>.filled(_maxSeqNo + 1, 0);
  // size of profile data in marker
  List<int> dataLength = List<int>.filled(_maxSeqNo + 1, 0);
  // offset for data in marker
  List<int> dataOffset = List<int>.filled(_maxSeqNo + 1, 0);

  if (cinfo.globalState < dStateReady) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // This first pass over the saved markers discovers whether there are
  // any ICC markers and verifies the consistency of the marker numbering.

  for (seqNo = 1; seqNo <= _maxSeqNo; seqNo++) {
    markerPresent[seqNo] = 0;
  }

  JpegSavedMarker? marker = cinfo.markerList;
  while (marker != null) {
    if (_markerIsIcc(marker)) {
      if (numMarkers == 0) {
        numMarkers = marker.data[13];
      } else if (numMarkers != marker.data[13]) {
        warnms(
          cinfo,
          JMessageCode.jwrnBogusIcc,
        ); // inconsistent num_markers fields
        return false;
      }
      seqNo = marker.data[12];
      if (seqNo <= 0 || seqNo > numMarkers) {
        warnms(cinfo, JMessageCode.jwrnBogusIcc); // bogus sequence number
        return false;
      }
      if (markerPresent[seqNo] != 0) {
        warnms(cinfo, JMessageCode.jwrnBogusIcc); // duplicate sequence numbers
        return false;
      }
      markerPresent[seqNo] = 1;
      dataLength[seqNo] = marker.dataLength - _iccOverheadLen;
    }
    marker = marker.next;
  }

  if (numMarkers == 0) {
    return false;
  }

  // Check for missing markers, count total space needed,
  // compute offset of each marker's part of the data.

  totalLength = 0;
  for (seqNo = 1; seqNo <= numMarkers; seqNo++) {
    if (markerPresent[seqNo] == 0) {
      warnms(cinfo, JMessageCode.jwrnBogusIcc); // missing sequence number
      return false;
    }
    dataOffset[seqNo] = totalLength;
    totalLength += dataLength[seqNo];
  }

  if (totalLength == 0) {
    warnms(cinfo, JMessageCode.jwrnBogusIcc); // found only empty markers?
    return false;
  }

  // Allocate space for assembled data
  iccData = List<int>.filled(totalLength, 0);

  // and fill it in
  marker = cinfo.markerList;
  while (marker != null) {
    if (_markerIsIcc(marker)) {
      seqNo = marker.data[12];
      int dst = dataOffset[seqNo];
      int src = _iccOverheadLen;
      int len = dataLength[seqNo];
      for (int i = 0; i < len; i++) {
        iccData[dst + i] = marker.data[src + i];
      }
    }
    marker = marker.next;
  }

  // Return the data to the caller via fields on cinfo.
  cinfo.iccProfileData = iccData;
  cinfo.iccProfileDataLen = totalLength;

  return true;
}
