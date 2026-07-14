/*
 * jctrans.dart
 *
 * Dart port of jctrans.c
 * Library routines for transcoding compression (writing raw DCT
 * coefficient arrays to an output JPEG file).
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1995-1998, Thomas G. Lane.
 * Modified 2000-2009 by Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2020, 2022, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart'
    show JpegErrorMgr, JMessageCode, errexit, errexit1, errexit2;
import 'jmorecfg.dart';
import 'jcparam.dart' show jpegSetDefaults, jpegSetColorspace;
import 'jmemmgr.dart' show jpegAllocQuantTable;
import 'jcmaster.dart' show jinitCMasterControl;
import 'jchuff.dart' show jinitHuffEncoder;
import 'jcphuff.dart' show jinitPhuffEncoder;
import 'jcarith.dart' show jinitArithEncoder;
import 'jcmarker.dart' show jinitMarkerWriter;

/// Compression initialization for writing raw-coefficient data.
/// Before calling this, all parameters and a data destination must be set up.
/// Call jpeg_finish_compress() to actually write the data.
///
/// The number of passed virtual arrays must match cinfo.numComponents.
void jpegWriteCoefficients(
  JpegCompress cinfo,
  List<JvirtBarrayPtr?> coefArrays,
) {
  if (cinfo.master != null && cinfo.master!.lossless) {
    errexit(cinfo, JMessageCode.jerrNotimpl);
  }

  if (cinfo.globalState != cStateStart) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Mark all tables to be written
  jpegSuppressTables(cinfo, false);

  // (Re)initialize error mgr and destination modules
  final err = cinfo.err;
  if (err is JpegErrorMgr) {
    err.resetErrorMgr(err);
  }
  cinfo.dest!.initDestination!(cinfo);

  // Perform master selection of active modules
  _transencodeMasterSelection(cinfo, coefArrays);

  // Wait for jpeg_finish_compress() call
  cinfo.nextScanline = 0; // so jpeg_write_marker works
  cinfo.globalState = cStateWrcoefs;
}

/// Initialize the compression object with default parameters,
/// then copy from the source object all parameters needed for lossless
/// transcoding.  Parameters that can be varied without loss (such as
/// scan script and Huffman optimization) are left in their default states.
void jpegCopyCriticalParameters(JpegDecompress srcinfo, JpegCompress dstinfo) {
  if (srcinfo.master != null && srcinfo.master!.lossless) {
    errexit(dstinfo, JMessageCode.jerrNotimpl);
  }

  // Safety check to ensure start_compress not called yet.
  if (dstinfo.globalState != cStateStart) {
    errexit1(dstinfo, JMessageCode.jerrBadState, dstinfo.globalState);
  }

  // Copy fundamental image dimensions
  dstinfo.imageWidth = srcinfo.imageWidth;
  dstinfo.imageHeight = srcinfo.imageHeight;
  dstinfo.inputComponents = srcinfo.numComponents;
  dstinfo.inColorSpace = srcinfo.jpegColorSpace;
  dstinfo.jpegWidth = srcinfo.outputWidth;
  dstinfo.jpegHeight = srcinfo.outputHeight;
  dstinfo.minDctHScaledSize = srcinfo.minDctHScaledSize;
  dstinfo.minDctVScaledSize = srcinfo.minDctVScaledSize;

  // Initialize all parameters to default values
  jpegSetDefaults(dstinfo);

  // jpeg_set_defaults may choose wrong colorspace, eg YCbCr if input is RGB.
  // Fix it to get the right header markers for the image colorspace.
  jpegSetColorspace(dstinfo, srcinfo.jpegColorSpace);
  dstinfo.dataPrecision = srcinfo.dataPrecision;
  dstinfo.ccir601Sampling = srcinfo.ccir601Sampling;

  // Copy the source's quantization tables.
  for (int tblno = 0; tblno < numQuantTbls; tblno++) {
    if (srcinfo.quantTblPtrs[tblno] != null) {
      dstinfo.quantTblPtrs[tblno] ??= jpegAllocQuantTable(dstinfo);
      final dst = dstinfo.quantTblPtrs[tblno]!;
      final src = srcinfo.quantTblPtrs[tblno]!;
      for (int i = 0; i < dctSize2; i++) {
        dst.quantval[i] = src.quantval[i];
      }
      dst.sentTable = false;
    }
  }

  // Copy the source's per-component info.
  // Note we assume jpeg_set_colorspace has allocated the dest compInfo array.
  dstinfo.numComponents = srcinfo.numComponents;
  if (dstinfo.numComponents < 1 || dstinfo.numComponents > maxComponents) {
    errexit2(
      dstinfo,
      JMessageCode.jerrComponentCount,
      dstinfo.numComponents,
      maxComponents,
    );
  }
  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final incomp = srcinfo.compInfo[ci];
    final outcomp = dstinfo.compInfo[ci];
    outcomp.componentId = incomp.componentId;
    outcomp.hSampFactor = incomp.hSampFactor;
    outcomp.vSampFactor = incomp.vSampFactor;
    outcomp.quantTblNo = incomp.quantTblNo;
    // Make sure saved quantization table for component matches the qtable
    // slot.  If not, the input file re-used this qtable slot.
    // IJG encoder currently cannot duplicate this.
    final tblno = outcomp.quantTblNo;
    if (tblno < 0 ||
        tblno >= numQuantTbls ||
        srcinfo.quantTblPtrs[tblno] == null) {
      errexit1(dstinfo, JMessageCode.jerrNoQuantTable, tblno);
    }
    final slotQuant = srcinfo.quantTblPtrs[tblno]!;
    final cQuant = incomp.quantTable;
    if (cQuant != null) {
      for (int coefi = 0; coefi < dctSize2; coefi++) {
        if (cQuant.quantval[coefi] != slotQuant.quantval[coefi]) {
          errexit1(dstinfo, JMessageCode.jerrMismatchedQuantTable, tblno);
        }
      }
    }
    // Note: we do not copy the source's Huffman table assignments;
    // instead we rely on jpeg_set_colorspace to have made a suitable choice.
  }

  // Also copy JFIF version and resolution information, if available.
  // We will *not*, however, copy version info from mislabeled "2.01" files.
  if (srcinfo.sawJfifMarker) {
    if (srcinfo.jfifMajorVersion == 1) {
      dstinfo.jfifMajorVersion = srcinfo.jfifMajorVersion;
      dstinfo.jfifMinorVersion = srcinfo.jfifMinorVersion;
    }
    dstinfo.densityUnit = srcinfo.densityUnit;
    dstinfo.xDensity = srcinfo.xDensity;
    dstinfo.yDensity = srcinfo.yDensity;
  }
}

/// Master selection of compression modules for transcoding.
/// This substitutes for jcinit.dart's initialization of the full compressor.
void _transencodeMasterSelection(
  JpegCompress cinfo,
  List<JvirtBarrayPtr?> coefArrays,
) {
  // Although we don't actually use input_components for transcoding,
  // jcmaster's initial_setup will complain if input_components is 0.
  cinfo.inputComponents = 1;

  // Initialize master control (includes parameter checking/processing)
  jinitCMasterControl(cinfo, true /* transcode only */);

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

  // We need a special coefficient buffer controller.
  _transencodeCoefController(cinfo, coefArrays);

  jinitMarkerWriter(cinfo);

  // We can now tell the memory manager to allocate virtual arrays.
  cinfo.mem!.realizeVirtArrays!(cinfo);

  // Write the datastream header (SOI, JFIF) immediately.
  // Frame and scan headers are postponed till later.
  // This lets application insert special markers after the SOI.
  cinfo.marker!.writeFileHeader!(cinfo);
}

// ============================================================
// Special coefficient buffer controller
//
// Similar to jccoefct.dart, but it handles only output from presupplied
// virtual arrays.  Furthermore, we generate any dummy padding blocks
// on-the-fly rather than expecting them to be present in the arrays.
// ============================================================

class _TransCoefController extends JpegCCoefController {
  /// iMCU row # within image.
  int imcuRowNum = 0;

  /// Counts MCUs processed in current row.
  int mcuCtr = 0;

  /// Counts MCU rows within iMCU row.
  int mcuVertOffset = 0;

  /// Number of such rows needed.
  int mcuRowsPerImcuRow = 0;

  /// Virtual block array for each component.
  late List<JvirtBarrayPtr?> wholeImage;

  /// Workspace for constructing dummy blocks at right/bottom edges
  /// (pre-zeroed; only the DC entry is rewritten per use).
  final List<JBlock> dummyBuffer = List<JBlock>.generate(
    cMaxBlocksInMcu,
    (_) => Int16List(dctSize2),
  );

  /// Persistent one-block rows handed to encode_mcu; row i's element 0 is
  /// set to the block for slot i of the current MCU.  Reused across MCUs.
  final List<JBlockRow> mcuRows = List<JBlockRow>.generate(
    cMaxBlocksInMcu,
    (_) => List<JBlock>.filled(1, const []),
  );
}

void _startImcuRow(JpegCompress cinfo) {
  final coef = cinfo.coef as _TransCoefController;

  // In an interleaved scan, an MCU row is the same as an iMCU row.
  // In a noninterleaved scan, an iMCU row has v_samp_factor MCU rows.
  // But at the bottom of the image, process only what's left.
  if (cinfo.compsInScan > 1) {
    coef.mcuRowsPerImcuRow = 1;
  } else {
    if (coef.imcuRowNum < cinfo.totalImcuRows - 1) {
      coef.mcuRowsPerImcuRow = cinfo.curCompInfo[0].vSampFactor;
    } else {
      coef.mcuRowsPerImcuRow = cinfo.curCompInfo[0].lastRowHeight;
    }
  }

  coef.mcuCtr = 0;
  coef.mcuVertOffset = 0;
}

/// Initialize for a processing pass.
void _startPassCoef(JpegCompress cinfo, JBufMode passMode) {
  final coef = cinfo.coef as _TransCoefController;

  if (passMode != JBufMode.crankDest) {
    errexit(cinfo, JMessageCode.jerrBadBufferMode);
  }

  coef.imcuRowNum = 0;
  _startImcuRow(cinfo);
}

/// Process some data.
/// We process the equivalent of one fully interleaved MCU row ("iMCU" row)
/// per call, ie, v_samp_factor block rows for each component in the scan.
/// The data is obtained from the virtual arrays and fed to the entropy coder.
/// Returns true if the iMCU row is completed, false if suspended.
///
/// NB: input_buf is ignored; it is likely to be null.
bool _compressOutput(JpegCompress cinfo, JSampImage? inputBuf) {
  final coef = cinfo.coef as _TransCoefController;
  final lastMcuCol = cinfo.mcusPerRow - 1;
  final lastImcuRow = cinfo.totalImcuRows - 1;
  final buffer = List<JBlockArray?>.filled(maxCompsInScan, null);

  // Align the virtual buffers for the components used in this scan.
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    buffer[ci] = cinfo.mem!.accessVirtBarray!(
      cinfo,
      coef.wholeImage[compptr.componentIndex]!,
      coef.imcuRowNum * compptr.vSampFactor,
      compptr.vSampFactor,
      false,
    );
  }

  // Loop to process one whole iMCU row
  for (
    int yoffset = coef.mcuVertOffset;
    yoffset < coef.mcuRowsPerImcuRow;
    yoffset++
  ) {
    for (
      int mcuColNum = coef.mcuCtr;
      mcuColNum < cinfo.mcusPerRow;
      mcuColNum++
    ) {
      // Construct list of pointers to DCT blocks belonging to this MCU
      int blkn = 0; // index of current DCT block within MCU
      for (int ci = 0; ci < cinfo.compsInScan; ci++) {
        final compptr = cinfo.curCompInfo[ci];
        final startCol = mcuColNum * compptr.mcuWidth;
        final blockcnt = (mcuColNum < lastMcuCol)
            ? compptr.mcuWidth
            : compptr.lastColWidth;
        for (int yindex = 0; yindex < compptr.mcuHeight; yindex++) {
          int xindex;
          if (coef.imcuRowNum < lastImcuRow ||
              yindex + yoffset < compptr.lastRowHeight) {
            // Fill in pointers to real blocks in this row
            final bufferRow = buffer[ci]![yindex + yoffset];
            for (xindex = 0; xindex < blockcnt; xindex++) {
              coef.mcuRows[blkn][0] = bufferRow[startCol + xindex];
              blkn++;
            }
          } else {
            // At bottom of image, need a whole row of dummy blocks
            xindex = 0;
          }
          // Fill in any dummy blocks needed in this row.
          // Dummy blocks are filled in the same way as in jccoefct.dart:
          // all zeroes in the AC entries, DC entries equal to previous
          // block's DC value.  The init routine has already zeroed the AC
          // entries, so we need only set the DC entries correctly.
          for (; xindex < compptr.mcuWidth; xindex++) {
            final dummy = coef.dummyBuffer[blkn];
            dummy[0] = coef.mcuRows[blkn - 1][0][0];
            coef.mcuRows[blkn][0] = dummy;
            blkn++;
          }
        }
      }
      // Try to write the MCU.
      if (!cinfo.entropy!.encodeMcu!(cinfo, coef.mcuRows)) {
        // Suspension forced; update state counters and exit
        coef.mcuVertOffset = yoffset;
        coef.mcuCtr = mcuColNum;
        return false;
      }
    }
    // Completed an MCU row, but perhaps not an iMCU row
    coef.mcuCtr = 0;
  }
  // Completed the iMCU row, advance counters for next one
  coef.imcuRowNum++;
  _startImcuRow(cinfo);
  return true;
}

/// Initialize coefficient buffer controller.
///
/// Each passed coefficient array must be the right size for that
/// coefficient: width_in_blocks wide and height_in_blocks high,
/// with unitheight at least v_samp_factor.
void _transencodeCoefController(
  JpegCompress cinfo,
  List<JvirtBarrayPtr?> coefArrays,
) {
  final coef = _TransCoefController();
  cinfo.coef = coef;
  coef.startPass = _startPassCoef;
  coef.compressData = _compressOutput;

  // Save pointer to virtual arrays
  coef.wholeImage = coefArrays;
}

/// Suppress output of some quantization/Huffman tables.
void jpegSuppressTables(JpegCompress cinfo, bool suppress) {
  for (int i = 0; i < numQuantTbls; i++) {
    if (cinfo.quantTblPtrs[i] != null) {
      cinfo.quantTblPtrs[i]!.sentTable = suppress;
    }
  }
  for (int i = 0; i < numHuffTbls; i++) {
    if (cinfo.dcHuffTblPtrs[i] != null) {
      cinfo.dcHuffTblPtrs[i]!.sentTable = suppress;
    }
    if (cinfo.acHuffTblPtrs[i] != null) {
      cinfo.acHuffTblPtrs[i]!.sentTable = suppress;
    }
  }
}
