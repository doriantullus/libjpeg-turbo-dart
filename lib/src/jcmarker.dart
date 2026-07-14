/*
 * jcmarker.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1998, Thomas G. Lane.
 * Modified 2003-2010 by Guido Vollbeding.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2010, 2022, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains routines to write JPEG datastream markers.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jutils.dart';

// ============================================================
// JPEG marker codes
// ============================================================

const int _mSof0 = 0xc0;
const int _mSof1 = 0xc1;
const int _mSof2 = 0xc2;
const int _mSof3 = 0xc3;
const int _mSof9 = 0xc9;
const int _mSof10 = 0xca;
const int _mDht = 0xc4;
const int _mSoi = 0xd8;
const int _mEoi = 0xd9;
const int _mSos = 0xda;
const int _mDqt = 0xdb;
const int _mDac = 0xcc;
const int _mDri = 0xdd;
const int _mApp0 = 0xe0;
const int _mApp14 = 0xee;

// ============================================================
// Private marker writer state
// ============================================================

class _MyMarkerWriter extends JpegMarkerWriter {
  /// last DRI value emitted; 0 after SOI
  int lastRestartInterval = 0;
}

_MyMarkerWriter _getMarker(JpegCompress cinfo) =>
    cinfo.marker as _MyMarkerWriter;

// ============================================================
// Basic output routines
// ============================================================

/// Emit a byte.
void _emitByte(JpegCompress cinfo, int val) {
  final dest = cinfo.dest!;
  dest.buffer[dest.nextOutputByte++] = val & 0xFF;
  dest.freeInBuffer--;
  if (dest.freeInBuffer == 0) {
    if (!dest.emptyOutputBuffer!(cinfo)) {
      errexit(cinfo, JMessageCode.jerrCantSuspend);
    }
  }
}

/// Emit a marker code.
void _emitMarker(JpegCompress cinfo, int mark) {
  _emitByte(cinfo, 0xFF);
  _emitByte(cinfo, mark);
}

/// Emit a 2-byte integer; these are always MSB first in JPEG files.
void _emit2Bytes(JpegCompress cinfo, int value) {
  _emitByte(cinfo, (value >> 8) & 0xFF);
  _emitByte(cinfo, value & 0xFF);
}

// ============================================================
// Routines to write specific marker types
// ============================================================

/// Emit a DQT marker.
/// Returns the precision used (0 = 8bits, 1 = 16bits) for baseline checking.
int _emitDqt(JpegCompress cinfo, int index) {
  final qtbl = cinfo.quantTblPtrs[index];
  if (qtbl == null) {
    errexit1(cinfo, JMessageCode.jerrNoQuantTable, index);
  }

  int prec = 0;
  for (int i = 0; i < dctSize2; i++) {
    if (qtbl.quantval[i] > 255) prec = 1;
  }

  if (!qtbl.sentTable) {
    _emitMarker(cinfo, _mDqt);

    _emit2Bytes(cinfo, prec != 0 ? dctSize2 * 2 + 1 + 2 : dctSize2 + 1 + 2);

    _emitByte(cinfo, index + (prec << 4));

    for (int i = 0; i < dctSize2; i++) {
      // The table entries must be emitted in zigzag order.
      int qval = qtbl.quantval[jpegNaturalOrder[i]];
      if (prec != 0) {
        _emitByte(cinfo, (qval >> 8) & 0xFF);
      }
      _emitByte(cinfo, qval & 0xFF);
    }

    qtbl.sentTable = true;
  }

  return prec;
}

/// Emit a DHT marker.
void _emitDht(JpegCompress cinfo, int index, bool isAc) {
  JHuffTbl htbl;
  int outIndex;

  if (isAc) {
    htbl = cinfo.acHuffTblPtrs[index]!;
    outIndex = index + 0x10; // output index has AC bit set
  } else {
    htbl = cinfo.dcHuffTblPtrs[index]!;
    outIndex = index;
  }

  if (!htbl.sentTable) {
    _emitMarker(cinfo, _mDht);

    int length = 0;
    for (int i = 1; i <= 16; i++) {
      length += htbl.bits[i];
    }

    _emit2Bytes(cinfo, length + 2 + 1 + 16);
    _emitByte(cinfo, outIndex);

    for (int i = 1; i <= 16; i++) {
      _emitByte(cinfo, htbl.bits[i]);
    }

    for (int i = 0; i < length; i++) {
      _emitByte(cinfo, htbl.huffval[i]);
    }

    htbl.sentTable = true;
  }
}

/// Emit a DAC marker.
/// Since the useful info is so small, we want to emit all the tables in
/// one DAC marker.  Therefore this routine does its own scan of the table.
void _emitDac(JpegCompress cinfo) {
  final dcInUse = List<bool>.filled(numArithTbls, false);
  final acInUse = List<bool>.filled(numArithTbls, false);

  for (int i = 0; i < cinfo.compsInScan; i++) {
    final compptr = cinfo.curCompInfo[i];
    // DC needs no table for refinement scan
    if (cinfo.ss == 0 && cinfo.ah == 0) {
      dcInUse[compptr.dcTblNo] = true;
    }
    // AC needs no table when not present
    if (cinfo.se != 0) {
      acInUse[compptr.acTblNo] = true;
    }
  }

  int length = 0;
  for (int i = 0; i < numArithTbls; i++) {
    length += (dcInUse[i] ? 1 : 0) + (acInUse[i] ? 1 : 0);
  }

  if (length > 0) {
    _emitMarker(cinfo, _mDac);
    _emit2Bytes(cinfo, length * 2 + 2);

    for (int i = 0; i < numArithTbls; i++) {
      if (dcInUse[i]) {
        _emitByte(cinfo, i);
        _emitByte(cinfo, cinfo.arithDcL[i] + (cinfo.arithDcU[i] << 4));
      }
      if (acInUse[i]) {
        _emitByte(cinfo, i + 0x10);
        _emitByte(cinfo, cinfo.arithAcK[i]);
      }
    }
  }
}

/// Emit a DRI marker.
void _emitDri(JpegCompress cinfo) {
  _emitMarker(cinfo, _mDri);
  _emit2Bytes(cinfo, 4); // fixed length
  _emit2Bytes(cinfo, cinfo.restartInterval);
}

/// Emit a SOF marker.
void _emitSof(JpegCompress cinfo, int code) {
  _emitMarker(cinfo, code);

  _emit2Bytes(cinfo, 3 * cinfo.numComponents + 2 + 5 + 1); // length

  // Make sure image isn't bigger than SOF field can handle
  if (cinfo.jpegHeight > 65535 || cinfo.jpegWidth > 65535) {
    errexit1(cinfo, JMessageCode.jerrImageTooBig, 65535);
  }

  _emitByte(cinfo, cinfo.dataPrecision);
  _emit2Bytes(cinfo, cinfo.jpegHeight);
  _emit2Bytes(cinfo, cinfo.jpegWidth);

  _emitByte(cinfo, cinfo.numComponents);

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final compptr = cinfo.compInfo[ci];
    _emitByte(cinfo, compptr.componentId);
    _emitByte(cinfo, (compptr.hSampFactor << 4) + compptr.vSampFactor);
    _emitByte(cinfo, compptr.quantTblNo);
  }
}

/// Emit a SOS marker.
void _emitSos(JpegCompress cinfo) {
  _emitMarker(cinfo, _mSos);

  _emit2Bytes(cinfo, 2 * cinfo.compsInScan + 2 + 1 + 3); // length

  _emitByte(cinfo, cinfo.compsInScan);

  for (int i = 0; i < cinfo.compsInScan; i++) {
    final compptr = cinfo.curCompInfo[i];
    _emitByte(cinfo, compptr.componentId);

    // We emit 0 for unused field(s); this is recommended by the P&M text
    // but does not seem to be specified in the standard.

    // DC needs no table for refinement scan
    int td = (cinfo.ss == 0 && cinfo.ah == 0) ? compptr.dcTblNo : 0;
    // AC needs no table when not present
    int ta = cinfo.se != 0 ? compptr.acTblNo : 0;

    _emitByte(cinfo, (td << 4) + ta);
  }

  _emitByte(cinfo, cinfo.ss);
  _emitByte(cinfo, cinfo.se);
  _emitByte(cinfo, (cinfo.ah << 4) + cinfo.al);
}

/// Emit a JFIF-compliant APP0 marker.
void _emitJfifApp0(JpegCompress cinfo) {
  _emitMarker(cinfo, _mApp0);

  _emit2Bytes(cinfo, 2 + 4 + 1 + 2 + 1 + 2 + 2 + 1 + 1); // length

  _emitByte(cinfo, 0x4A); // Identifier: ASCII "JFIF"
  _emitByte(cinfo, 0x46);
  _emitByte(cinfo, 0x49);
  _emitByte(cinfo, 0x46);
  _emitByte(cinfo, 0);
  _emitByte(cinfo, cinfo.jfifMajorVersion); // Version fields
  _emitByte(cinfo, cinfo.jfifMinorVersion);
  _emitByte(cinfo, cinfo.densityUnit); // Pixel size information
  _emit2Bytes(cinfo, cinfo.xDensity);
  _emit2Bytes(cinfo, cinfo.yDensity);
  _emitByte(cinfo, 0); // No thumbnail image
  _emitByte(cinfo, 0);
}

/// Emit an Adobe APP14 marker.
void _emitAdobeApp14(JpegCompress cinfo) {
  _emitMarker(cinfo, _mApp14);

  _emit2Bytes(cinfo, 2 + 5 + 2 + 2 + 2 + 1); // length

  _emitByte(cinfo, 0x41); // Identifier: ASCII "Adobe"
  _emitByte(cinfo, 0x64);
  _emitByte(cinfo, 0x6F);
  _emitByte(cinfo, 0x62);
  _emitByte(cinfo, 0x65);
  _emit2Bytes(cinfo, 100); // Version
  _emit2Bytes(cinfo, 0); // Flags0
  _emit2Bytes(cinfo, 0); // Flags1
  switch (cinfo.jpegColorSpace) {
    case JColorSpace.yCbCr:
      _emitByte(cinfo, 1); // Color transform = 1
      break;
    case JColorSpace.yCck:
      _emitByte(cinfo, 2); // Color transform = 2
      break;
    default:
      _emitByte(cinfo, 0); // Color transform = 0
      break;
  }
}

// ============================================================
// Routines for writing arbitrary markers
// ============================================================

/// Emit an arbitrary marker header.
void _writeMarkerHeader(JpegCompress cinfo, int marker, int datalen) {
  if (datalen > 65533) {
    // safety check
    errexit(cinfo, JMessageCode.jerrBadLength);
  }

  _emitMarker(cinfo, marker);
  _emit2Bytes(cinfo, datalen + 2); // total length
}

/// Emit one byte of marker parameters following write_marker_header.
void _writeMarkerByte(JpegCompress cinfo, int val) {
  _emitByte(cinfo, val);
}

// ============================================================
// Write datastream header
// ============================================================

void _writeFileHeader(JpegCompress cinfo) {
  final marker = _getMarker(cinfo);

  _emitMarker(cinfo, _mSoi); // first the SOI

  // SOI is defined to reset restart interval to 0
  marker.lastRestartInterval = 0;

  if (cinfo.writeJfifHeader) {
    // next an optional JFIF APP0
    _emitJfifApp0(cinfo);
  }
  if (cinfo.writeAdobeMarker) {
    // next an optional Adobe APP14
    _emitAdobeApp14(cinfo);
  }
}

// ============================================================
// Write frame header
// ============================================================

void _writeFrameHeader(JpegCompress cinfo) {
  int prec = 0;
  bool isBaseline;

  if (!cinfo.master!.lossless) {
    // Emit DQT for each quantization table.
    // Note that _emitDqt() suppresses any duplicate tables.
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      prec += _emitDqt(cinfo, compptr.quantTblNo);
    }
    // now prec is nonzero iff there are any 16-bit quant tables.
  }

  // Check for a non-baseline specification.
  // Note we assume that Huffman table numbers won't be changed later.
  if (cinfo.arithCode ||
      cinfo.progressiveMode ||
      cinfo.master!.lossless ||
      cinfo.dataPrecision != 8) {
    isBaseline = false;
  } else {
    isBaseline = true;
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final compptr = cinfo.compInfo[ci];
      if (compptr.dcTblNo > 1 || compptr.acTblNo > 1) {
        isBaseline = false;
      }
    }
    if (prec != 0 && isBaseline) {
      isBaseline = false;
      // If it's baseline except for quantizer size, warn the user
      tracems(cinfo, 0, JMessageCode.jtrc16bitTables);
    }
  }

  // Emit the proper SOF marker
  if (cinfo.arithCode) {
    if (cinfo.progressiveMode) {
      _emitSof(cinfo, _mSof10); // SOF code for progressive arithmetic
    } else {
      _emitSof(cinfo, _mSof9); // SOF code for sequential arithmetic
    }
  } else {
    if (cinfo.progressiveMode) {
      _emitSof(cinfo, _mSof2); // SOF code for progressive Huffman
    } else if (cinfo.master!.lossless) {
      _emitSof(cinfo, _mSof3); // SOF code for lossless Huffman
    } else if (isBaseline) {
      _emitSof(cinfo, _mSof0); // SOF code for baseline implementation
    } else {
      _emitSof(cinfo, _mSof1); // SOF code for non-baseline Huffman file
    }
  }
}

// ============================================================
// Write scan header
// ============================================================

void _writeScanHeader(JpegCompress cinfo) {
  final marker = _getMarker(cinfo);

  if (cinfo.arithCode) {
    // Emit arith conditioning info.
    _emitDac(cinfo);
  } else {
    // Emit Huffman tables.
    // Note that _emitDht() suppresses any duplicate tables.
    for (int i = 0; i < cinfo.compsInScan; i++) {
      final compptr = cinfo.curCompInfo[i];
      // DC needs no table for refinement scan
      if ((cinfo.ss == 0 && cinfo.ah == 0) || cinfo.master!.lossless) {
        _emitDht(cinfo, compptr.dcTblNo, false);
      }
      // AC needs no table when not present, and lossless mode uses only DC
      // tables.
      if (cinfo.se != 0 && !cinfo.master!.lossless) {
        _emitDht(cinfo, compptr.acTblNo, true);
      }
    }
  }

  // Emit DRI if required --- note that DRI value could change for each scan.
  // We avoid wasting space with unnecessary DRIs, however.
  if (cinfo.restartInterval != marker.lastRestartInterval) {
    _emitDri(cinfo);
    marker.lastRestartInterval = cinfo.restartInterval;
  }

  _emitSos(cinfo);
}

// ============================================================
// Write datastream trailer
// ============================================================

void _writeFileTrailer(JpegCompress cinfo) {
  _emitMarker(cinfo, _mEoi);
}

// ============================================================
// Write abbreviated table-specification datastream
// ============================================================

void _writeTablesOnly(JpegCompress cinfo) {
  _emitMarker(cinfo, _mSoi);

  for (int i = 0; i < numQuantTbls; i++) {
    if (cinfo.quantTblPtrs[i] != null) {
      _emitDqt(cinfo, i);
    }
  }

  if (!cinfo.arithCode) {
    for (int i = 0; i < numHuffTbls; i++) {
      if (cinfo.dcHuffTblPtrs[i] != null) {
        _emitDht(cinfo, i, false);
      }
      if (cinfo.acHuffTblPtrs[i] != null) {
        _emitDht(cinfo, i, true);
      }
    }
  }

  _emitMarker(cinfo, _mEoi);
}

// ============================================================
// Initialize the marker writer module.
// ============================================================

void jinitMarkerWriter(JpegCompress cinfo) {
  final marker = _MyMarkerWriter();
  cinfo.marker = marker;

  // Initialize method pointers
  marker.writeFileHeader = _writeFileHeader;
  marker.writeFrameHeader = _writeFrameHeader;
  marker.writeScanHeader = _writeScanHeader;
  marker.writeFileTrailer = _writeFileTrailer;
  marker.writeTablesOnly = _writeTablesOnly;
  marker.writeMarkerHeader = _writeMarkerHeader;
  marker.writeMarkerByte = _writeMarkerByte;

  // Initialize private state
  marker.lastRestartInterval = 0;
}
