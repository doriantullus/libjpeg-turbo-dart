/*
 * jdmarker.dart
 *
 * Dart port of jdmarker.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1998, Thomas G. Lane.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2012, 2015, 2022, 2024, 2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains routines to decode JPEG datastream markers.
 * Most of the complexity arises from our desire to support input
 * suspension: if not all of the data for a marker is available,
 * we must exit back to the application.  On resumption, we reprocess
 * the marker.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jmemmgr.dart';
import 'jutils.dart';

// ============================================================
// JPEG marker codes
// ============================================================

const int mSof0 = 0xc0;
const int mSof1 = 0xc1;
const int mSof2 = 0xc2;
const int mSof3 = 0xc3;
const int mSof5 = 0xc5;
const int mSof6 = 0xc6;
const int mSof7 = 0xc7;
const int mJpg = 0xc8;
const int mSof9 = 0xc9;
const int mSof10 = 0xca;
const int mSof11 = 0xcb;
const int mSof13 = 0xcd;
const int mSof14 = 0xce;
const int mSof15 = 0xcf;
const int mDht = 0xc4;
const int mDac = 0xcc;
const int mRst0 = 0xd0;
const int mRst1 = 0xd1;
const int mRst2 = 0xd2;
const int mRst3 = 0xd3;
const int mRst4 = 0xd4;
const int mRst5 = 0xd5;
const int mRst6 = 0xd6;
const int mRst7 = 0xd7;
const int mSoi = 0xd8;
const int mEoi = 0xd9;
const int mSos = 0xda;
const int mDqt = 0xdb;
const int mDnl = 0xdc;
const int mDri = 0xdd;
const int mDhp = 0xde;
const int mExp = 0xdf;
const int mApp0 = 0xe0;
const int mApp1 = 0xe1;
const int mApp2 = 0xe2;
const int mApp3 = 0xe3;
const int mApp4 = 0xe4;
const int mApp5 = 0xe5;
const int mApp6 = 0xe6;
const int mApp7 = 0xe7;
const int mApp8 = 0xe8;
const int mApp9 = 0xe9;
const int mApp10 = 0xea;
const int mApp11 = 0xeb;
const int mApp12 = 0xec;
const int mApp13 = 0xed;
const int mApp14 = 0xee;
const int mApp15 = 0xef;
const int mJpg0 = 0xf0;
const int mJpg13 = 0xfd;
const int mCom = 0xfe;
const int mTem = 0x01;
const int mError = 0x100;

// ============================================================
// Marker data lengths
// ============================================================

const int app0DataLen = 14;
const int app14DataLen = 12;
const int appnDataLen = 14;

// ============================================================
// Private marker reader state (mirrors my_marker_reader)
// ============================================================

class MyMarkerReader extends JpegMarkerReader {
  // Application-overridable marker processing methods
  bool Function(JpegDecompress cinfo)? processCom;
  List<bool Function(JpegDecompress cinfo)?> processAppn =
      List<bool Function(JpegDecompress cinfo)?>.filled(16, null);

  // Limit on marker data length to save for each marker type
  int lengthLimitCom = 0;
  List<int> lengthLimitAppn = List<int>.filled(16, 0);

  // Status of COM/APPn marker saving
  JpegSavedMarker? curMarker;
  int bytesRead = 0;

  // Committed restart point for [_withRewind] (emulates the C INPUT_SYNC
  // discipline).  Routines that make partial progress durable across a
  // suspension (saveMarkerReal) advance it mid-call.
  List<int> syncBuffer = const [];
  int syncNextInputByte = 0;
  int syncBytesInBuffer = 0;
}

// ============================================================
// Input byte reading helpers (mirroring INPUT_BYTE / INPUT_2BYTES macros)
// ============================================================

/// Read one byte from the data source. Returns -1 if suspended.
int _inputByte(JpegDecompress cinfo) {
  final src = cinfo.src!;
  if (src.bytesInBuffer == 0) {
    if (!src.fillInputBuffer!(cinfo)) {
      return -1; // suspended
    }
    // reload local copies after fill
  }
  final v = src.buffer[src.nextInputByte];
  src.nextInputByte++;
  src.bytesInBuffer--;
  return v;
}

/// Read two bytes as unsigned 16-bit integer. Returns -1 if suspended.
int _input2Bytes(JpegDecompress cinfo) {
  final hi = _inputByte(cinfo);
  if (hi < 0) return -1;
  final lo = _inputByte(cinfo);
  if (lo < 0) return -1;
  return (hi << 8) | lo;
}

// ============================================================
// Individual marker parsers
// ============================================================

/// Process an SOI marker.
bool _getSoi(JpegDecompress cinfo) {
  tracems(cinfo, 1, JMessageCode.jtrcSoi);

  if (cinfo.marker!.sawSoi) {
    errexit(cinfo, JMessageCode.jerrSoiDuplicate);
  }

  // Reset all parameters that are defined to be reset by SOI
  for (int i = 0; i < numArithTbls; i++) {
    cinfo.arithDcL[i] = 0;
    cinfo.arithDcU[i] = 1;
    cinfo.arithAcK[i] = 5;
  }
  cinfo.restartInterval = 0;

  // Set initial assumptions for colorspace etc
  cinfo.jpegColorSpace = JColorSpace.unknown;
  cinfo.ccir601Sampling = false;

  cinfo.sawJfifMarker = false;
  cinfo.jfifMajorVersion = 1;
  cinfo.jfifMinorVersion = 1;
  cinfo.densityUnit = 0;
  cinfo.xDensity = 1;
  cinfo.yDensity = 1;
  cinfo.sawAdobeMarker = false;
  cinfo.adobeTransform = 0;

  cinfo.marker!.sawSoi = true;
  return true;
}

/// Process a SOFn marker.
bool _getSof(JpegDecompress cinfo, bool isProg, bool isLossless, bool isArith) {
  if (cinfo.marker!.sawSof) {
    errexit(cinfo, JMessageCode.jerrSofDuplicate);
  }

  cinfo.progressiveMode = isProg;
  if (cinfo.master != null) cinfo.master!.lossless = isLossless;
  cinfo.arithCode = isArith;

  // Progressive JPEGs have multiple scans.
  if (isProg) {
    cinfo.inputctl!.hasMultipleScans = true;
  }

  final length = _input2Bytes(cinfo);
  if (length < 0) return false;

  final dataPrecision = _inputByte(cinfo);
  if (dataPrecision < 0) return false;
  cinfo.dataPrecision = dataPrecision;
  if (cinfo.master != null) cinfo.master!.jpegDataPrecision = dataPrecision;

  final imageHeight = _input2Bytes(cinfo);
  if (imageHeight < 0) return false;
  cinfo.imageHeight = imageHeight;

  final imageWidth = _input2Bytes(cinfo);
  if (imageWidth < 0) return false;
  cinfo.imageWidth = imageWidth;

  final numComponents = _inputByte(cinfo);
  if (numComponents < 0) return false;
  cinfo.numComponents = numComponents;

  tracems4(
    cinfo,
    1,
    JMessageCode.jtrcSof,
    cinfo.unreadMarker,
    cinfo.imageWidth,
    cinfo.imageHeight,
    cinfo.numComponents,
  );

  // Sanity check
  if (cinfo.imageHeight <= 0 ||
      cinfo.imageWidth <= 0 ||
      cinfo.numComponents <= 0) {
    errexit(cinfo, JMessageCode.jerrEmptyImage);
  }

  final remaining = length - 8;
  if (remaining != cinfo.numComponents * 3) {
    errexit(cinfo, JMessageCode.jerrBadLength);
  }

  // Allocate comp_info if not already done
  if (cinfo.compInfo.isEmpty) {
    cinfo.compInfo = List<JpegComponentInfo>.generate(
      cinfo.numComponents,
      (_) => JpegComponentInfo(),
    );
  }

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    compptr.componentIndex = ci;

    final componentId = _inputByte(cinfo);
    if (componentId < 0) return false;
    compptr.componentId = componentId;

    final c = _inputByte(cinfo);
    if (c < 0) return false;
    compptr.hSampFactor = (c >> 4) & 15;
    compptr.vSampFactor = c & 15;

    final quantTblNo = _inputByte(cinfo);
    if (quantTblNo < 0) return false;
    compptr.quantTblNo = quantTblNo;

    tracems4(
      cinfo,
      1,
      JMessageCode.jtrcSofComponent,
      compptr.componentId,
      compptr.hSampFactor,
      compptr.vSampFactor,
      compptr.quantTblNo,
    );
  }

  // Compute max sampling factors needed by downstream modules (upsampler, etc.)
  cinfo.maxHSampFactor = 1;
  cinfo.maxVSampFactor = 1;
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    if (compptr.hSampFactor > cinfo.maxHSampFactor)
      cinfo.maxHSampFactor = compptr.hSampFactor;
    if (compptr.vSampFactor > cinfo.maxVSampFactor)
      cinfo.maxVSampFactor = compptr.vSampFactor;
  }

  cinfo.marker!.sawSof = true;
  return true;
}

/// Process a SOS marker.
bool _getSos(JpegDecompress cinfo) {
  if (!cinfo.marker!.sawSof) {
    errexit(cinfo, JMessageCode.jerrSosNoSof);
  }

  final length = _input2Bytes(cinfo);
  if (length < 0) return false;

  final n = _inputByte(cinfo);
  if (n < 0) return false;

  tracems1(cinfo, 1, JMessageCode.jtrcSos, n);

  if (length != (n * 2 + 6) || n < 1 || n > maxCompsInScan) {
    errexit(cinfo, JMessageCode.jerrBadLength);
  }

  cinfo.compsInScan = n;

  // Collect the component-spec parameters
  for (int i = 0; i < n; i++) {
    final cc = _inputByte(cinfo);
    if (cc < 0) return false;
    final c = _inputByte(cinfo);
    if (c < 0) return false;

    // Find matching component
    JpegComponentInfo? compptr;
    for (int ci = 0; ci < cinfo.numComponents && ci < maxCompsInScan; ci++) {
      if (cc == cinfo.compInfo[ci].componentId) {
        compptr = cinfo.compInfo[ci];
        break;
      }
    }

    if (compptr == null) {
      errexit1(cinfo, JMessageCode.jerrBadComponentId, cc);
    }

    cinfo.curCompInfo[i] = compptr;
    compptr.dcTblNo = (c >> 4) & 15;
    compptr.acTblNo = c & 15;

    tracems3(
      cinfo,
      1,
      JMessageCode.jtrcSosComponent,
      cc,
      compptr.dcTblNo,
      compptr.acTblNo,
    );

    // This CSi should differ from previous CSi
    for (int pi = 0; pi < i; pi++) {
      if (cinfo.curCompInfo[pi] == compptr) {
        errexit1(cinfo, JMessageCode.jerrBadComponentId, cc);
      }
    }
  }

  // Collect the additional scan parameters Ss, Se, Ah/Al.
  final ss = _inputByte(cinfo);
  if (ss < 0) return false;
  cinfo.ss = ss;

  final se = _inputByte(cinfo);
  if (se < 0) return false;
  cinfo.se = se;

  final c = _inputByte(cinfo);
  if (c < 0) return false;
  cinfo.ah = (c >> 4) & 15;
  cinfo.al = c & 15;

  tracems4(
    cinfo,
    1,
    JMessageCode.jtrcSosParams,
    cinfo.ss,
    cinfo.se,
    cinfo.ah,
    cinfo.al,
  );

  // Prepare to scan data & restart markers
  cinfo.marker!.nextRestartNum = 0;

  // Count another SOS marker
  cinfo.inputScanNumber++;

  return true;
}

/// Process a DAC marker.
bool _getDac(JpegDecompress cinfo) {
  var length = _input2Bytes(cinfo);
  if (length < 0) return false;
  length -= 2;

  while (length > 0) {
    final index = _inputByte(cinfo);
    if (index < 0) return false;
    final val = _inputByte(cinfo);
    if (val < 0) return false;

    length -= 2;

    tracems2(cinfo, 1, JMessageCode.jtrcDac, index, val);

    if (index < 0 || index >= 2 * numArithTbls) {
      errexit1(cinfo, JMessageCode.jerrDacIndex, index);
    }

    if (index >= numArithTbls) {
      // define AC table
      cinfo.arithAcK[index - numArithTbls] = val & 0xFF;
    } else {
      // define DC table
      cinfo.arithDcL[index] = val & 0x0F;
      cinfo.arithDcU[index] = (val >> 4) & 0x0F;
      if (cinfo.arithDcL[index] > cinfo.arithDcU[index]) {
        errexit1(cinfo, JMessageCode.jerrDacValue, val);
      }
    }
  }

  if (length != 0) {
    errexit(cinfo, JMessageCode.jerrBadLength);
  }

  return true;
}

/// Process a DHT marker.
bool _getDht(JpegDecompress cinfo) {
  var length = _input2Bytes(cinfo);
  if (length < 0) return false;
  length -= 2;

  while (length > 16) {
    final index = _inputByte(cinfo);
    if (index < 0) return false;

    tracems1(cinfo, 1, JMessageCode.jtrcDht, index);

    final bits = List<int>.filled(17, 0);
    int count = 0;
    for (int i = 1; i <= 16; i++) {
      final b = _inputByte(cinfo);
      if (b < 0) return false;
      bits[i] = b;
      count += bits[i];
    }

    length -= 1 + 16;

    tracems8(
      cinfo,
      2,
      JMessageCode.jtrcHuffbits,
      bits[1],
      bits[2],
      bits[3],
      bits[4],
      bits[5],
      bits[6],
      bits[7],
      bits[8],
    );
    tracems8(
      cinfo,
      2,
      JMessageCode.jtrcHuffbits,
      bits[9],
      bits[10],
      bits[11],
      bits[12],
      bits[13],
      bits[14],
      bits[15],
      bits[16],
    );

    if (count > 256 || count > length) {
      errexit(cinfo, JMessageCode.jerrBadHuffTable);
    }

    final huffval = List<int>.filled(256, 0);
    for (int i = 0; i < count; i++) {
      final v = _inputByte(cinfo);
      if (v < 0) return false;
      huffval[i] = v;
    }
    // Remaining entries already 0

    length -= count;

    JHuffTbl? htblptr;
    int tableIndex;
    if (index & 0x10 != 0) {
      // AC table definition
      tableIndex = index - 0x10;
      if (tableIndex < 0 || tableIndex >= numHuffTbls) {
        errexit1(cinfo, JMessageCode.jerrDhtIndex, tableIndex);
      }
      if (cinfo.acHuffTblPtrs[tableIndex] == null) {
        cinfo.acHuffTblPtrs[tableIndex] = jpegAllocHuffTable(cinfo);
      }
      htblptr = cinfo.acHuffTblPtrs[tableIndex]!;
    } else {
      // DC table definition
      tableIndex = index;
      if (tableIndex < 0 || tableIndex >= numHuffTbls) {
        errexit1(cinfo, JMessageCode.jerrDhtIndex, tableIndex);
      }
      if (cinfo.dcHuffTblPtrs[tableIndex] == null) {
        cinfo.dcHuffTblPtrs[tableIndex] = jpegAllocHuffTable(cinfo);
      }
      htblptr = cinfo.dcHuffTblPtrs[tableIndex]!;
    }

    for (int i = 0; i < 17; i++) {
      htblptr.bits[i] = bits[i];
    }
    for (int i = 0; i < 256; i++) {
      htblptr.huffval[i] = huffval[i];
    }
  }

  if (length != 0) {
    errexit(cinfo, JMessageCode.jerrBadLength);
  }

  return true;
}

/// Process a DQT marker.
bool _getDqt(JpegDecompress cinfo) {
  final err = cinfo.err as JpegErrorMgr;

  var length = _input2Bytes(cinfo);
  if (length < 0) return false;
  length -= 2;

  while (length > 0) {
    final n = _inputByte(cinfo);
    if (n < 0) return false;
    final prec = n >> 4;
    final tableIndex = n & 0x0F;

    tracems2(cinfo, 1, JMessageCode.jtrcDqt, tableIndex, prec);

    if (tableIndex >= numQuantTbls) {
      errexit1(cinfo, JMessageCode.jerrDqtIndex, tableIndex);
    }

    if (cinfo.quantTblPtrs[tableIndex] == null) {
      cinfo.quantTblPtrs[tableIndex] = jpegAllocQuantTable(cinfo);
    }
    final quantPtr = cinfo.quantTblPtrs[tableIndex]!;

    for (int i = 0; i < dctSize2; i++) {
      int tmp;
      if (prec != 0) {
        tmp = _input2Bytes(cinfo);
        if (tmp < 0) return false;
      } else {
        tmp = _inputByte(cinfo);
        if (tmp < 0) return false;
      }
      // Convert zigzag-order to natural array order
      quantPtr.quantval[jpegNaturalOrder[i]] = tmp;
    }

    if (err.traceLevel >= 2) {
      for (int i = 0; i < dctSize2; i += 8) {
        tracems8(
          cinfo,
          2,
          JMessageCode.jtrcQuantvals,
          quantPtr.quantval[i],
          quantPtr.quantval[i + 1],
          quantPtr.quantval[i + 2],
          quantPtr.quantval[i + 3],
          quantPtr.quantval[i + 4],
          quantPtr.quantval[i + 5],
          quantPtr.quantval[i + 6],
          quantPtr.quantval[i + 7],
        );
      }
    }

    length -= dctSize2 + 1;
    if (prec != 0) length -= dctSize2;
  }

  if (length != 0) {
    errexit(cinfo, JMessageCode.jerrBadLength);
  }

  return true;
}

/// Process a DRI marker.
bool _getDri(JpegDecompress cinfo) {
  final length = _input2Bytes(cinfo);
  if (length < 0) return false;

  if (length != 4) {
    errexit(cinfo, JMessageCode.jerrBadLength);
  }

  final tmp = _input2Bytes(cinfo);
  if (tmp < 0) return false;

  tracems1(cinfo, 1, JMessageCode.jtrcDri, tmp);

  cinfo.restartInterval = tmp;
  return true;
}

// ============================================================
// APPn and COM marker processing
// ============================================================

/// Examine first few bytes from an APP0.
void _examineApp0(
  JpegDecompress cinfo,
  List<int> data,
  int datalen,
  int remaining,
) {
  final totallen = datalen + remaining;

  if (datalen >= app0DataLen &&
      data[0] == 0x4A &&
      data[1] == 0x46 &&
      data[2] == 0x49 &&
      data[3] == 0x46 &&
      data[4] == 0) {
    // Found JFIF APP0 marker: save info
    cinfo.sawJfifMarker = true;
    cinfo.jfifMajorVersion = data[5];
    cinfo.jfifMinorVersion = data[6];
    cinfo.densityUnit = data[7];
    cinfo.xDensity = (data[8] << 8) + data[9];
    cinfo.yDensity = (data[10] << 8) + data[11];
    // Check version
    if (cinfo.jfifMajorVersion != 1) {
      warnms2(
        cinfo,
        JMessageCode.jwrnJfifMajor,
        cinfo.jfifMajorVersion,
        cinfo.jfifMinorVersion,
      );
    }
    tracems5(
      cinfo,
      1,
      JMessageCode.jtrcJfif,
      cinfo.jfifMajorVersion,
      cinfo.jfifMinorVersion,
      cinfo.xDensity,
      cinfo.yDensity,
      cinfo.densityUnit,
    );
    // Validate thumbnail dimensions
    if (data[12] != 0 || data[13] != 0) {
      tracems2(cinfo, 1, JMessageCode.jtrcJfifThumbnail, data[12], data[13]);
    }
    final tn = totallen - app0DataLen;
    if (tn != data[12] * data[13] * 3) {
      tracems1(cinfo, 1, JMessageCode.jtrcJfifBadthumbnailsize, tn);
    }
  } else if (datalen >= 6 &&
      data[0] == 0x4A &&
      data[1] == 0x46 &&
      data[2] == 0x58 &&
      data[3] == 0x58 &&
      data[4] == 0) {
    // Found JFIF "JFXX" extension APP0 marker
    switch (data[5]) {
      case 0x10:
        tracems1(cinfo, 1, JMessageCode.jtrcThumbJpeg, totallen);
        break;
      case 0x11:
        tracems1(cinfo, 1, JMessageCode.jtrcThumbPalette, totallen);
        break;
      case 0x13:
        tracems1(cinfo, 1, JMessageCode.jtrcThumbRgb, totallen);
        break;
      default:
        tracems2(cinfo, 1, JMessageCode.jtrcJfifExtension, data[5], totallen);
        break;
    }
  } else {
    // Start of APP0 does not match "JFIF" or "JFXX", or too short
    tracems1(cinfo, 1, JMessageCode.jtrcApp0, totallen);
  }
}

/// Examine first few bytes from an APP14.
void _examineApp14(
  JpegDecompress cinfo,
  List<int> data,
  int datalen,
  int remaining,
) {
  if (datalen >= app14DataLen &&
      data[0] == 0x41 &&
      data[1] == 0x64 &&
      data[2] == 0x6F &&
      data[3] == 0x62 &&
      data[4] == 0x65) {
    // Found Adobe APP14 marker
    final version = (data[5] << 8) + data[6];
    final flags0 = (data[7] << 8) + data[8];
    final flags1 = (data[9] << 8) + data[10];
    final transform = data[11];
    tracems4(
      cinfo,
      1,
      JMessageCode.jtrcAdobe,
      version,
      flags0,
      flags1,
      transform,
    );
    cinfo.sawAdobeMarker = true;
    cinfo.adobeTransform = transform;
  } else {
    // Start of APP14 does not match "Adobe", or too short
    tracems1(cinfo, 1, JMessageCode.jtrcApp14, datalen + remaining);
  }
}

/// Process an APP0 or APP14 marker without saving it.
bool _getInterestingAppn(JpegDecompress cinfo) {
  var length = _input2Bytes(cinfo);
  if (length < 0) return false;
  length -= 2;

  // Get the interesting part of the marker data
  int numtoread;
  if (length >= appnDataLen) {
    numtoread = appnDataLen;
  } else if (length > 0) {
    numtoread = length;
  } else {
    numtoread = 0;
  }

  final b = List<int>.filled(numtoread, 0);
  for (int i = 0; i < numtoread; i++) {
    final v = _inputByte(cinfo);
    if (v < 0) return false;
    b[i] = v;
  }
  length -= numtoread;

  // Process it
  switch (cinfo.unreadMarker) {
    case mApp0:
      _examineApp0(cinfo, b, numtoread, length);
      break;
    case mApp14:
      _examineApp14(cinfo, b, numtoread, length);
      break;
    default:
      errexit1(cinfo, JMessageCode.jerrUnknownMarker, cinfo.unreadMarker);
  }

  // Skip any remaining data
  if (length > 0) {
    cinfo.src!.skipInputData!(cinfo, length);
  }

  return true;
}

/// Save an APPn or COM marker into the marker list.
bool saveMarkerReal(JpegDecompress cinfo) {
  final marker = cinfo.marker as MyMarkerReader;
  final src = cinfo.src!;
  var curMarker = marker.curMarker;
  int bytesRead, dataLength;
  List<int> data;
  var length = 0;

  if (curMarker == null) {
    // Begin reading a marker.
    length = _input2Bytes(cinfo);
    if (length < 0) return false;
    length -= 2;

    dataLength = 0;
    data = const [];
    if (length >= 0) {
      // Figure out how much we want to save.
      int limit;
      if (cinfo.unreadMarker == mCom) {
        limit = marker.lengthLimitCom;
      } else {
        limit = marker.lengthLimitAppn[cinfo.unreadMarker - mApp0];
      }
      if (length < limit) limit = length;
      // Allocate and initialize the marker item.
      curMarker = JpegSavedMarker();
      curMarker.next = null;
      curMarker.marker = cinfo.unreadMarker;
      curMarker.originalLength = length;
      curMarker.dataLength = limit;
      curMarker.data = List<int>.filled(limit, 0);
      data = curMarker.data;
      dataLength = limit;
      marker.curMarker = curMarker;
      marker.bytesRead = 0;
    }
    bytesRead = 0;
  } else {
    // Resume reading a marker.
    bytesRead = marker.bytesRead;
    dataLength = curMarker.dataLength;
    data = curMarker.data;
  }

  while (bytesRead < dataLength) {
    // Move the restart point to here (C INPUT_SYNC): bytes already copied
    // out stay consumed if we suspend below.
    marker.syncBuffer = src.buffer;
    marker.syncNextInputByte = src.nextInputByte;
    marker.syncBytesInBuffer = src.bytesInBuffer;
    marker.bytesRead = bytesRead;
    // If there's not at least one byte in buffer, suspend.
    if (src.bytesInBuffer == 0) {
      if (!src.fillInputBuffer!(cinfo)) return false;
    }
    // Copy bytes with reasonable rapidity.
    while (bytesRead < dataLength && src.bytesInBuffer > 0) {
      data[bytesRead++] = src.buffer[src.nextInputByte++];
      src.bytesInBuffer--;
    }
  }

  // Done reading what we want to read.
  if (curMarker != null) {
    // Add new marker to end of list.
    if (cinfo.markerList == null || cinfo.master?.markerListEnd == null) {
      cinfo.markerList = curMarker;
      cinfo.master?.markerListEnd = curMarker;
    } else {
      cinfo.master!.markerListEnd!.next = curMarker;
      cinfo.master!.markerListEnd = curMarker;
    }
    // Calc remaining data length.
    length = curMarker.originalLength - dataLength;
  }
  // Reset to initial state for next marker.
  marker.curMarker = null;

  // Process the marker if interesting; else just make a generic trace msg.
  switch (cinfo.unreadMarker) {
    case mApp0:
      _examineApp0(cinfo, data, dataLength, length);
      break;
    case mApp14:
      _examineApp14(cinfo, data, dataLength, length);
      break;
    default:
      tracems2(
        cinfo,
        1,
        JMessageCode.jtrcMiscMarker,
        cinfo.unreadMarker,
        dataLength + length,
      );
      break;
  }

  // Skip any remaining data -- could be lots.
  if (length > 0) {
    cinfo.src!.skipInputData!(cinfo, length);
  }

  return true;
}

/// Public alias for [_skipVariable] (used by jpegSaveMarkers).
bool skipVariableReal(JpegDecompress cinfo) => _skipVariable(cinfo);

/// Public alias for [_getInterestingAppn] (used by jpegSaveMarkers).
bool getInterestingAppnReal(JpegDecompress cinfo) => _getInterestingAppn(cinfo);

/// Skip over an unknown or uninteresting variable-length marker.
bool _skipVariable(JpegDecompress cinfo) {
  var length = _input2Bytes(cinfo);
  if (length < 0) return false;
  length -= 2;

  tracems2(cinfo, 1, JMessageCode.jtrcMiscMarker, cinfo.unreadMarker, length);

  if (length > 0) {
    cinfo.src!.skipInputData!(cinfo, length);
  }

  return true;
}

// ============================================================
// next_marker / first_marker
// ============================================================

/// Find the next JPEG marker, save it in cinfo.unreadMarker.
/// Returns false if suspended.
bool _nextMarker(JpegDecompress cinfo) {
  int c;

  for (;;) {
    c = _inputByte(cinfo);
    if (c < 0) return false;

    // Skip any non-FF bytes
    while (c != 0xFF) {
      cinfo.marker!.discardedBytes++;
      c = _inputByte(cinfo);
      if (c < 0) return false;
    }

    // Swallow any duplicate FF bytes
    do {
      c = _inputByte(cinfo);
      if (c < 0) return false;
    } while (c == 0xFF);

    if (c != 0) {
      break; // found a valid marker
    }
    // Found a stuffed-zero data sequence (FF/00), discard and try again
    cinfo.marker!.discardedBytes += 2;
  }

  if (cinfo.marker!.discardedBytes != 0) {
    warnms2(
      cinfo,
      JMessageCode.jwrnExtraneousData,
      cinfo.marker!.discardedBytes,
      c,
    );
    cinfo.marker!.discardedBytes = 0;
  }

  cinfo.unreadMarker = c;
  return true;
}

/// Like next_marker, but used to obtain the initial SOI marker.
bool _firstMarker(JpegDecompress cinfo) {
  final c = _inputByte(cinfo);
  if (c < 0) return false;
  final c2 = _inputByte(cinfo);
  if (c2 < 0) return false;

  if (c != 0xFF || c2 != mSoi) {
    errexit2(cinfo, JMessageCode.jerrNoSoi, c, c2);
  }

  cinfo.unreadMarker = c2;
  return true;
}

// ============================================================
// read_markers — the main marker reading loop
// ============================================================

/// Run a marker routine with the C INPUT_SYNC discipline emulated.
///
/// The C marker routines read through local pointer copies and only commit
/// them to the source manager (INPUT_SYNC) on success, so a routine that
/// suspends leaves the source positioned at the segment start and simply
/// re-parses the whole segment when called again.  The Dart routines consume
/// directly from the source instead, so we snapshot the source position into
/// the marker reader's sync fields and rewind to them when the routine
/// suspends.  (The suspension contract already requires the application to
/// retain data from the last committed position onward, so the rewound bytes
/// are still available.)  A routine that commits partial progress itself
/// (saveMarkerReal, mirroring C's mid-loop INPUT_SYNC) advances the sync
/// fields, so its consumed bytes survive the rewind.
bool _withRewind(JpegDecompress cinfo, bool Function(JpegDecompress) fn) {
  final marker = cinfo.marker as MyMarkerReader;
  final src = cinfo.src!;
  marker.syncBuffer = src.buffer;
  marker.syncNextInputByte = src.nextInputByte;
  marker.syncBytesInBuffer = src.bytesInBuffer;
  if (fn(cinfo)) return true;
  src.buffer = marker.syncBuffer;
  src.nextInputByte = marker.syncNextInputByte;
  src.bytesInBuffer = marker.syncBytesInBuffer;
  return false;
}

/// Read markers until SOS or EOI.
/// Returns [jpegSuspended], [jpegReachedSos], or [jpegReachedEoi].
int readMarkers(JpegDecompress cinfo) {
  final marker = cinfo.marker as MyMarkerReader;

  for (;;) {
    // Collect the marker proper, unless we already did.
    if (cinfo.unreadMarker == 0) {
      if (!cinfo.marker!.sawSoi) {
        if (!_withRewind(cinfo, _firstMarker)) {
          return jpegSuspended;
        }
      } else {
        if (!_withRewind(cinfo, _nextMarker)) {
          return jpegSuspended;
        }
      }
    }

    switch (cinfo.unreadMarker) {
      case mSoi:
        if (!_withRewind(cinfo, _getSoi)) return jpegSuspended;
        break;

      case mSof0:
      case mSof1:
        if (!_withRewind(cinfo, (c) => _getSof(c, false, false, false))) {
          return jpegSuspended;
        }
        break;

      case mSof2:
        if (!_withRewind(cinfo, (c) => _getSof(c, true, false, false))) {
          return jpegSuspended;
        }
        break;

      case mSof3:
        if (!_withRewind(cinfo, (c) => _getSof(c, false, true, false))) {
          return jpegSuspended;
        }
        break;

      case mSof9:
        if (!_withRewind(cinfo, (c) => _getSof(c, false, false, true))) {
          return jpegSuspended;
        }
        break;

      case mSof10:
        if (!_withRewind(cinfo, (c) => _getSof(c, true, false, true))) {
          return jpegSuspended;
        }
        break;

      case mSof11:
        if (!_withRewind(cinfo, (c) => _getSof(c, false, true, true))) {
          return jpegSuspended;
        }
        break;

      case mSof5:
      case mSof6:
      case mSof7:
      case mJpg:
      case mSof13:
      case mSof14:
      case mSof15:
        errexit1(cinfo, JMessageCode.jerrSofUnsupported, cinfo.unreadMarker);

      case mSos:
        if (!_withRewind(cinfo, _getSos)) return jpegSuspended;
        cinfo.unreadMarker = 0;
        return jpegReachedSos;

      case mEoi:
        tracems(cinfo, 1, JMessageCode.jtrcEoi);
        cinfo.unreadMarker = 0;
        cinfo.inputctl!.eoiReached = true;
        return jpegReachedEoi;

      case mDac:
        if (!_withRewind(cinfo, _getDac)) return jpegSuspended;
        break;

      case mDht:
        if (!_withRewind(cinfo, _getDht)) return jpegSuspended;
        break;

      case mDqt:
        if (!_withRewind(cinfo, _getDqt)) return jpegSuspended;
        break;

      case mDri:
        if (!_withRewind(cinfo, _getDri)) return jpegSuspended;
        break;

      case mApp0:
      case mApp1:
      case mApp2:
      case mApp3:
      case mApp4:
      case mApp5:
      case mApp6:
      case mApp7:
      case mApp8:
      case mApp9:
      case mApp10:
      case mApp11:
      case mApp12:
      case mApp13:
      case mApp14:
      case mApp15:
        final idx = cinfo.unreadMarker - mApp0;
        if (!_withRewind(cinfo, marker.processAppn[idx]!)) return jpegSuspended;
        break;

      case mCom:
        if (!_withRewind(cinfo, marker.processCom!)) return jpegSuspended;
        break;

      case mRst0:
      case mRst1:
      case mRst2:
      case mRst3:
      case mRst4:
      case mRst5:
      case mRst6:
      case mRst7:
      case mTem:
        tracems1(cinfo, 1, JMessageCode.jtrcParmlessMarker, cinfo.unreadMarker);
        break;

      case mDnl:
        if (!_withRewind(cinfo, _skipVariable)) return jpegSuspended;
        break;

      default:
        errexit1(cinfo, JMessageCode.jerrUnknownMarker, cinfo.unreadMarker);
    }

    // Successfully processed marker, so reset state variable
    cinfo.unreadMarker = 0;
  }
}

// ============================================================
// read_restart_marker
// ============================================================

/// Read a restart marker.
/// Returns false if suspended.
bool readRestartMarker(JpegDecompress cinfo) {
  // Obtain a marker unless we already did.
  if (cinfo.unreadMarker == 0) {
    if (!_withRewind(cinfo, _nextMarker)) {
      return false;
    }
  }

  if (cinfo.unreadMarker == mRst0 + cinfo.marker!.nextRestartNum) {
    // Normal case — swallow the marker and let entropy decoder continue
    tracems1(cinfo, 3, JMessageCode.jtrcRst, cinfo.marker!.nextRestartNum);
    cinfo.unreadMarker = 0;
  } else {
    // The restart markers have been messed up.
    // Let the data source manager determine how to resync.
    if (!cinfo.src!.resyncToRestart!(cinfo, cinfo.marker!.nextRestartNum)) {
      return false;
    }
  }

  // Update next-restart state
  cinfo.marker!.nextRestartNum = (cinfo.marker!.nextRestartNum + 1) & 7;

  return true;
}

// ============================================================
// jpeg_resync_to_restart
// ============================================================

/// Default resync_to_restart method.
bool jpegResyncToRestart(JpegDecompress cinfo, int desired) {
  int marker = cinfo.unreadMarker;
  int action = 1;

  // Always put up a warning
  warnms2(cinfo, JMessageCode.jwrnMustResync, marker, desired);

  for (;;) {
    if (marker < mSof0) {
      action = 2; // invalid marker
    } else if (marker < mRst0 || marker > mRst7) {
      action = 3; // valid non-restart marker
    } else {
      if (marker == mRst0 + ((desired + 1) & 7) ||
          marker == mRst0 + ((desired + 2) & 7)) {
        action = 3; // one of the next two expected restarts
      } else if (marker == mRst0 + ((desired - 1) & 7) ||
          marker == mRst0 + ((desired - 2) & 7)) {
        action = 2; // a prior restart, so advance
      } else {
        action = 1; // desired restart or too far away
      }
    }

    tracems2(cinfo, 4, JMessageCode.jtrcRecoveryAction, marker, action);

    switch (action) {
      case 1:
        // Discard marker and let entropy decoder resume
        cinfo.unreadMarker = 0;
        return true;
      case 2:
        // Scan to the next marker, and repeat
        if (!_withRewind(cinfo, _nextMarker)) return false;
        marker = cinfo.unreadMarker;
        break;
      case 3:
        // Return without advancing past this marker
        return true;
    }
  }
}

// ============================================================
// reset_marker_reader
// ============================================================

/// Reset marker processing state to begin a fresh datastream.
void resetMarkerReader(JpegDecompress cinfo) {
  final marker = cinfo.marker as MyMarkerReader;

  cinfo.compInfo = []; // until allocated by get_sof
  cinfo.inputScanNumber = 0;
  cinfo.unreadMarker = 0;
  marker.sawSoi = false;
  marker.sawSof = false;
  marker.discardedBytes = 0;
  marker.curMarker = null;
}

// ============================================================
// jinit_marker_reader
// ============================================================

/// Initialize the marker reader module.
void jinitMarkerReader(JpegDecompress cinfo) {
  final marker = MyMarkerReader();

  cinfo.marker = marker;

  // Initialize public method pointers
  marker.resetMarkerReader = resetMarkerReader;
  marker.readMarkers = readMarkers;
  marker.readRestartMarker = readRestartMarker;

  // Initialize COM/APPn processing.
  // By default, we examine and then discard APP0 and APP14,
  // but simply discard COM and all other APPn.
  marker.processCom = _skipVariable;
  marker.lengthLimitCom = 0;
  for (int i = 0; i < 16; i++) {
    marker.processAppn[i] = _skipVariable;
    marker.lengthLimitAppn[i] = 0;
  }
  marker.processAppn[0] = _getInterestingAppn;
  marker.processAppn[14] = _getInterestingAppn;

  // Reset marker processing state
  resetMarkerReader(cinfo);
}
