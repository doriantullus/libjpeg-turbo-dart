/*
 * jcparam.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1998, Thomas G. Lane.
 * Modified 2003-2008 by Guido Vollbeding.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2009-2011, 2018, 2023-2024, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains optional default-setting code for the JPEG compressor.
 * Applications do not have to use this file, but those that don't use it
 * must know a lot more about the innards of the JPEG code.
 */

import 'jpeglib.dart';
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jmemmgr.dart';
import 'jstdhuff.dart';

// ============================================================
// Quantization table setup routines
// ============================================================

/// Define a quantization table equal to the basic_table times
/// a scale factor (given as a percentage).
/// If force_baseline is true, the computed quantization table entries
/// are limited to 1..255 for JPEG baseline compatibility.
void jpegAddQuantTable(
  JpegCompress cinfo,
  int whichTbl,
  List<int> basicTable,
  int scaleFactor,
  bool forceBaseline,
) {
  // Safety check to ensure start_compress not called yet.
  if (cinfo.globalState != cStateStart) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  if (whichTbl < 0 || whichTbl >= numQuantTbls) {
    errexit1(cinfo, JMessageCode.jerrDqtIndex, whichTbl);
  }

  if (cinfo.quantTblPtrs[whichTbl] == null) {
    cinfo.quantTblPtrs[whichTbl] = jpegAllocQuantTable(cinfo);
  }

  final qtbl = cinfo.quantTblPtrs[whichTbl]!;

  for (int i = 0; i < dctSize2; i++) {
    int temp = ((basicTable[i] * scaleFactor + 50) ~/ 100);
    // limit the values to the valid range
    if (temp <= 0) temp = 1;
    if (temp > 32767) temp = 32767; // max quantizer needed for 12 bits
    if (forceBaseline && temp > 255) {
      temp = 255; // limit to baseline range if requested
    }
    qtbl.quantval[i] = temp;
  }

  // Initialize sent_table FALSE so table will be written to JPEG file.
  qtbl.sentTable = false;
}

// ============================================================
// Standard quantization tables (from Annex K of the JPEG standard)
// ============================================================

/// Sample luminance quantization table (ITU-T T.81 Annex K, Clause K.1)
const List<int> stdLuminanceQuantTbl = [
  16,
  11,
  10,
  16,
  24,
  40,
  51,
  61,
  12,
  12,
  14,
  19,
  26,
  58,
  60,
  55,
  14,
  13,
  16,
  24,
  40,
  57,
  69,
  56,
  14,
  17,
  22,
  29,
  51,
  87,
  80,
  62,
  18,
  22,
  37,
  56,
  68,
  109,
  103,
  77,
  24,
  35,
  55,
  64,
  81,
  104,
  113,
  92,
  49,
  64,
  78,
  87,
  103,
  121,
  120,
  101,
  72,
  92,
  95,
  98,
  112,
  100,
  103,
  99,
];

/// Sample chrominance quantization table (ITU-T T.81 Annex K, Clause K.1)
const List<int> stdChrominanceQuantTbl = [
  17,
  18,
  24,
  47,
  99,
  99,
  99,
  99,
  18,
  21,
  26,
  66,
  99,
  99,
  99,
  99,
  24,
  26,
  56,
  99,
  99,
  99,
  99,
  99,
  47,
  66,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
  99,
];

/// Set or change the 'quality' (quantization) setting, using default tables
/// and straight percentage-scaling quality scales.
/// This entry point allows different scalings for luminance and chrominance.
void jpegDefaultQtables(JpegCompress cinfo, bool forceBaseline) {
  // Set up two quantization tables using the specified scaling
  jpegAddQuantTable(
    cinfo,
    0,
    stdLuminanceQuantTbl,
    cinfo.qScaleFactor[0],
    forceBaseline,
  );
  jpegAddQuantTable(
    cinfo,
    1,
    stdChrominanceQuantTbl,
    cinfo.qScaleFactor[1],
    forceBaseline,
  );
}

/// Set or change the 'quality' (quantization) setting, using default tables
/// and a straight percentage-scaling quality scale.  In most cases it's better
/// to use jpeg_set_quality (below); this entry point is provided for
/// applications that insist on a linear percentage scaling.
void jpegSetLinearQuality(
  JpegCompress cinfo,
  int scaleFactor,
  bool forceBaseline,
) {
  // Set up two quantization tables using the specified scaling
  jpegAddQuantTable(cinfo, 0, stdLuminanceQuantTbl, scaleFactor, forceBaseline);
  jpegAddQuantTable(
    cinfo,
    1,
    stdChrominanceQuantTbl,
    scaleFactor,
    forceBaseline,
  );
}

/// Convert a user-specified quality rating to a percentage scaling factor
/// for an underlying quantization table, using our recommended scaling curve.
/// The input 'quality' factor should be 0 (terrible) to 100 (very good).
int jpegQualityScaling(int quality) {
  // Safety limit on quality factor.  Convert 0 to 1 to avoid zero divide.
  if (quality <= 0) quality = 1;
  if (quality > 100) quality = 100;

  // The basic table is used as-is (scaling 100) for a quality of 50.
  // Qualities 50..100 are converted to scaling percentage 200 - 2*Q;
  // note that at Q=100 the scaling is 0, which will cause jpeg_add_quant_table
  // to make all the table entries 1 (hence, minimum quantization loss).
  // Qualities 1..50 are converted to scaling percentage 5000/Q.
  if (quality < 50) {
    quality = 5000 ~/ quality;
  } else {
    quality = 200 - quality * 2;
  }

  return quality;
}

/// Set or change the 'quality' (quantization) setting, using default tables.
/// This is the standard quality-adjusting entry point for typical user
/// interfaces; only those who want detailed control over quantization tables
/// would use the preceding three routines directly.
void jpegSetQuality(JpegCompress cinfo, int quality, bool forceBaseline) {
  // Convert user 0-100 rating to percentage scaling
  quality = jpegQualityScaling(quality);

  // Set up standard quality tables
  jpegSetLinearQuality(cinfo, quality, forceBaseline);
}

// ============================================================
// Default parameter setup for compression
// ============================================================

/// Default parameter setup for compression.
///
/// Applications that don't choose to use this routine must do their
/// own setup of all these parameters.  Alternately, you can call this
/// to establish defaults and then alter parameters selectively.  This
/// is the recommended approach since, if we add any new parameters,
/// your code will still work (they'll be set to reasonable defaults).
void jpegSetDefaults(JpegCompress cinfo) {
  // Safety check to ensure start_compress not called yet.
  if (cinfo.globalState != cStateStart) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Allocate comp_info array large enough for maximum component count.
  // Array is made permanent in case application wants to compress
  // multiple images at same param settings.
  if (cinfo.compInfo.isEmpty) {
    cinfo.compInfo = List<JpegComponentInfo>.generate(
      maxComponents,
      (_) => JpegComponentInfo(),
    );
  }

  // Initialize everything not dependent on the color space

  // 1:1 scaling
  cinfo.scaleNum = 1;
  cinfo.scaleDenom = 1;

  // Set up two quantization tables using default quality of 75
  jpegSetQuality(cinfo, 75, true);
  // Set up two Huffman tables
  stdHuffTables(cinfo.dcHuffTblPtrs, cinfo.acHuffTblPtrs);

  // Initialize default arithmetic coding conditioning
  for (int i = 0; i < numArithTbls; i++) {
    cinfo.arithDcL[i] = 0;
    cinfo.arithDcU[i] = 1;
    cinfo.arithAcK[i] = 5;
  }

  // Default is no multiple-scan output
  cinfo.numScans = 0;
  cinfo.scanInfo = [];

  // Default is lossy output
  cinfo.master!.lossless = false;

  // Expect normal source image, not raw downsampled data
  cinfo.rawDataIn = false;

  // Use Huffman coding, not arithmetic coding, by default
  cinfo.arithCode = false;

  // By default, don't do extra passes to optimize entropy coding
  cinfo.optimizeCoding = false;
  // The standard Huffman tables are only valid for 8-bit data precision.
  // If the precision is higher, force optimization on so that usable
  // tables will be computed.
  if (cinfo.dataPrecision == 12) {
    cinfo.optimizeCoding = true;
  }

  // By default, use the simpler non-cosited sampling alignment
  cinfo.ccir601Sampling = false;

  // By default, apply fancy downsampling
  cinfo.doFancyDownsampling = true;

  // No input smoothing
  cinfo.smoothingFactor = 0;

  // DCT algorithm preference
  cinfo.dctMethod = jdctDefault;

  // No restart markers
  cinfo.restartInterval = 0;
  cinfo.restartInRows = 0;

  // Fill in default JFIF marker parameters.
  // By default, the library emits JFIF version code 1.01.
  cinfo.jfifMajorVersion = 1;
  cinfo.jfifMinorVersion = 1;
  cinfo.densityUnit = 0; // Pixel size is unknown by default
  cinfo.xDensity = 1; // Pixel aspect ratio is square by default
  cinfo.yDensity = 1;

  // Choose JPEG colorspace based on input space, set defaults accordingly
  jpegDefaultColorspace(cinfo);
}

// ============================================================
// Colorspace selection
// ============================================================

/// Select an appropriate JPEG colorspace for in_color_space.
void jpegDefaultColorspace(JpegCompress cinfo) {
  switch (cinfo.inColorSpace) {
    case JColorSpace.grayscale:
      jpegSetColorspace(cinfo, JColorSpace.grayscale);
      break;
    case JColorSpace.rgb:
    case JColorSpace.extRgb:
    case JColorSpace.extRgbx:
    case JColorSpace.extBgr:
    case JColorSpace.extBgrx:
    case JColorSpace.extXbgr:
    case JColorSpace.extXrgb:
    case JColorSpace.extRgba:
    case JColorSpace.extBgra:
    case JColorSpace.extAbgr:
    case JColorSpace.extArgb:
      if (cinfo.master!.lossless) {
        jpegSetColorspace(cinfo, JColorSpace.rgb);
      } else {
        jpegSetColorspace(cinfo, JColorSpace.yCbCr);
      }
      break;
    case JColorSpace.yCbCr:
      jpegSetColorspace(cinfo, JColorSpace.yCbCr);
      break;
    case JColorSpace.cmyk:
      jpegSetColorspace(cinfo, JColorSpace.cmyk); // By default, no translation
      break;
    case JColorSpace.yCck:
      jpegSetColorspace(cinfo, JColorSpace.yCck);
      break;
    case JColorSpace.unknown:
      jpegSetColorspace(cinfo, JColorSpace.unknown);
      break;
    default:
      errexit(cinfo, JMessageCode.jerrBadInColorspace);
  }
}

/// Set the JPEG colorspace, and choose colorspace-dependent default values.
void jpegSetColorspace(JpegCompress cinfo, JColorSpace colorspace) {
  // Safety check to ensure start_compress not called yet.
  if (cinfo.globalState != cStateStart) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // For all colorspaces, we use Q and Huff tables 0 for luminance components,
  // tables 1 for chrominance components.

  cinfo.jpegColorSpace = colorspace;

  cinfo.writeJfifHeader = false; // No marker for non-JFIF colorspaces
  cinfo.writeAdobeMarker = false; // write no Adobe marker by default

  void setComp(
    int index,
    int id,
    int hsamp,
    int vsamp,
    int quant,
    int dctbl,
    int actbl,
  ) {
    final compptr = cinfo.compInfo[index];
    compptr.componentId = id;
    compptr.hSampFactor = hsamp;
    compptr.vSampFactor = vsamp;
    compptr.quantTblNo = quant;
    compptr.dcTblNo = dctbl;
    compptr.acTblNo = actbl;
  }

  switch (colorspace) {
    case JColorSpace.grayscale:
      cinfo.writeJfifHeader = true; // Write a JFIF marker
      cinfo.numComponents = 1;
      // JFIF specifies component ID 1
      setComp(0, 1, 1, 1, 0, 0, 0);
      break;
    case JColorSpace.rgb:
      cinfo.writeAdobeMarker = true; // write Adobe marker to flag RGB
      cinfo.numComponents = 3;
      setComp(0, 0x52 /* 'R' */, 1, 1, 0, 0, 0);
      setComp(1, 0x47 /* 'G' */, 1, 1, 0, 0, 0);
      setComp(2, 0x42 /* 'B' */, 1, 1, 0, 0, 0);
      break;
    case JColorSpace.yCbCr:
      cinfo.writeJfifHeader = true; // Write a JFIF marker
      cinfo.numComponents = 3;
      // JFIF specifies component IDs 1,2,3
      // We default to 2x2 subsamples of chrominance
      setComp(0, 1, 2, 2, 0, 0, 0);
      setComp(1, 2, 1, 1, 1, 1, 1);
      setComp(2, 3, 1, 1, 1, 1, 1);
      break;
    case JColorSpace.cmyk:
      cinfo.writeAdobeMarker = true; // write Adobe marker to flag CMYK
      cinfo.numComponents = 4;
      setComp(0, 0x43 /* 'C' */, 1, 1, 0, 0, 0);
      setComp(1, 0x4D /* 'M' */, 1, 1, 0, 0, 0);
      setComp(2, 0x59 /* 'Y' */, 1, 1, 0, 0, 0);
      setComp(3, 0x4B /* 'K' */, 1, 1, 0, 0, 0);
      break;
    case JColorSpace.yCck:
      cinfo.writeAdobeMarker = true; // write Adobe marker to flag YCCK
      cinfo.numComponents = 4;
      setComp(0, 1, 2, 2, 0, 0, 0);
      setComp(1, 2, 1, 1, 1, 1, 1);
      setComp(2, 3, 1, 1, 1, 1, 1);
      setComp(3, 4, 2, 2, 0, 0, 0);
      break;
    case JColorSpace.unknown:
      cinfo.numComponents = cinfo.inputComponents;
      if (cinfo.numComponents < 1 || cinfo.numComponents > maxComponents) {
        errexit2(
          cinfo,
          JMessageCode.jerrComponentCount,
          cinfo.numComponents,
          maxComponents,
        );
      }
      for (int ci = 0; ci < cinfo.numComponents; ci++) {
        setComp(ci, ci, 1, 1, 0, 0, 0);
      }
      break;
    default:
      errexit(cinfo, JMessageCode.jerrBadJColorspace);
  }
}

// ============================================================
// Progressive JPEG script generation
// ============================================================

// The C fill helpers advance a jpeg_scan_info pointer through the script
// array (scanptr++); the Dart ports take the script list plus an index and
// return the index after the scans they filled.

/// Support routine: generate one scan for specified component.
int _fillAScan(
  List<JpegScanInfo> script,
  int idx,
  int ci,
  int ss,
  int se,
  int ah,
  int al,
) {
  final scanptr = script[idx];
  scanptr.compsInScan = 1;
  scanptr.componentIndex[0] = ci;
  scanptr.ss = ss;
  scanptr.se = se;
  scanptr.ah = ah;
  scanptr.al = al;
  return idx + 1;
}

/// Support routine: generate one scan for each component.
int _fillScans(
  List<JpegScanInfo> script,
  int idx,
  int ncomps,
  int ss,
  int se,
  int ah,
  int al,
) {
  for (int ci = 0; ci < ncomps; ci++) {
    final scanptr = script[idx++];
    scanptr.compsInScan = 1;
    scanptr.componentIndex[0] = ci;
    scanptr.ss = ss;
    scanptr.se = se;
    scanptr.ah = ah;
    scanptr.al = al;
  }
  return idx;
}

/// Support routine: generate interleaved DC scan if possible, else N scans.
int _fillDcScans(
  List<JpegScanInfo> script,
  int idx,
  int ncomps,
  int ah,
  int al,
) {
  if (ncomps <= maxCompsInScan) {
    // Single interleaved DC scan
    final scanptr = script[idx];
    scanptr.compsInScan = ncomps;
    for (int ci = 0; ci < ncomps; ci++) {
      scanptr.componentIndex[ci] = ci;
    }
    scanptr.ss = 0;
    scanptr.se = 0;
    scanptr.ah = ah;
    scanptr.al = al;
    return idx + 1;
  } else {
    // Noninterleaved DC scan for each component
    return _fillScans(script, idx, ncomps, 0, 0, ah, al);
  }
}

/// Create a recommended progressive-JPEG script.
/// cinfo->num_components and cinfo->jpeg_color_space must be correct.
void jpegSimpleProgression(JpegCompress cinfo) {
  int ncomps = cinfo.numComponents;
  int nscans;
  List<JpegScanInfo> script;

  // Safety check to ensure start_compress not called yet.
  if (cinfo.globalState != cStateStart) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  if (cinfo.master!.lossless) {
    cinfo.master!.lossless = false;
    jpegDefaultColorspace(cinfo);
  }

  // Figure space needed for script.  Calculation must match code below!
  if (ncomps == 3 && cinfo.jpegColorSpace == JColorSpace.yCbCr) {
    // Custom script for YCbCr color images.
    nscans = 10;
  } else {
    // All-purpose script for other color spaces.
    if (ncomps > maxCompsInScan) {
      nscans = 6 * ncomps; // 2 DC + 4 AC scans per component
    } else {
      nscans = 2 + 4 * ncomps; // 2 DC scans; 4 AC scans per component
    }
  }

  // Allocate space for script.
  script = List<JpegScanInfo>.generate(nscans, (_) => JpegScanInfo());
  cinfo.scanInfo = script;
  cinfo.numScans = nscans;

  int idx = 0; // current scan index

  if (ncomps == 3 && cinfo.jpegColorSpace == JColorSpace.yCbCr) {
    // Custom script for YCbCr color images.
    // Initial DC scan
    idx = _fillDcScans(script, idx, ncomps, 0, 1);
    // Initial AC scan: get some luma data out in a hurry
    idx = _fillAScan(script, idx, 0, 1, 5, 0, 2);
    // Chroma data is too small to be worth expending many scans on
    idx = _fillAScan(script, idx, 2, 1, 63, 0, 1);
    idx = _fillAScan(script, idx, 1, 1, 63, 0, 1);
    // Complete spectral selection for luma AC
    idx = _fillAScan(script, idx, 0, 6, 63, 0, 2);
    // Refine next bit of luma AC
    idx = _fillAScan(script, idx, 0, 1, 63, 2, 1);
    // Finish DC successive approximation
    idx = _fillDcScans(script, idx, ncomps, 1, 0);
    // Finish AC successive approximation
    idx = _fillAScan(script, idx, 2, 1, 63, 1, 0);
    idx = _fillAScan(script, idx, 1, 1, 63, 1, 0);
    // Luma bottom bit comes last since it's usually largest scan
    idx = _fillAScan(script, idx, 0, 1, 63, 1, 0);
  } else {
    // All-purpose script for other color spaces.
    // Successive approximation first pass
    idx = _fillDcScans(script, idx, ncomps, 0, 1);
    idx = _fillScans(script, idx, ncomps, 1, 5, 0, 2);
    idx = _fillScans(script, idx, ncomps, 6, 63, 0, 2);
    // Successive approximation second pass
    idx = _fillScans(script, idx, ncomps, 1, 63, 2, 1);
    // Successive approximation final pass
    idx = _fillDcScans(script, idx, ncomps, 1, 0);
    idx = _fillScans(script, idx, ncomps, 1, 63, 1, 0);
  }
  assert(idx == nscans);
}

// ============================================================
// Lossless mode
// ============================================================

/// Enable lossless mode.
void jpegEnableLossless(
  JpegCompress cinfo,
  int predictorSelectionValue,
  int pointTransform,
) {
  // Safety check to ensure start_compress not called yet.
  if (cinfo.globalState != cStateStart) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  cinfo.master!.lossless = true;
  cinfo.ss = predictorSelectionValue;
  cinfo.se = 0;
  cinfo.ah = 0;
  cinfo.al = pointTransform;

  // The JPEG spec simply gives the range 0..15 for Al (Pt), but that seems
  // wrong: the upper bound ought to depend on data precision.  Perhaps they
  // really meant 0..N-1 for N-bit precision, which is what we allow here.
  // Values greater than or equal to the data precision will result in a blank
  // image.
  if (cinfo.ss < 1 ||
      cinfo.ss > 7 ||
      cinfo.al < 0 ||
      cinfo.al >= cinfo.dataPrecision) {
    errexit4(
      cinfo,
      JMessageCode.jerrBadProgression,
      cinfo.ss,
      cinfo.se,
      cinfo.ah,
      cinfo.al,
    );
  }
}

// ============================================================
// JPEG dimension calculation
// ============================================================

/// Compute JPEG image dimensions and related values.
/// NOTE: this is exported for possible use by application.
/// Hence it mustn't do anything that can't be done twice.
void jpegCalcJpegDimensions(JpegCompress cinfo) {
  int dataUnit = cinfo.master!.lossless ? 1 : dctSize;

  // Hardwire it to "no scaling"
  cinfo.jpegWidth = cinfo.imageWidth;
  cinfo.jpegHeight = cinfo.imageHeight;
  cinfo.minDctHScaledSize = dataUnit;
  cinfo.minDctVScaledSize = dataUnit;
}
