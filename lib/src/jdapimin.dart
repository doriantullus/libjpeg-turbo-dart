/*
 * jdapimin.dart
 *
 * Dart port of jdapimin.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1994-1998, Thomas G. Lane.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2016, 2022, 2024-2025, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains application interface code for the decompression half
 * of the JPEG library.  These are the "minimum" API routines that may be
 * needed in either the normal full-decompression case or the
 * transcoding-only case.
 *
 * Most of the routines intended to be called directly by an application
 * are in this file or in jdapistd.dart.  But also see jcomapi.dart for
 * routines shared by compression and decompression, and jdtrans.dart
 * for the transcoding case.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jconfig.dart';
import 'jerror.dart';
import 'jplatform.dart';
import 'jcomapi.dart';
import 'jmemmgr.dart';
import 'jdmarker.dart';
import 'jutils.dart';
import 'jdhuff.dart';
import 'jdphuff.dart';

// ============================================================
// Private decompression master structure (mirrors my_decomp_master)
// ============================================================

class MyDecompMaster extends JpegDecompMaster {
  int passNumber = 0;
  bool usingMergedUpsample = false;
  JpegColorQuantizer? quantizer1pass;
  JpegColorQuantizer? quantizer2pass;
}

// ============================================================
// Initialization
// ============================================================

/// Initialize a JPEG decompression object.
/// Mirrors `jpeg_CreateDecompress` / `jpeg_create_decompress`.
///
/// Throws [JpegUnsupportedRuntimeError] when running on a JavaScript
/// (dart2js) build, which lacks the 64-bit integer semantics the decoder
/// requires. On the web, compile to WebAssembly instead.
void jpegCreateDecompress(JpegDecompress cinfo, int version, int structsize) {
  // Guard against runtimes without 64-bit integers (dart2js). Compile-time
  // constant off-web, so this folds away on the VM and on dart2wasm.
  checkRuntimeSupported();
  // Guard against version mismatches between library and caller.
  cinfo.mem = null; // so jpeg_destroy knows mem mgr not called
  if (version != jpegLibVersion) {
    errexit2(cinfo, JMessageCode.jerrBadLibVersion, jpegLibVersion, version);
  }
  // In Dart we don't check structsize; skip that check.

  // Reset all fields to defaults. The application has already set err and
  // possibly clientData, so save and restore those.
  final savedErr = cinfo.err;
  final savedClientData = cinfo.clientData;

  // Zero the decompression object
  _zeroDecompress(cinfo);

  cinfo.err = savedErr;
  cinfo.clientData = savedClientData;
  cinfo.isDecompressor = true;

  // Initialize a memory manager instance for this object
  jinitMemoryMgr(cinfo);

  // Zero out pointers to permanent structures.
  cinfo.progress = null;
  cinfo.src = null;

  for (int i = 0; i < numQuantTbls; i++) {
    cinfo.quantTblPtrs[i] = null;
  }

  for (int i = 0; i < numHuffTbls; i++) {
    cinfo.dcHuffTblPtrs[i] = null;
    cinfo.acHuffTblPtrs[i] = null;
  }

  // Initialize marker processor so application can override methods
  // for COM, APPn markers before calling jpeg_read_header.
  cinfo.markerList = null;
  jinitMarkerReader(cinfo);

  // And initialize the overall input controller.
  jinitInputController(cinfo);

  cinfo.dataPrecision = 8; // BITS_IN_JSAMPLE

  // OK, I'm ready
  cinfo.globalState = dStateStart;

  // The master struct is used to store extension parameters, so we
  // allocate it here.
  cinfo.master = MyDecompMaster();
}

/// Alias for `jpegCreateDecompress` matching the C macro name.
void jpegCreateDecompressSimple(JpegDecompress cinfo) {
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
}

/// Zero out the decompress object fields (internal helper).
void _zeroDecompress(JpegDecompress cinfo) {
  cinfo.imageWidth = 0;
  cinfo.imageHeight = 0;
  cinfo.numComponents = 0;
  cinfo.jpegColorSpace = JColorSpace.unknown;
  cinfo.outColorSpace = JColorSpace.unknown;
  cinfo.scaleNum = 1;
  cinfo.scaleDenom = 1;
  cinfo.outputGamma = 1.0;
  cinfo.bufferedImage = false;
  cinfo.rawDataOut = false;
  cinfo.dctMethod = jdctDefault;
  cinfo.doFancyUpsampling = true;
  cinfo.doBlockSmoothing = true;
  cinfo.quantizeColors = false;
  cinfo.ditherMode = JDitherMode.fs;
  cinfo.twoPassQuantize = true;
  cinfo.desiredNumberOfColors = 256;
  cinfo.enable1passQuant = false;
  cinfo.enableExternalQuant = false;
  cinfo.enable2passQuant = false;
  cinfo.outputWidth = 0;
  cinfo.outputHeight = 0;
  cinfo.outColorComponents = 0;
  cinfo.outputComponents = 0;
  cinfo.recOutbufHeight = 1;
  cinfo.actualNumberOfColors = 0;
  cinfo.colormap = null;
  cinfo.outputScanline = 0;
  cinfo.inputScanNumber = 0;
  cinfo.inputImcuRow = 0;
  cinfo.outputScanNumber = 0;
  cinfo.outputImcuRow = 0;
  cinfo.coefBits = null;
  cinfo.dataPrecision = 8;
  cinfo.compInfo = [];
  cinfo.isBaseline = true;
  cinfo.progressiveMode = false;
  cinfo.arithCode = false;
  cinfo.restartInterval = 0;
  cinfo.sawJfifMarker = false;
  cinfo.jfifMajorVersion = 0;
  cinfo.jfifMinorVersion = 0;
  cinfo.densityUnit = 0;
  cinfo.xDensity = 1;
  cinfo.yDensity = 1;
  cinfo.sawAdobeMarker = false;
  cinfo.adobeTransform = 0;
  cinfo.ccir601Sampling = false;
  cinfo.markerList = null;
  cinfo.maxHSampFactor = 1;
  cinfo.maxVSampFactor = 1;
  cinfo.minDctHScaledSize = dctSize;
  cinfo.minDctVScaledSize = dctSize;
  cinfo.totalImcuRows = 0;
  cinfo.sampleRangeLimit = null;
  cinfo.compsInScan = 0;
  cinfo.mcusPerRow = 0;
  cinfo.mcuRowsInScan = 0;
  cinfo.blocksInMcu = 0;
  cinfo.ss = 0;
  cinfo.se = 0;
  cinfo.ah = 0;
  cinfo.al = 0;
  cinfo.blockSize = dctSize;
  cinfo.naturalOrder = [];
  cinfo.limSe = dctSize2 - 1;
  cinfo.unreadMarker = 0;
  for (int i = 0; i < numArithTbls; i++) {
    cinfo.arithDcL[i] = 0;
    cinfo.arithDcU[i] = 0;
    cinfo.arithAcK[i] = 0;
  }
  for (int i = 0; i < maxCompsInScan; i++) {
    //cinfo.curCompInfo[i] = null;
  }
  cinfo.master = null;
  cinfo.main = null;
  cinfo.coef = null;
  cinfo.post = null;
  cinfo.inputctl = null;
  cinfo.marker = null;
  cinfo.entropy = null;
  cinfo.idct = null;
  cinfo.upsample = null;
  cinfo.cconvert = null;
  cinfo.cquantize = null;
}

// ============================================================
// Destruction / Abort
// ============================================================

/// Destruction of a JPEG decompression object.
void jpegDestroyDecompress(JpegDecompress cinfo) {
  jpegDestroy(cinfo);
}

/// Abort processing of a JPEG decompression operation,
/// but don't destroy the object itself.
void jpegAbortDecompress(JpegDecompress cinfo) {
  jpegAbort(cinfo);
}

// ============================================================
// Set default decompression parameters
// ============================================================

/// Set default decompression parameters based on header data.
void _defaultDecompressParms(JpegDecompress cinfo) {
  final err = cinfo.err as JpegErrorMgr;

  // Guess the input colorspace, and set output colorspace accordingly.
  switch (cinfo.numComponents) {
    case 1:
      cinfo.jpegColorSpace = JColorSpace.grayscale;
      cinfo.outColorSpace = JColorSpace.grayscale;
      break;

    case 3:
      if (cinfo.sawJfifMarker) {
        cinfo.jpegColorSpace = JColorSpace.yCbCr; // JFIF implies YCbCr
      } else if (cinfo.sawAdobeMarker) {
        switch (cinfo.adobeTransform) {
          case 0:
            cinfo.jpegColorSpace = JColorSpace.rgb;
            break;
          case 1:
            cinfo.jpegColorSpace = JColorSpace.yCbCr;
            break;
          default:
            warnms1(cinfo, JMessageCode.jwrnAdobeXform, cinfo.adobeTransform);
            cinfo.jpegColorSpace = JColorSpace.yCbCr; // assume it's YCbCr
            break;
        }
      } else {
        // Saw no special markers, try to guess from the component IDs
        final cid0 = cinfo.compInfo[0].componentId;
        final cid1 = cinfo.compInfo[1].componentId;
        final cid2 = cinfo.compInfo[2].componentId;

        if (cid0 == 1 && cid1 == 2 && cid2 == 3) {
          cinfo.jpegColorSpace = JColorSpace.yCbCr; // assume JFIF w/out marker
        } else if (cid0 == 82 && cid1 == 71 && cid2 == 66) {
          cinfo.jpegColorSpace = JColorSpace.rgb; // ASCII 'R', 'G', 'B'
        } else {
          tracems3(err, 1, JMessageCode.jtrcUnknownIds, cid0, cid1, cid2);
          cinfo.jpegColorSpace = JColorSpace.yCbCr; // assume it's YCbCr
        }
      }
      // Always guess RGB is proper output colorspace.
      cinfo.outColorSpace = JColorSpace.rgb;
      break;

    case 4:
      if (cinfo.sawAdobeMarker) {
        switch (cinfo.adobeTransform) {
          case 0:
            cinfo.jpegColorSpace = JColorSpace.cmyk;
            break;
          case 2:
            cinfo.jpegColorSpace = JColorSpace.yCck;
            break;
          default:
            warnms1(cinfo, JMessageCode.jwrnAdobeXform, cinfo.adobeTransform);
            cinfo.jpegColorSpace = JColorSpace.yCck; // assume it's YCCK
            break;
        }
      } else {
        // No special markers, assume straight CMYK.
        cinfo.jpegColorSpace = JColorSpace.cmyk;
      }
      cinfo.outColorSpace = JColorSpace.cmyk;
      break;

    default:
      cinfo.jpegColorSpace = JColorSpace.unknown;
      cinfo.outColorSpace = JColorSpace.unknown;
      break;
  }

  // Set defaults for other decompression parameters.
  cinfo.scaleNum = 1; // 1:1 scaling
  cinfo.scaleDenom = 1;
  cinfo.outputGamma = 1.0;
  cinfo.bufferedImage = false;
  cinfo.rawDataOut = false;
  cinfo.dctMethod = JDctMethod.islow;
  cinfo.doFancyUpsampling = true;
  cinfo.doBlockSmoothing = true;
  cinfo.quantizeColors = false;
  // We set these in case application only sets quantize_colors.
  cinfo.ditherMode = JDitherMode.fs;
  cinfo.twoPassQuantize = true;
  cinfo.desiredNumberOfColors = 256;
  cinfo.colormap = null;
  // Initialize for no mode change in buffered-image mode.
  cinfo.enable1passQuant = false;
  cinfo.enableExternalQuant = false;
  cinfo.enable2passQuant = false;
}

// ============================================================
// jpeg_read_header
// ============================================================

/// Read the JPEG header.
/// Returns [jpegHeaderOk], [jpegHeaderTablesOnly], or [jpegSuspended].
int jpegReadHeader(JpegDecompress cinfo, bool requireImage) {
  if (cinfo.globalState != dStateStart && cinfo.globalState != dStateInheader) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  int retcode = jpegConsumeInput(cinfo);

  switch (retcode) {
    case jpegReachedSos:
      retcode = jpegHeaderOk;
      break;
    case jpegReachedEoi:
      if (requireImage) {
        errexit(cinfo, JMessageCode.jerrNoImage);
      }
      // Reset to start state
      jpegAbort(cinfo);
      retcode = jpegHeaderTablesOnly;
      break;
    case jpegSuspended:
      // no work
      break;
  }

  return retcode;
}

// ============================================================
// jpeg_consume_input
// ============================================================

/// Consume data in advance of what the decompressor requires.
/// This is a state machine that handles initial setup and transition
/// from header scanning to ready-for-start_decompress.
int jpegConsumeInput(JpegDecompress cinfo) {
  int retcode = jpegSuspended;

  switch (cinfo.globalState) {
    case dStateStart:
      // Start-of-datastream actions: reset appropriate modules
      cinfo.inputctl!.resetInputController!(cinfo);
      // Initialize application's data source module
      cinfo.src!.initSource!(cinfo);
      cinfo.globalState = dStateInheader;
      continue dStateInHeader;

    dStateInHeader:
    case dStateInheader:
      retcode = cinfo.inputctl!.consumeInput!(cinfo);
      if (retcode == jpegReachedSos) {
        // Found SOS, prepare to decompress
        _defaultDecompressParms(cinfo);
        cinfo.globalState = dStateReady;
      }
      break;

    case dStateReady:
      // Can't advance past first SOS until start_decompress is called
      retcode = jpegReachedSos;
      break;

    case dStatePreload:
    case dStatePrescan:
    case dStateScanning:
    case dStateRawOk:
    case dStateBufimage:
    case dStateBufpost:
    case dStateStopping:
      retcode = cinfo.inputctl!.consumeInput!(cinfo);
      break;

    default:
      errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  return retcode;
}

// ============================================================
// jpeg_input_complete
// ============================================================

/// Have we finished reading the input file?
bool jpegInputComplete(JpegDecompress cinfo) {
  if (cinfo.globalState < dStateStart || cinfo.globalState > dStateStopping) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }
  return cinfo.inputctl!.eoiReached;
}

// ============================================================
// jpeg_has_multiple_scans
// ============================================================

/// Is there more than one scan?
bool jpegHasMultipleScans(JpegDecompress cinfo) {
  if (cinfo.globalState < dStateReady || cinfo.globalState > dStateStopping) {
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }
  return cinfo.inputctl!.hasMultipleScans;
}

// ============================================================
// jpeg_finish_decompress
// ============================================================

/// Finish JPEG decompression.
/// Returns false if suspended.
bool jpegFinishDecompress(JpegDecompress cinfo) {
  if ((cinfo.globalState == dStateScanning ||
          cinfo.globalState == dStateRawOk) &&
      !cinfo.bufferedImage) {
    // Terminate final pass of non-buffered mode
    if (cinfo.outputScanline < cinfo.outputHeight) {
      errexit(cinfo, JMessageCode.jerrTooLittleData);
    }
    cinfo.master!.finishOutputPass!(cinfo);
    cinfo.globalState = dStateStopping;
  } else if (cinfo.globalState == dStateBufimage) {
    // Finishing after a buffered-image operation
    cinfo.globalState = dStateStopping;
  } else if (cinfo.globalState != dStateStopping) {
    // STOPPING = repeat call after a suspension, anything else is error
    errexit1(cinfo, JMessageCode.jerrBadState, cinfo.globalState);
  }

  // Read until EOI
  while (!cinfo.inputctl!.eoiReached) {
    if (cinfo.inputctl!.consumeInput!(cinfo) == jpegSuspended) {
      return false; // Suspend, come back later
    }
  }

  // Do final cleanup
  cinfo.src!.termSource!(cinfo);

  // We can use jpeg_abort to release memory and reset global_state
  jpegAbort(cinfo);
  return true;
}

// ============================================================
// jpeg_save_markers
// ============================================================

/// Control saving of COM and APPn markers into marker_list.
// Marker processors implemented in jdmarker.dart.
bool saveMarker(JpegDecompress cinfo) => saveMarkerReal(cinfo);
bool skipVariable(JpegDecompress cinfo) => skipVariableReal(cinfo);
bool getInterestingAppn(JpegDecompress cinfo) => getInterestingAppnReal(cinfo);
void jpegSaveMarkers(JpegDecompress cinfo, int markerCode, int lengthLimit) {
  final marker = cinfo.marker as MyMarkerReader;

  // Length limit mustn't be larger than what we can allocate
  final maxlength = cinfo.mem!.maxAllocChunk - 100; // approx sizeof struct
  if (lengthLimit > maxlength) {
    lengthLimit = maxlength;
  }

  // Choose processor routine to use.
  bool Function(JpegDecompress)? processor;
  if (lengthLimit > 0) {
    processor = saveMarker;
    // If saving APP0/APP14, save at least enough for our internal use.
    if (markerCode == mApp0 && lengthLimit < app0DataLen) {
      lengthLimit = app0DataLen;
    } else if (markerCode == mApp14 && lengthLimit < app14DataLen) {
      lengthLimit = app14DataLen;
    }
  } else {
    processor = skipVariable;
    // If discarding APP0/APP14, use our regular on-the-fly processor.
    if (markerCode == mApp0 || markerCode == mApp14) {
      processor = getInterestingAppn;
    }
  }

  if (markerCode == mCom) {
    marker.processCom = processor;
    marker.lengthLimitCom = lengthLimit;
  } else if (markerCode >= mApp0 && markerCode <= mApp15) {
    marker.processAppn[markerCode - mApp0] = processor;
    marker.lengthLimitAppn[markerCode - mApp0] = lengthLimit;
  } else {
    errexit1(cinfo, JMessageCode.jerrUnknownMarker, markerCode);
  }
}

// ============================================================
// jpeg_set_marker_processor
// ============================================================

/// Install a special processing method for COM or APPn markers.
void jpegSetMarkerProcessor(
  JpegDecompress cinfo,
  int markerCode,
  bool Function(JpegDecompress) routine,
) {
  final marker = cinfo.marker as MyMarkerReader;

  if (markerCode == mCom) {
    marker.processCom = routine;
  } else if (markerCode >= mApp0 && markerCode <= mApp15) {
    marker.processAppn[markerCode - mApp0] = routine;
  } else {
    errexit1(cinfo, JMessageCode.jerrUnknownMarker, markerCode);
  }
}

// ============================================================
// latch_quant_tables — save away a copy of each component's Q-table
// ============================================================

/// Save away a copy of the Q-table referenced by each component present
/// in the current scan, unless already saved during a prior scan.
///
/// The decompressor output side looks only at the saved quant tables,
/// not at the current Q-table slots.  Faithful port of latch_quant_tables
/// in jdinput.c.
void latchQuantTables(JpegDecompress cinfo) {
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    // No work if we already saved Q-table for this component
    if (compptr.quantTable != null) continue;
    // Make sure specified quantization table is present
    final qtblno = compptr.quantTblNo;
    if (qtblno < 0 ||
        qtblno >= numQuantTbls ||
        cinfo.quantTblPtrs[qtblno] == null) {
      errexit1(cinfo, JMessageCode.jerrNoQuantTable, qtblno);
    }
    // OK, save away the quantization table
    final src = cinfo.quantTblPtrs[qtblno]!;
    final qtbl = JQuantTbl();
    for (int i = 0; i < dctSize2; i++) {
      qtbl.quantval[i] = src.quantval[i];
    }
    qtbl.sentTable = src.sentTable;
    compptr.quantTable = qtbl;
  }
}

// ============================================================
// per_scan_setup — computations needed before processing a JPEG scan
// ============================================================

/// Do computations that are needed before processing a JPEG scan.
/// cinfo.compsInScan and cinfo.curCompInfo[] were set from the SOS marker.
/// Faithful port of per_scan_setup in jdinput.c.
void perScanSetup(JpegDecompress cinfo) {
  final dataUnit = cinfo.master!.lossless ? 1 : dctSize;

  if (cinfo.compsInScan == 1) {
    // Noninterleaved (single-component) scan
    final compptr = cinfo.curCompInfo[0];

    // Overall image size in MCUs
    cinfo.mcusPerRow = compptr.widthInBlocks;
    cinfo.mcuRowsInScan = compptr.heightInBlocks;

    // For noninterleaved scan, always one data unit per MCU
    compptr.mcuWidth = 1;
    compptr.mcuHeight = 1;
    compptr.mcuBlocks = 1;
    compptr.mcuSampleWidth = compptr.dctHScaledSize;
    compptr.lastColWidth = 1;
    // For noninterleaved scans, it is convenient to define lastRowHeight
    // as the number of data unit rows present in the last iMCU row.
    var tmp = compptr.heightInBlocks % compptr.vSampFactor;
    if (tmp == 0) tmp = compptr.vSampFactor;
    compptr.lastRowHeight = tmp;

    // Prepare array describing MCU composition
    cinfo.blocksInMcu = 1;
    cinfo.mcuMembership[0] = 0;
  } else {
    // Interleaved (multi-component) scan
    if (cinfo.compsInScan <= 0 || cinfo.compsInScan > maxCompsInScan) {
      errexit2(
        cinfo,
        JMessageCode.jerrComponentCount,
        cinfo.compsInScan,
        maxCompsInScan,
      );
    }

    // Overall image size in MCUs
    cinfo.mcusPerRow = jdivRoundUp(
      cinfo.imageWidth,
      cinfo.maxHSampFactor * dataUnit,
    );
    cinfo.mcuRowsInScan = jdivRoundUp(
      cinfo.imageHeight,
      cinfo.maxVSampFactor * dataUnit,
    );

    cinfo.blocksInMcu = 0;

    for (int ci = 0; ci < cinfo.compsInScan; ci++) {
      final compptr = cinfo.curCompInfo[ci];
      // Sampling factors give # of data units of component in each MCU
      compptr.mcuWidth = compptr.hSampFactor;
      compptr.mcuHeight = compptr.vSampFactor;
      compptr.mcuBlocks = compptr.mcuWidth * compptr.mcuHeight;
      compptr.mcuSampleWidth = compptr.mcuWidth * compptr.dctHScaledSize;
      // Figure number of non-dummy data units in last MCU column & row
      var tmp = compptr.widthInBlocks % compptr.mcuWidth;
      if (tmp == 0) tmp = compptr.mcuWidth;
      compptr.lastColWidth = tmp;
      tmp = compptr.heightInBlocks % compptr.mcuHeight;
      if (tmp == 0) tmp = compptr.mcuHeight;
      compptr.lastRowHeight = tmp;
      // Prepare array describing MCU composition
      var mcublks = compptr.mcuBlocks;
      if (cinfo.blocksInMcu + mcublks > dMaxBlocksInMcu) {
        errexit(cinfo, JMessageCode.jerrBadMcuSize);
      }
      while (mcublks-- > 0) {
        cinfo.mcuMembership[cinfo.blocksInMcu++] = ci;
      }
    }
  }
}

// ============================================================
// Input controller (simplified — mirrors jdinput.c minimal logic)
// ============================================================

/// Initialize the input controller.
void jinitInputController(JpegDecompress cinfo) {
  final ctl = JpegInputController();

  // State: are we currently reading markers (between scans) or
  // consuming entropy-coded data (inside a scan)?
  // Use a list to allow mutation from closures.
  final inScanFlag = [false];

  ctl.consumeInput = (JpegDecompress cinfo) {
    // After hitting EOI, read no further (consume_markers in jdinput.c).
    if (ctl.eoiReached) return jpegReachedEoi;
    if (inScanFlag[0] &&
        cinfo.coef != null &&
        cinfo.coef!.consumeData != null) {
      // Inside a scan: call the coefficient controller to decode data.
      final retcode = cinfo.coef!.consumeData!(cinfo);
      if (retcode == jpegScanCompleted) {
        // Scan finished: switch back to marker reading for the next SOS/EOI.
        inScanFlag[0] = false;
        cinfo.inputctl!.finishInputPass!(cinfo);
        // Fall through to read the next marker.
      } else if (retcode == jpegSuspended) {
        return jpegSuspended;
      } else {
        // jpegRowCompleted — keep consuming data.
        return retcode;
      }
    }
    // Between scans: read the next marker.
    final retcode = cinfo.marker!.readMarkers!(cinfo);
    if (retcode == jpegReachedSos) {
      // SOF-time precision validation (C jdinput.c initial_setup, lines
      // 59-71): lossy JPEG images must have 8 or 12 bits per sample;
      // lossless JPEG images can have 2 to 16 bits per sample.  Placed
      // here so it fires at jpegReadHeader time and also covers the
      // jpegReadCoefficients transcode path.
      if (cinfo.master?.lossless ?? false) {
        if (cinfo.dataPrecision < 2 || cinfo.dataPrecision > 16) {
          errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
        }
      } else {
        if (cinfo.dataPrecision != 8 && cinfo.dataPrecision != 12) {
          errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
        }
      }
      // Found SOS: start a new scan, but only if the coefficient
      // controller is initialized (skip during jpegReadHeader).
      if (cinfo.coef != null) {
        inScanFlag[0] = true;
        cinfo.inputctl!.startInputPass!(cinfo);
      }
    }
    return retcode;
  };

  ctl.resetInputController = (JpegDecompress cinfo) {
    inScanFlag[0] = false;
    cinfo.marker!.resetMarkerReader!(cinfo);
  };
  ctl.startInputPass = (JpegDecompress cinfo) {
    inScanFlag[0] = true; // Mark that we're inside a scan.
    perScanSetup(cinfo);
    if (!cinfo.master!.lossless) {
      latchQuantTables(cinfo);
    }

    // Start the entropy decoder for this scan.
    if (cinfo.entropy != null && cinfo.entropy!.startPass != null) {
      cinfo.entropy!.startPass!(cinfo);
    }
    // Start the coefficient controller's input pass.
    if (cinfo.coef != null && cinfo.coef!.startInputPass != null) {
      cinfo.coef!.startInputPass!(cinfo);
    }
  };
  ctl.finishInputPass = (JpegDecompress cinfo) {
    // Route consume_input back to marker reading (C: consume_input =
    // consume_markers).  The output side calls finishInputPass directly at
    // end of image (jdcoefct decompress_onepass), so this must not rely on
    // consumeInput's own scan-completed branch having run.
    inScanFlag[0] = false;
    // Flush any remaining bits in the entropy decoder's bit buffer
    // so the source position advances to the next marker.
    final entropy = cinfo.entropy?.impl;
    if (entropy != null) {
      if (entropy is HuffEntropyDecoder) {
        final bitsLeft = entropy.bitstate.bitsLeft;
        final discardedBytes = bitsLeft ~/ 8;
        if (discardedBytes > 0) {
          cinfo.src!.nextInputByte -= discardedBytes;
          cinfo.src!.bytesInBuffer += discardedBytes;
        }
        entropy.bitstate.bitsLeft = 0;
        entropy.bitstate.getBuffer = 0;
      } else if (entropy is PhuffEntropyDecoder) {
        final bitsLeft = entropy.bitstate.bitsLeft;
        final discardedBytes = bitsLeft ~/ 8;
        if (discardedBytes > 0) {
          cinfo.src!.nextInputByte -= discardedBytes;
          cinfo.src!.bytesInBuffer += discardedBytes;
        }
        entropy.bitstate.bitsLeft = 0;
        entropy.bitstate.getBuffer = 0;
      }
    }
  };
  ctl.hasMultipleScans = false;
  ctl.eoiReached = false;
  cinfo.inputctl = ctl;
}
