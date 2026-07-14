/*
 * jpeglib.dart
 *
 * Dart port of jpeglib.h
 * Application interface for the JPEG library.
 *
 * This file defines the main data structures for JPEG compression
 * and decompression, mirroring the C jpeglib.h API.
 *
 * Copyright (C) 1991-1998 Thomas G. Lane
 * Modified 2002-2009 by Guido Vollbeding
 * Lossless JPEG Modifications: Copyright (C) 1999 Ken Murchison
 * libjpeg-turbo Modifications: Copyright (C) 2009-2026 D. R. Commander
 * Copyright (C) 2015 Google, Inc.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

import 'jmorecfg.dart';

// ============================================================
// JPEG Constants (from the standard)
// ============================================================

/// The basic DCT block is 8x8 samples
const int dctSize = 8;

/// DCTSIZE squared; number of elements in a block
const int dctSize2 = 64;

/// Quantization tables are numbered 0..3
const int numQuantTbls = 4;

/// Huffman tables are numbered 0..3
const int numHuffTbls = 4;

/// Arithmetic coding tables are numbered 0..15
const int numArithTbls = 16;

/// JPEG limit on number of components in one scan
const int maxCompsInScan = 4;

/// JPEG limit on sampling factors
const int maxSampFactor = 4;

/// Compressor's limit on data units/MCU
const int cMaxBlocksInMcu = 10;

/// Decompressor's limit on data units/MCU
const int dMaxBlocksInMcu = 10;

// ============================================================
// Color spaces
// ============================================================

enum JColorSpace {
  unknown, // error/unspecified
  grayscale, // monochrome
  rgb, // red/green/blue
  yCbCr, // Y/Cb/Cr (also known as YUV)
  cmyk, // C/M/Y/K
  yCck, // Y/Cb/Cr/K
  extRgb, // red/green/blue
  extRgbx, // red/green/blue/x
  extBgr, // blue/green/red
  extBgrx, // blue/green/red/x
  extXbgr, // x/blue/green/red
  extXrgb, // x/red/green/blue
  extRgba, // red/green/blue/alpha
  extBgra, // blue/green/red/alpha
  extAbgr, // alpha/blue/green/red
  extArgb, // alpha/red/green/blue
  rgb565, // 5-bit red/6-bit green/5-bit blue
}

/// Check if colorspace is an extended RGB variant
bool isExtRgb(JColorSpace cs) {
  return cs == JColorSpace.rgb ||
      (cs.index >= JColorSpace.extRgb.index &&
          cs.index <= JColorSpace.extArgb.index);
}

// ============================================================
// DCT/IDCT algorithm options
// ============================================================

enum JDctMethod {
  islow, // accurate integer method
  ifast, // less accurate integer method (legacy)
  floatDct, // floating-point method (legacy)
}

const JDctMethod jdctDefault = JDctMethod.islow;
const JDctMethod jdctFastest = JDctMethod.ifast;

// ============================================================
// Dithering options for decompression
// ============================================================

enum JDitherMode {
  none, // no dithering
  ordered, // simple ordered dither
  fs, // Floyd-Steinberg error diffusion dither
}

// ============================================================
// Buffer modes
// ============================================================

enum JBufMode {
  passThru, // Plain stripwise operation
  saveSource, // Run source subobject only, save output
  crankDest, // Run dest subobject only, using saved data
  saveAndPass, // Run both subobjects, save output
}

// ============================================================
// Global state constants
// ============================================================

const int cStateStart = 100;
const int cStateScanning = 101;
const int cStateRawOk = 102;
const int cStateWrcoefs = 103;
const int dStateStart = 200;
const int dStateInheader = 201;
const int dStateReady = 202;
const int dStatePreload = 203;
const int dStatePrescan = 204;
const int dStateScanning = 205;
const int dStateRawOk = 206;
const int dStateBufimage = 207;
const int dStateBufpost = 208;
const int dStateRdcoefs = 209;
const int dStateStopping = 210;

// ============================================================
// JPEG return codes
// ============================================================

const int jpegSuspended = 0;
const int jpegHeaderOk = 1;
const int jpegHeaderTablesOnly = 2;
const int jpegReachedSos = 1;
const int jpegReachedEoi = 2;
const int jpegRowCompleted = 3;
const int jpegScanCompleted = 4;

// ============================================================
// Marker codes
// ============================================================

const int jpegRst0 = 0xD0;
const int jpegEoi = 0xD9;
const int jpegApp0 = 0xE0;
const int jpegCom = 0xFE;

// ============================================================
// Memory pool IDs
// ============================================================

const int jpoolPermanent = 0;
const int jpoolImage = 1;
const int jpoolNumPools = 2;

// ============================================================
// Data structures for images
// ============================================================

/// One block of DCT coefficients (64 elements)
typedef JBlock = List<int>;

/// Pointer to one row of coefficient blocks
typedef JBlockRow = List<JBlock>;

/// 2-D array of coefficient blocks
typedef JBlockArray = List<JBlockRow>;

/// 3-D array of coefficient blocks
typedef JBlockImage = List<JBlockArray>;

/// One image row of pixel samples
typedef JSampRow = List<int>;

/// 2-D JSAMPLE array
typedef JSampArray = List<JSampRow>;

/// 3-D JSAMPLE array (top index is color)
typedef JSampImage = List<JSampArray>;

// ============================================================
// Quantization table
// ============================================================

class JQuantTbl {
  /// Quantization step for each coefficient (natural array order, not zigzag)
  final List<int> quantval = List<int>.filled(dctSize2, 0);

  /// TRUE when table has been output
  bool sentTable = false;
}

// ============================================================
// Huffman coding table
// ============================================================

class JHuffTbl {
  /// bits[k] = number of symbols with codes of length k bits
  /// bits[0] is unused; bits has 17 entries
  final List<int> bits = List<int>.filled(17, 0);

  /// The symbols, in order of increasing code length
  final List<int> huffval = List<int>.filled(256, 0);

  /// TRUE when table has been output
  bool sentTable = false;
}

// ============================================================
// Component info
// ============================================================

class JpegComponentInfo {
  // Fixed over the whole image
  int componentId = 0; // identifier for this component (0..255)
  int componentIndex = 0; // index in SOF or cinfo->comp_info[]
  int hSampFactor = 0; // horizontal sampling factor (1..4)
  int vSampFactor = 0; // vertical sampling factor (1..4)
  int quantTblNo = 0; // quantization table selector (0..3)

  // May vary between scans
  int dcTblNo = 0; // DC entropy table selector (0..3)
  int acTblNo = 0; // AC entropy table selector (0..3)

  // Computed during compression/decompression startup
  int widthInBlocks = 0; // component width in data units (blocks)
  int heightInBlocks = 0; // component height in data units
  int dctHScaledSize = dctSize; // DCT horizontal scaled size
  int dctVScaledSize = dctSize; // DCT vertical scaled size
  int downsampledWidth = 0; // actual width in samples
  int downsampledHeight = 0; // actual height in samples
  bool componentNeeded = true; // do we need the value of this component?

  // Computed before starting a scan
  int mcuWidth = 0; // data units per MCU, horizontally
  int mcuHeight = 0; // data units per MCU, vertically
  int mcuBlocks = 0; // mcuWidth * mcuHeight
  int mcuSampleWidth = 0; // MCU width in samples
  int lastColWidth = 0; // non-dummy data units across in last MCU
  int lastRowHeight = 0; // non-dummy data units down in last MCU

  // Saved quantization table for component
  JQuantTbl? quantTable;

  // Private per-component storage for DCT/IDCT subsystem
  dynamic dctTable;
}

// ============================================================
// Scan info (for multi-scan files)
// ============================================================

class JpegScanInfo {
  int compsInScan = 0;
  List<int> componentIndex = List<int>.filled(maxCompsInScan, 0);
  int ss = 0; // spectral selection start (or predictor selection in lossless)
  int se = 0; // spectral selection end
  int ah = 0; // successive approximation high
  int al = 0; // successive approximation low (or point transform in lossless)
}

// ============================================================
// Saved marker
// ============================================================

class JpegSavedMarker {
  JpegSavedMarker? next;
  int marker = 0;
  int originalLength = 0;
  int dataLength = 0;
  List<int> data = [];
}

// ============================================================
// Common fields mixin
// ============================================================

/// Fields common to both compress and decompress master structs.
/// In C this was a macro `jpeg_common_fields`.
class JpegCommon {
  dynamic err; // Error handler module (JpegErrorMgr)
  JpegMemoryMgr? mem; // Memory manager module
  dynamic progress; // Progress monitor, or null
  dynamic clientData; // Available for use by application
  bool isDecompressor = false; // So common code can tell which is which
  int globalState = 0; // For checking call sequence validity
}

// ============================================================
// Error manager
// ============================================================

class JpegErrorMgr {
  int msgCode = 0;
  List<int> msgParmI = List<int>.filled(8, 0);
  String msgParmS = '';

  int traceLevel = 0;
  int numWarnings = 0;

  List<String> jpegMessageTable = [];
  int lastJpegMessage = 0;

  List<String>? addonMessageTable;
  int firstAddonMessage = 0;
  int lastAddonMessage = 0;

  void Function(JpegCommon cinfo)? errorExit;
  void Function(JpegCommon cinfo, int msgLevel)? emitMessage;
  void Function(JpegCommon cinfo)? outputMessage;
  void Function(JpegCommon cinfo, String buffer)? formatMessage;
  void Function(JpegCommon cinfo)? resetErrorMgr;
}

// ============================================================
// Progress monitor
// ============================================================

class JpegProgressMgr {
  void Function(JpegCommon cinfo)? progressMonitor;
  int passCounter = 0;
  int passLimit = 0;
  int completedPasses = 0;
  int totalPasses = 0;
}

// ============================================================
// Data destination (for compression)
// ============================================================

class JpegDestinationMgr {
  List<int> buffer = [];
  int nextOutputByte = 0; // index into buffer
  int freeInBuffer = 0;

  void Function(JpegCompress cinfo)? initDestination;
  bool Function(JpegCompress cinfo)? emptyOutputBuffer;
  void Function(JpegCompress cinfo)? termDestination;
}

// ============================================================
// Data source (for decompression)
// ============================================================

class JpegSourceMgr {
  List<int> buffer = [];
  int nextInputByte = 0; // index into buffer
  int bytesInBuffer = 0;

  void Function(JpegDecompress cinfo)? initSource;
  bool Function(JpegDecompress cinfo)? fillInputBuffer;
  void Function(JpegDecompress cinfo, int numBytes)? skipInputData;
  bool Function(JpegDecompress cinfo, int desired)? resyncToRestart;
  void Function(JpegDecompress cinfo)? termSource;
}

// ============================================================
// Memory manager
// ============================================================

class JpegMemoryMgr {
  // Pool-based storage: each pool holds allocated objects
  List<List<dynamic>> pools = List.generate(jpoolNumPools, (_) => []);

  int maxMemoryToUse = 0;
  int maxAllocChunk = 0x7FFFFFFF;

  dynamic Function(JpegCommon cinfo, int poolId, int size)? allocSmall;
  dynamic Function(JpegCommon cinfo, int poolId, int size)? allocLarge;
  JSampArray Function(
    JpegCommon cinfo,
    int poolId,
    int samplesPerRow,
    int numRows,
  )?
  allocSarray;
  JBlockArray Function(
    JpegCommon cinfo,
    int poolId,
    int blocksPerRow,
    int numRows,
  )?
  allocBarray;
  JvirtSarrayPtr Function(
    JpegCommon cinfo,
    int poolId,
    bool preZero,
    int samplesPerRow,
    int numRows,
    int maxAccess,
  )?
  requestVirtSarray;
  JvirtBarrayPtr Function(
    JpegCommon cinfo,
    int poolId,
    bool preZero,
    int blocksPerRow,
    int numRows,
    int maxAccess,
  )?
  requestVirtBarray;
  void Function(JpegCommon cinfo)? realizeVirtArrays;
  JSampArray Function(
    JpegCommon cinfo,
    JvirtSarrayPtr ptr,
    int startRow,
    int numRows,
    bool writable,
  )?
  accessVirtSarray;
  JBlockArray Function(
    JpegCommon cinfo,
    JvirtBarrayPtr ptr,
    int startRow,
    int numRows,
    bool writable,
  )?
  accessVirtBarray;
  void Function(JpegCommon cinfo, int poolId)? freePool;
  void Function(JpegCommon cinfo)? selfDestruct;
}

/// Virtual array control for sample arrays
class JvirtSarrayPtr {
  bool preZero = false;
  int samplesPerRow = 0;
  int numRows = 0;
  int maxAccess = 0;
  bool realized = false;
  JSampArray? data;
  int startRow = 0;
  bool dirty = false;
}

/// Virtual array control for block arrays
class JvirtBarrayPtr {
  bool preZero = false;
  int blocksPerRow = 0;
  int numRows = 0;
  int maxAccess = 0;
  bool realized = false;
  JBlockArray? data;
  int startRow = 0;
  bool dirty = false;
}

// ============================================================
// Compression master struct
// ============================================================

class JpegCompress extends JpegCommon {
  JpegDestinationMgr? dest;

  // Description of source image
  int imageWidth = 0;
  int imageHeight = 0;
  int inputComponents = 0;
  JColorSpace inColorSpace = JColorSpace.unknown;
  double inputGamma = 1.0;

  // Compression parameters
  int scaleNum = 1;
  int scaleDenom = 1;
  int jpegWidth = 0;
  int jpegHeight = 0;

  int dataPrecision = 8;
  int numComponents = 0;
  JColorSpace jpegColorSpace = JColorSpace.unknown;

  List<JpegComponentInfo> compInfo = [];
  List<JQuantTbl?> quantTblPtrs = List<JQuantTbl?>.filled(numQuantTbls, null);
  List<int> qScaleFactor = List<int>.filled(numQuantTbls, 100);
  List<JHuffTbl?> dcHuffTblPtrs = List<JHuffTbl?>.filled(numHuffTbls, null);
  List<JHuffTbl?> acHuffTblPtrs = List<JHuffTbl?>.filled(numHuffTbls, null);
  List<int> arithDcL = List<int>.filled(numArithTbls, 0);
  List<int> arithDcU = List<int>.filled(numArithTbls, 0);
  List<int> arithAcK = List<int>.filled(numArithTbls, 0);

  int numScans = 0;
  List<JpegScanInfo> scanInfo = [];

  bool rawDataIn = false;
  bool arithCode = false;
  bool optimizeCoding = false;
  bool ccir601Sampling = false;
  bool doFancyDownsampling = true;
  int smoothingFactor = 0;
  JDctMethod dctMethod = jdctDefault;

  int restartInterval = 0;
  int restartInRows = 0;

  bool writeJfifHeader = true;
  int jfifMajorVersion = 1;
  int jfifMinorVersion = 2;
  int densityUnit = 0;
  int xDensity = 1;
  int yDensity = 1;
  bool writeAdobeMarker = false;

  int nextScanline = 0;

  // Computed during compression startup
  bool progressiveMode = false;
  int maxHSampFactor = 1;
  int maxVSampFactor = 1;
  int minDctHScaledSize = dctSize;
  int minDctVScaledSize = dctSize;
  int totalImcuRows = 0;

  // Valid during any one scan
  int compsInScan = 0;
  List<JpegComponentInfo> curCompInfo = List<JpegComponentInfo>.generate(
    maxCompsInScan,
    (_) => JpegComponentInfo(),
  );
  int mcusPerRow = 0;
  int mcuRowsInScan = 0;
  int blocksInMcu = 0;
  List<int> mcuMembership = List<int>.filled(cMaxBlocksInMcu, 0);
  int ss = 0;
  int se = 0;
  int ah = 0;
  int al = 0;

  int blockSize = dctSize;
  List<int> naturalOrder = [];
  int limSe = dctSize2 - 1;

  // Subobjects (method pointers + private state)
  JpegCompMaster? master;
  JpegCMainController? main;
  JpegCPrepController? prep;
  JpegCCoefController? coef;
  JpegMarkerWriter? marker;
  JpegColorConverter? cconvert;
  JpegDownsampler? downsample;
  JpegForwardDct? fdct;
  JpegEntropyEncoder? entropy;
}

// ============================================================
// Decompression master struct
// ============================================================

class JpegDecompress extends JpegCommon {
  JpegSourceMgr? src;

  // Basic description of image (from jpeg_read_header)
  int imageWidth = 0;
  int imageHeight = 0;
  int numComponents = 0;
  JColorSpace jpegColorSpace = JColorSpace.unknown;

  // Decompression processing parameters
  JColorSpace outColorSpace = JColorSpace.unknown;
  int scaleNum = 1;
  int scaleDenom = 1;
  double outputGamma = 1.0;
  bool bufferedImage = false;
  bool rawDataOut = false;
  JDctMethod dctMethod = jdctDefault;
  bool doFancyUpsampling = true;
  bool doBlockSmoothing = true;

  bool quantizeColors = false;
  JDitherMode ditherMode = JDitherMode.none;
  bool twoPassQuantize = true;
  int desiredNumberOfColors = 256;
  bool enable1passQuant = true;
  bool enableExternalQuant = false;
  bool enable2passQuant = true;

  // Computed by jpeg_start_decompress
  int outputWidth = 0;
  int outputHeight = 0;
  int outColorComponents = 0;
  int outputComponents = 0;
  int recOutbufHeight = 1;

  int actualNumberOfColors = 0;
  JSampArray? colormap;

  // State variables
  int outputScanline = 0;
  int inputScanNumber = 0;
  int inputImcuRow = 0;
  int outputScanNumber = 0;
  int outputImcuRow = 0;
  List<List<int>>? coefBits;

  // Internal parameters
  List<JQuantTbl?> quantTblPtrs = List<JQuantTbl?>.filled(numQuantTbls, null);
  List<JHuffTbl?> dcHuffTblPtrs = List<JHuffTbl?>.filled(numHuffTbls, null);
  List<JHuffTbl?> acHuffTblPtrs = List<JHuffTbl?>.filled(numHuffTbls, null);

  int dataPrecision = 8;
  List<JpegComponentInfo> compInfo = [];

  bool isBaseline = true;
  bool progressiveMode = false;
  bool arithCode = false;

  List<int> arithDcL = List<int>.filled(numArithTbls, 0);
  List<int> arithDcU = List<int>.filled(numArithTbls, 0);
  List<int> arithAcK = List<int>.filled(numArithTbls, 0);

  int restartInterval = 0;

  bool sawJfifMarker = false;
  int jfifMajorVersion = 0;
  int jfifMinorVersion = 0;
  int densityUnit = 0;
  int xDensity = 1;
  int yDensity = 1;
  bool sawAdobeMarker = false;
  int adobeTransform = 0;

  bool ccir601Sampling = false;
  JpegSavedMarker? markerList;

  // Computed during decompression startup
  int maxHSampFactor = 1;
  int maxVSampFactor = 1;
  int minDctHScaledSize = dctSize;
  int minDctVScaledSize = dctSize;
  int totalImcuRows = 0;

  List<int>? sampleRangeLimit;

  /// Base offset into [sampleRangeLimit], matching C's pointer advance of
  /// (MAXJSAMPLE+1) that allows negative subscripts of the simple table.
  /// Consumers index `sampleRangeLimit[x + sampleRangeLimitBase]`.
  /// Set by prepareRangeLimitTable (per-precision: maxSample + 1).
  int sampleRangeLimitBase = maxJsample + 1;

  /// Maximum legal sample value for the current data precision
  /// (C _MAXJSAMPLE: 255 at 8-bit, 4095 at 12-bit).
  int get maxSample => (1 << dataPrecision) - 1;

  /// Center sample value for the current data precision
  /// (C _CENTERJSAMPLE: 128 at 8-bit, 2048 at 12-bit).
  int get centerSample => 1 << (dataPrecision - 1);

  /// The selected C module set's _MAXJSAMPLE: C compiles the sample
  /// pipeline at 8/12/16 bits and picks the smallest bucket that fits the
  /// data precision, so e.g. a 10-bit lossless image runs through the
  /// 12-bit modules whose _MAXJSAMPLE is 4095.  Used where C writes the
  /// module constant rather than a per-image value (alpha fill).
  int get moduleMaxSample =>
      dataPrecision <= 8 ? 255 : (dataPrecision <= 12 ? 4095 : 65535);

  // Valid during any one scan
  int compsInScan = 0;
  List<JpegComponentInfo> curCompInfo = List<JpegComponentInfo>.generate(
    maxCompsInScan,
    (_) => JpegComponentInfo(),
  );
  int mcusPerRow = 0;
  int mcuRowsInScan = 0;
  int blocksInMcu = 0;
  List<int> mcuMembership = List<int>.filled(dMaxBlocksInMcu, 0);
  int ss = 0;
  int se = 0;
  int ah = 0;
  int al = 0;

  int blockSize = dctSize;
  List<int> naturalOrder = [];
  int limSe = dctSize2 - 1;

  int unreadMarker = 0;

  // Subobjects
  JpegDecompMaster? master;
  JpegDMainController? main;
  JpegDCoefController? coef;
  JpegDPostController? post;
  JpegInputController? inputctl;
  JpegMarkerReader? marker;
  JpegEntropyDecoder? entropy;
  JpegInverseDct? idct;
  JpegUpsampler? upsample;
  JpegColorDeconverter? cconvert;
  JpegColorQuantizer? cquantize;

  // ICC profile data (set by jpegReadIccProfile)
  List<int>? iccProfileData;
  int iccProfileDataLen = 0;
}

// ============================================================
// Compression subobject stubs (method pointer holders)
// ============================================================

class JpegCompMaster {
  void Function(JpegCompress cinfo)? prepareForPass;
  void Function(JpegCompress cinfo)? passStartup;
  void Function(JpegCompress cinfo)? finishPass;
  bool callPassStartup = false;
  bool isLastPass = false;
  bool lossless = false;
  int simdSupport = 0;
  int simdHuffman = 0;
}

class JpegCMainController {
  void Function(JpegCompress cinfo, JBufMode passMode)? startPass;
  void Function(
    JpegCompress cinfo,
    JSampArray inputBuf,
    List<int> inRowCtr,
    int inRowsAvail,
  )?
  processData;
}

class JpegCPrepController {
  void Function(JpegCompress cinfo, JBufMode passMode)? startPass;
  void Function(
    JpegCompress cinfo,
    JSampArray inputBuf,
    List<int> inRowCtr,
    int inRowsAvail,
    JSampImage outputBuf,
    List<int> outRowGroupCtr,
    int outRowGroupsAvail,
  )?
  preProcessData;
}

class JpegCCoefController {
  void Function(JpegCompress cinfo, JBufMode passMode)? startPass;
  bool Function(JpegCompress cinfo, JSampImage? inputBuf)? compressData;
}

class JpegMarkerWriter {
  void Function(JpegCompress cinfo)? writeFileHeader;
  void Function(JpegCompress cinfo)? writeFrameHeader;
  void Function(JpegCompress cinfo)? writeScanHeader;
  void Function(JpegCompress cinfo)? writeFileTrailer;
  void Function(JpegCompress cinfo)? writeTablesOnly;
  void Function(JpegCompress cinfo, int marker, int datalen)? writeMarkerHeader;
  void Function(JpegCompress cinfo, int val)? writeMarkerByte;
}

class JpegColorConverter {
  void Function(JpegCompress cinfo)? startPass;
  void Function(
    JpegCompress cinfo,
    JSampArray inputBuf,
    JSampImage outputBuf,
    int outputRow,
    int numRows,
  )?
  colorConvert;
}

class JpegDownsampler {
  void Function(JpegCompress cinfo)? startPass;
  void Function(
    JpegCompress cinfo,
    JSampImage inputBuf,
    int inRowIndex,
    JSampImage outputBuf,
    int outRowGroupIndex,
  )?
  downsample;
  bool needContextRows = false;
}

class JpegForwardDct {
  void Function(JpegCompress cinfo)? startPass;
  void Function(
    JpegCompress cinfo,
    JpegComponentInfo compptr,
    JSampArray sampleData,
    JBlockRow coefBlocks,
    int startRow,
    int startCol,
    int numBlocks,
  )?
  forwardDct;
}

class JpegEntropyEncoder {
  void Function(JpegCompress cinfo, bool gatherStatistics)? startPass;
  bool Function(JpegCompress cinfo, List<JBlockRow> mcuData)? encodeMcu;
  int Function(
    JpegCompress cinfo,
    List<List<List<int>>> diffBuf,
    int mcuRowNum,
    int mcuColNum,
    int nMcu,
  )?
  encodeMcus;
  void Function(JpegCompress cinfo)? finishPass;

  /// Backing implementation object (e.g. PhuffEntropyEncoder, LhuffEntropyEncoder).
  /// In C, this is achieved via struct embedding + pointer cast.
  dynamic impl;
}

// ============================================================
// Decompression subobject stubs
// ============================================================

class JpegDecompMaster {
  void Function(JpegDecompress cinfo)? prepareForOutputPass;
  void Function(JpegDecompress cinfo)? finishOutputPass;
  bool isDummyPass = false;
  bool lossless = false;
  int firstImcuCol = 0;
  int lastImcuCol = 0;
  List<int> firstMcuCol = List<int>.filled(maxComponents, 0);
  List<int> lastMcuCol = List<int>.filled(maxComponents, 0);
  bool jinitUpsamplerNoAlloc = false;
  int lastGoodImcuRow = 0;
  JpegSavedMarker? markerListEnd;
  int simdSupport = 0;
  int simdHuffman = 0;
  int jpegDataPrecision = 8;
}

class JpegDMainController {
  void Function(JpegDecompress cinfo, JBufMode passMode)? startPass;
  void Function(
    JpegDecompress cinfo,
    JSampArray outputBuf,
    List<int> outRowCtr,
    int outRowsAvail,
  )?
  processData;
}

class JpegDCoefController {
  void Function(JpegDecompress cinfo)? startInputPass;
  int Function(JpegDecompress cinfo)? consumeData;
  void Function(JpegDecompress cinfo)? startOutputPass;
  int Function(JpegDecompress cinfo, JSampImage outputBuf)? decompressData;
  int mcuCtr = 0;
  int mcuVertOffset = 0;
  int mcuRowsPerImcuRow = 0;
  List<JvirtBarrayPtr?>? coefArrays;
}

class JpegDPostController {
  void Function(JpegDecompress cinfo, JBufMode passMode)? startPass;
  void Function(
    JpegDecompress cinfo,
    JSampImage inputBuf,
    List<int> inRowGroupCtr,
    int inRowGroupsAvail,
    JSampArray outputBuf,
    List<int> outRowCtr,
    int outRowsAvail,
  )?
  postData;
}

class JpegInputController {
  int Function(JpegDecompress cinfo)? consumeInput;
  void Function(JpegDecompress cinfo)? resetInputController;
  void Function(JpegDecompress cinfo)? startInputPass;
  void Function(JpegDecompress cinfo)? finishInputPass;
  bool hasMultipleScans = false;
  bool eoiReached = false;
}

class JpegMarkerReader {
  void Function(JpegDecompress cinfo)? resetMarkerReader;
  int Function(JpegDecompress cinfo)? readMarkers;
  dynamic readRestartMarker;
  bool sawSoi = false;
  bool sawSof = false;
  int nextRestartNum = 0;
  int discardedBytes = 0;
}

class JpegEntropyDecoder {
  void Function(JpegDecompress cinfo)? startPass;
  bool Function(JpegDecompress cinfo, List<JBlockRow> mcuData)? decodeMcu;
  int Function(
    JpegDecompress cinfo,
    List<List<List<int>>> diffBuf,
    int mcuRowNum,
    int mcuColNum,
    int nMcu,
  )?
  decodeMcus;
  bool Function(JpegDecompress cinfo)? processRestart;
  bool insufficientData = false;

  /// Backing implementation object (e.g. PhuffEntropyDecoder, LhuffEntropyDecoder).
  /// In C, this is achieved via struct embedding + pointer cast.
  dynamic impl;
}

class JpegInverseDct {
  void Function(JpegDecompress cinfo)? startPass;
  List<
    void Function(
      JpegDecompress cinfo,
      JpegComponentInfo compptr,
      List<int> coefBlock,
      JSampArray outputBuf,
      int outputCol,
    )?
  >
  inverseDct =
      List<
        void Function(
          JpegDecompress cinfo,
          JpegComponentInfo compptr,
          List<int> coefBlock,
          JSampArray outputBuf,
          int outputCol,
        )?
      >.filled(maxComponents, null);
}

class JpegUpsampler {
  void Function(JpegDecompress cinfo)? startPass;
  void Function(
    JpegDecompress cinfo,
    JSampImage inputBuf,
    List<int> inRowGroupCtr,
    int inRowGroupsAvail,
    JSampArray outputBuf,
    List<int> outRowCtr,
    int outRowsAvail,
  )?
  upsample;
  bool needContextRows = false;
}

class JpegColorDeconverter {
  void Function(JpegDecompress cinfo)? startPass;
  void Function(
    JpegDecompress cinfo,
    JSampImage inputBuf,
    int inputRow,
    JSampArray outputBuf,
    int numRows,
  )?
  colorConvert;
}

class JpegColorQuantizer {
  void Function(JpegDecompress cinfo, bool isPreScan)? startPass;
  void Function(
    JpegDecompress cinfo,
    JSampArray inputBuf,
    JSampArray outputBuf,
    int numRows,
  )?
  colorQuantize;
  void Function(JpegDecompress cinfo)? finishPass;
  void Function(JpegDecompress cinfo)? newColorMap;
}
