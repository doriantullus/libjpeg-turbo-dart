/*
 * jerror.dart
 *
 * Dart port of jerror.h and jerror.c.
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1998, Thomas G. Lane.
 * Portions Copyright (C) 1994-1997, Thomas G. Lane.
 * Modified 1997-2009 by Guido Vollbeding.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2010, 2012-2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file defines the error and message codes for the JPEG library and
 * implements the standard error-reporting and trace-message routines.
 */

// Diagnostic sink: stderr natively, console on the web. Routed through a
// conditional import so the library stays compilable for dart2js/dart2wasm
// (importing dart:io directly would make every message throw on the web, and
// would cost the package its Web platform tag on pub.dev).
import 'jerror_sink_web.dart' if (dart.library.io) 'jerror_sink_io.dart';

/// Recommended size of the format_message buffer.
const int jmsgLengthMax = 200;

/// Maximum size of a string parameter stored in [JpegErrorMgr.msgParm].
const int jmsgStrParmMax = 80;

/// JPEG library version string (mirrors jversion.h for JPEG_LIB_VERSION >= 80).
const String jversion = '8d  15-Jan-2012';

/// JPEG library copyright string (mirrors jversion.h with COPYRIGHT_YEAR
/// substituted by CMake).
const String jcopyright =
    'Copyright (C) 1991-2026 The libjpeg-turbo Project and many others';

/// Exit failure code (mirrors EXIT_FAILURE fallback in jerror.c).
const int exitFailure = 1;

/// All JPEG message/trace/warning codes from jerror.h.
///
/// The order of the enum values MUST match the C `J_MESSAGE_CODE` enum so that
/// the integer index of each value equals its C message code. [JMessageCode.jmsgLastMsgcode]
/// is a sentinel marking the end of the standard table.
enum JMessageCode {
  /// Must be first entry! Index 0.
  jmsgNoMessage, // "Bogus message code %d"
  // --- JERR_* error codes ---
  // Note: JERR_ARITH_NOTIMPL is omitted because it only exists for
  // JPEG_LIB_VERSION < 70, and jconfig.dart sets jpegLibVersion = 80.
  jerrBadAlignType,
  jerrBadAllocChunk,
  jerrBadBufferMode,
  jerrBadComponentId,
  jerrBadCropSpec, // JPEG_LIB_VERSION >= 70
  jerrBadDctCoef,
  jerrBadDctsize,
  jerrBadDropSampling, // JPEG_LIB_VERSION >= 70
  jerrBadHuffTable,
  jerrBadInColorspace,
  jerrBadJColorspace,
  jerrBadLength,
  jerrBadLibVersion,
  jerrBadMcuSize,
  jerrBadPoolId,
  jerrBadPrecision,
  jerrBadProgression,
  jerrBadProgScript,
  jerrBadSampling,
  jerrBadScanScript,
  jerrBadState,
  jerrBadStructSize,
  jerrBadVirtualAccess,
  jerrBufferSize,
  jerrCantSuspend,
  jerrCcir601Notimpl,
  jerrComponentCount,
  jerrConversionNotimpl,
  jerrDacIndex,
  jerrDacValue,
  jerrDhtIndex,
  jerrDqtIndex,
  jerrEmptyImage,
  jerrEmsRead,
  jerrEmsWrite,
  jerrEoiExpected,
  jerrFileRead,
  jerrFileWrite,
  jerrFractSampleNotimpl,
  jerrHuffClenOverflow,
  jerrHuffMissingCode,
  jerrImageTooBig,
  jerrInputEmpty,
  jerrInputEof,
  jerrMismatchedQuantTable,
  jerrMissingData,
  jerrModeChange,
  jerrNotimpl,
  jerrNotCompiled,
  jerrNoArithTable, // JPEG_LIB_VERSION >= 70
  jerrNoBackingStore,
  jerrNoHuffTable,
  jerrNoImage,
  jerrNoQuantTable,
  jerrNoSoi,
  jerrOutOfMemory,
  jerrQuantComponents,
  jerrQuantFewColors,
  jerrQuantManyColors,
  jerrSofDuplicate,
  jerrSofNoSos,
  jerrSofUnsupported,
  jerrSoiDuplicate,
  jerrSosNoSof,
  jerrTfileCreate,
  jerrTfileRead,
  jerrTfileSeek,
  jerrTfileWrite,
  jerrTooLittleData,
  jerrUnknownMarker,
  jerrVirtualBug,
  jerrWidthOverflow,
  jerrXmsRead,
  jerrXmsWrite,
  jmsgCopyright,
  jmsgVersion,

  // --- JTRC_* trace codes ---
  jtrc16bitTables,
  jtrcAdobe,
  jtrcApp0,
  jtrcApp14,
  jtrcDac,
  jtrcDht,
  jtrcDqt,
  jtrcDri,
  jtrcEmsClose,
  jtrcEmsOpen,
  jtrcEoi,
  jtrcHuffbits,
  jtrcJfif,
  jtrcJfifBadthumbnailsize,
  jtrcJfifExtension,
  jtrcJfifThumbnail,
  jtrcMiscMarker,
  jtrcParmlessMarker,
  jtrcQuantvals,
  jtrcQuant3Ncolors,
  jtrcQuantNcolors,
  jtrcQuantSelected,
  jtrcRecoveryAction,
  jtrcRst,
  jtrcSmoothNotimpl,
  jtrcSof,
  jtrcSofComponent,
  jtrcSoi,
  jtrcSos,
  jtrcSosComponent,
  jtrcSosParams,
  jtrcTfileClose,
  jtrcTfileOpen,
  jtrcThumbJpeg,
  jtrcThumbPalette,
  jtrcThumbRgb,
  jtrcUnknownIds,
  jtrcXmsClose,
  jtrcXmsOpen,

  // --- JWRN_* warning codes ---
  jwrnAdobeXform,
  jwrnArithBadCode, // JPEG_LIB_VERSION >= 70
  jwrnBogusProgression,
  jwrnExtraneousData,
  jwrnHitMarker,
  jwrnHuffBadCode,
  jwrnJfifMajor,
  jwrnJpegEof,
  jwrnMustResync,
  jwrnNotSequential,
  jwrnTooMuchData,
  jwrnBogusIcc,
  jerrBadRestart,

  /// Sentinel marking the end of the standard message table.
  jmsgLastMsgcode,
}

/// The standard JPEG message string table, indexed by [JMessageCode] index.
///
/// The entry at index 0 corresponds to [JMessageCode.jmsgNoMessage] and is the
/// fallback "bogus message code" string. The table mirrors the C
/// `jpeg_std_message_table` built from jerror.h.
const List<String> jpegStdMessageTable = <String>[
  'Bogus message code %d', // JMSG_NOMESSAGE
  // JERR_*
  'ALIGN_TYPE is wrong, please fix', // JERR_BAD_ALIGN_TYPE
  'MAX_ALLOC_CHUNK is wrong, please fix', // JERR_BAD_ALLOC_CHUNK
  'Bogus buffer control mode', // JERR_BAD_BUFFER_MODE
  'Invalid component ID %d in SOS', // JERR_BAD_COMPONENT_ID
  'Invalid crop request', // JERR_BAD_CROP_SPEC
  'DCT coefficient (lossy) or spatial difference (lossless) out of range', // JERR_BAD_DCT_COEF
  'IDCT output block size %d not supported', // JERR_BAD_DCTSIZE
  'Component index %d: mismatching sampling ratio %d:%d, %d:%d, %c', // JERR_BAD_DROP_SAMPLING
  'Bogus Huffman table definition', // JERR_BAD_HUFF_TABLE
  'Bogus input colorspace', // JERR_BAD_IN_COLORSPACE
  'Bogus JPEG colorspace', // JERR_BAD_J_COLORSPACE
  'Bogus marker length', // JERR_BAD_LENGTH
  'Wrong JPEG library version: library is %d, caller expects %d', // JERR_BAD_LIB_VERSION
  'Sampling factors too large for interleaved scan', // JERR_BAD_MCU_SIZE
  'Invalid memory pool code %d', // JERR_BAD_POOL_ID
  'Unsupported JPEG data precision %d', // JERR_BAD_PRECISION
  'Invalid progressive/lossless parameters Ss=%d Se=%d Ah=%d Al=%d', // JERR_BAD_PROGRESSION
  'Invalid progressive/lossless parameters at scan script entry %d', // JERR_BAD_PROG_SCRIPT
  'Bogus sampling factors', // JERR_BAD_SAMPLING
  'Invalid scan script at entry %d', // JERR_BAD_SCAN_SCRIPT
  'Improper call to JPEG library in state %d', // JERR_BAD_STATE
  'JPEG parameter struct mismatch: library thinks size is %u, caller expects %u', // JERR_BAD_STRUCT_SIZE
  'Bogus virtual array access', // JERR_BAD_VIRTUAL_ACCESS
  'Buffer passed to JPEG library is too small', // JERR_BUFFER_SIZE
  'Suspension not allowed here', // JERR_CANT_SUSPEND
  'CCIR601 sampling not implemented yet', // JERR_CCIR601_NOTIMPL
  'Too many color components: %d, max %d', // JERR_COMPONENT_COUNT
  'Unsupported color conversion request', // JERR_CONVERSION_NOTIMPL
  'Bogus DAC index %d', // JERR_DAC_INDEX
  'Bogus DAC value 0x%x', // JERR_DAC_VALUE
  'Bogus DHT index %d', // JERR_DHT_INDEX
  'Bogus DQT index %d', // JERR_DQT_INDEX
  'Empty JPEG image (DNL not supported)', // JERR_EMPTY_IMAGE
  'Read from EMS failed', // JERR_EMS_READ
  'Write to EMS failed', // JERR_EMS_WRITE
  "Didn't expect more than one scan", // JERR_EOI_EXPECTED
  'Input file read error', // JERR_FILE_READ
  'Output file write error --- out of disk space?', // JERR_FILE_WRITE
  'Fractional sampling not implemented yet', // JERR_FRACT_SAMPLE_NOTIMPL
  'Huffman code size table overflow', // JERR_HUFF_CLEN_OVERFLOW
  'Missing Huffman code table entry', // JERR_HUFF_MISSING_CODE
  'Maximum supported image dimension is %u pixels', // JERR_IMAGE_TOO_BIG
  'Empty input file', // JERR_INPUT_EMPTY
  'Premature end of input file', // JERR_INPUT_EOF
  'Cannot transcode due to multiple use of quantization table %d', // JERR_MISMATCHED_QUANT_TABLE
  'Scan script does not transmit all data', // JERR_MISSING_DATA
  'Invalid color quantization mode change', // JERR_MODE_CHANGE
  'Requested features are incompatible', // JERR_NOTIMPL
  'Requested feature was omitted at compile time', // JERR_NOT_COMPILED
  'Arithmetic table 0x%02x was not defined', // JERR_NO_ARITH_TABLE
  'Memory limit exceeded', // JERR_NO_BACKING_STORE
  'Huffman table 0x%02x was not defined', // JERR_NO_HUFF_TABLE
  'JPEG datastream contains no image', // JERR_NO_IMAGE
  'Quantization table 0x%02x was not defined', // JERR_NO_QUANT_TABLE
  'Not a JPEG file: starts with 0x%02x 0x%02x', // JERR_NO_SOI
  'Insufficient memory (case %d)', // JERR_OUT_OF_MEMORY
  'Cannot quantize more than %d color components', // JERR_QUANT_COMPONENTS
  'Cannot quantize to fewer than %d colors', // JERR_QUANT_FEW_COLORS
  'Cannot quantize to more than %d colors', // JERR_QUANT_MANY_COLORS
  'Invalid JPEG file structure: two SOF markers', // JERR_SOF_DUPLICATE
  'Invalid JPEG file structure: missing SOS marker', // JERR_SOF_NO_SOS
  'Unsupported JPEG process: SOF type 0x%02x', // JERR_SOF_UNSUPPORTED
  'Invalid JPEG file structure: two SOI markers', // JERR_SOI_DUPLICATE
  'Invalid JPEG file structure: SOS before SOF', // JERR_SOS_NO_SOF
  'Failed to create temporary file %s', // JERR_TFILE_CREATE
  'Read failed on temporary file', // JERR_TFILE_READ
  'Seek failed on temporary file', // JERR_TFILE_SEEK
  'Write failed on temporary file --- out of disk space?', // JERR_TFILE_WRITE
  'Application transferred too few scanlines', // JERR_TOO_LITTLE_DATA
  'Unsupported marker type 0x%02x', // JERR_UNKNOWN_MARKER
  'Virtual array controller messed up', // JERR_VIRTUAL_BUG
  'Image too wide for this implementation', // JERR_WIDTH_OVERFLOW
  'Read from XMS failed', // JERR_XMS_READ
  'Write to XMS failed', // JERR_XMS_WRITE
  jcopyright, // JMSG_COPYRIGHT
  jversion, // JMSG_VERSION
  // JTRC_*
  'Caution: quantization tables are too coarse for baseline JPEG', // JTRC_16BIT_TABLES
  'Adobe APP14 marker: version %d, flags 0x%04x 0x%04x, transform %d', // JTRC_ADOBE
  'Unknown APP0 marker (not JFIF), length %u', // JTRC_APP0
  'Unknown APP14 marker (not Adobe), length %u', // JTRC_APP14
  'Define Arithmetic Table 0x%02x: 0x%02x', // JTRC_DAC
  'Define Huffman Table 0x%02x', // JTRC_DHT
  'Define Quantization Table %d  precision %d', // JTRC_DQT
  'Define Restart Interval %u', // JTRC_DRI
  'Freed EMS handle %u', // JTRC_EMS_CLOSE
  'Obtained EMS handle %u', // JTRC_EMS_OPEN
  'End Of Image', // JTRC_EOI
  '        %3d %3d %3d %3d %3d %3d %3d %3d', // JTRC_HUFFBITS
  'JFIF APP0 marker: version %d.%02d, density %dx%d  %d', // JTRC_JFIF
  'Warning: thumbnail image size does not match data length %u', // JTRC_JFIF_BADTHUMBNAILSIZE
  'JFIF extension marker: type 0x%02x, length %u', // JTRC_JFIF_EXTENSION
  '    with %d x %d thumbnail image', // JTRC_JFIF_THUMBNAIL
  'Miscellaneous marker 0x%02x, length %u', // JTRC_MISC_MARKER
  'Unexpected marker 0x%02x', // JTRC_PARMLESS_MARKER
  '        %4u %4u %4u %4u %4u %4u %4u %4u', // JTRC_QUANTVALS
  'Quantizing to %d = %d*%d*%d colors', // JTRC_QUANT_3_NCOLORS
  'Quantizing to %d colors', // JTRC_QUANT_NCOLORS
  'Selected %d colors for quantization', // JTRC_QUANT_SELECTED
  'At marker 0x%02x, recovery action %d', // JTRC_RECOVERY_ACTION
  'RST%d', // JTRC_RST
  'Smoothing not supported with nonstandard sampling ratios', // JTRC_SMOOTH_NOTIMPL
  'Start Of Frame 0x%02x: width=%u, height=%u, components=%d', // JTRC_SOF
  '    Component %d: %dhx%dv q=%d', // JTRC_SOF_COMPONENT
  'Start of Image', // JTRC_SOI
  'Start Of Scan: %d components', // JTRC_SOS
  '    Component %d: dc=%d ac=%d', // JTRC_SOS_COMPONENT
  '  Ss=%d, Se=%d, Ah=%d, Al=%d', // JTRC_SOS_PARAMS
  'Closed temporary file %s', // JTRC_TFILE_CLOSE
  'Opened temporary file %s', // JTRC_TFILE_OPEN
  'JFIF extension marker: JPEG-compressed thumbnail image, length %u', // JTRC_THUMB_JPEG
  'JFIF extension marker: palette thumbnail image, length %u', // JTRC_THUMB_PALETTE
  'JFIF extension marker: RGB thumbnail image, length %u', // JTRC_THUMB_RGB
  'Unrecognized component IDs %d %d %d, assuming YCbCr (lossy) or RGB (lossless)', // JTRC_UNKNOWN_IDS
  'Freed XMS handle %u', // JTRC_XMS_CLOSE
  'Obtained XMS handle %u', // JTRC_XMS_OPEN
  // JWRN_*
  'Unknown Adobe color transform code %d', // JWRN_ADOBE_XFORM
  'Corrupt JPEG data: bad arithmetic code', // JWRN_ARITH_BAD_CODE
  'Inconsistent progression sequence for component %d coefficient %d', // JWRN_BOGUS_PROGRESSION
  'Corrupt JPEG data: %u extraneous bytes before marker 0x%02x', // JWRN_EXTRANEOUS_DATA
  'Corrupt JPEG data: premature end of data segment', // JWRN_HIT_MARKER
  'Corrupt JPEG data: bad Huffman code', // JWRN_HUFF_BAD_CODE
  'Warning: unknown JFIF revision number %d.%02d', // JWRN_JFIF_MAJOR
  'Premature end of JPEG file', // JWRN_JPEG_EOF
  'Corrupt JPEG data: found marker 0x%02x instead of RST%d', // JWRN_MUST_RESYNC
  'Invalid SOS parameters for sequential JPEG', // JWRN_NOT_SEQUENTIAL
  'Application transferred too many scanlines', // JWRN_TOO_MUCH_DATA
  'Corrupt JPEG data: bad ICC marker', // JWRN_BOGUS_ICC
  'Invalid restart interval %d; must be an integer multiple of the number of MCUs in an MCU row (%d)', // JERR_BAD_RESTART
];

/// The message-parameter union from `struct jpeg_error_mgr`.
///
/// In C this is `union { int i[8]; char s[JMSG_STR_PARM_MAX]; }`. In Dart we
/// model it as a class holding either an integer list (default) or a string.
class MsgParm {
  /// Integer parameters, used when the message format string contains `%d`,
  /// `%u`, `%x`, `%c`, etc.
  final List<int> i = List<int>.filled(8, 0);

  /// String parameter, used when the message format string contains `%s`.
  String s = '';

  /// Whether this parameter block carries a string (rather than integers).
  bool isString = false;

  /// Reset all parameters to their defaults.
  void reset() {
    for (int k = 0; k < 8; k++) {
      i[k] = 0;
    }
    s = '';
    isString = false;
  }

  /// Copy integer parameters from [values] into [i], starting at index 0.
  void setInts(List<int> values) {
    isString = false;
    s = '';
    for (int k = 0; k < 8 && k < values.length; k++) {
      i[k] = values[k];
    }
  }

  /// Set the string parameter [value], truncating to [jmsgStrParmMax] - 1
  /// characters (mirroring the `strncpy` + null-terminator behavior in the C
  /// macros).
  void setString(String value) {
    isString = true;
    for (int k = 0; k < 8; k++) {
      i[k] = 0;
    }
    s = value.length >= jmsgStrParmMax
        ? value.substring(0, jmsgStrParmMax - 1)
        : value;
  }
}

/// A fatal JPEG error, thrown by [JpegErrorMgr.errorExit] when no application
/// override is installed.
class JpegError implements Exception {
  /// The formatted error message.
  final String message;

  /// The message code that triggered the error, if available.
  final JMessageCode? code;

  JpegError(this.message, [this.code]);

  @override
  String toString() {
    if (code != null) {
      return 'JpegError(${code!.name}): $message';
    }
    return 'JpegError: $message';
  }
}

/// A recoverable JPEG warning, optionally emitted via [JpegErrorMgr.emitMessage].
class JpegWarning implements Exception {
  final String message;
  final JMessageCode? code;

  JpegWarning(this.message, [this.code]);

  @override
  String toString() {
    if (code != null) {
      return 'JpegWarning(${code!.name}): $message';
    }
    return 'JpegWarning: $message';
  }
}

/// Dart port of `struct jpeg_error_mgr`.
///
/// Instances are usually created via [jpegStdError] and attached to a
/// compress/decompress object. Applications can override the method callbacks
/// ([errorExit], [emitMessage], [outputMessage], [formatMessage],
/// [resetErrorMgr]) by replacing the function reference.
class JpegErrorMgr {
  // --- Callbacks (mirror the C function pointers) ---

  /// Fatal error handler: must not return to caller. Defaults to the standard
  /// implementation which prints the message and throws [JpegError].
  void Function(JpegErrorMgr err) errorExit = _standardErrorExit;

  /// Conditionally emit a trace or warning message.
  void Function(JpegErrorMgr err, int msgLevel) emitMessage =
      _standardEmitMessage;

  /// Actually output a trace or error message (default: stderr natively,
  /// the console on the web). Assign to redirect messages elsewhere.
  void Function(JpegErrorMgr err) outputMessage = _standardOutputMessage;

  /// Format a message string for the most recent JPEG error or message.
  String Function(JpegErrorMgr err) formatMessage = _standardFormatMessage;

  /// Reset error state variables at start of a new image.
  void Function(JpegErrorMgr err) resetErrorMgr = _standardResetErrorMgr;

  // --- Saved message code + parameters ---

  /// The message ID code (0 means "no error").
  int msgCode = 0;

  /// Message parameters (int[8] or string).
  final MsgParm msgParm = MsgParm();

  // --- Standard state variables ---

  /// Maximum msg_level that will be displayed.
  int traceLevel = 0;

  /// Number of corrupt-data warnings emitted so far.
  int numWarnings = 0;

  // --- Message table pointers ---

  /// Library error message table (defaults to [jpegStdMessageTable]).
  List<String> jpegMessageTable = jpegStdMessageTable;

  /// Table contains strings 0..[lastJpegMessage].
  int lastJpegMessage = JMessageCode.jmsgLastMsgcode.index - 1;

  /// Optional addon message table (non-library errors).
  List<String>? addonMessageTable;

  /// Code for first string in addon table.
  int firstAddonMessage = 0;

  /// Code for last string in addon table.
  int lastAddonMessage = 0;

  /// Set up the standard error-handling methods, mirroring `jpeg_std_error`.
  ///
  /// After calling this constructor (or [jpegStdError]), an application may
  /// override some of the method callbacks.
  JpegErrorMgr() {
    jpegMessageTable = jpegStdMessageTable;
    lastJpegMessage = JMessageCode.jmsgLastMsgcode.index - 1;
  }

  /// Returns the [JMessageCode] for [msgCode], or `null` if out of range.
  JMessageCode? get messageCode {
    if (msgCode >= 0 && msgCode < JMessageCode.jmsgLastMsgcode.index) {
      return JMessageCode.values[msgCode];
    }
    return null;
  }

  /// Format the most recent message into a string. Delegates to the
  /// [formatMessage] callback.
  String format() => formatMessage(this);

  /// Emit a warning (msg_level == -1) or trace message at the given level.
  void emit(int msgLevel) => emitMessage(this, msgLevel);

  /// Trigger a fatal error. Delegates to [errorExit].
  Never fatal() {
    errorExit(this);
    // errorExit is expected not to return; if it does, throw as a fallback.
    throw JpegError('error_exit returned', messageCode);
  }

  // --- Standard method implementations (see jerror.c) ---

  /// `error_exit` from jerror.c: always display the message, then throw.
  ///
  /// In the C version this calls `jpeg_destroy` and `exit(EXIT_FAILURE)`. In
  /// Dart we throw [JpegError] so callers can catch it and clean up.
  static void _standardErrorExit(JpegErrorMgr err) {
    // Always display the message.
    err.outputMessage(err);
    final String formatted = err.formatMessage(err);
    final JMessageCode? code = err.messageCode;
    throw JpegError(formatted, code);
  }

  /// `emit_message` from jerror.c.
  ///
  /// [msgLevel]:
  ///  - `-1`: recoverable corrupt-data warning. Show only the first warning
  ///    unless [traceLevel] >= 3, but always increment [numWarnings].
  ///  - `0`: important advisory message (always display).
  ///  - `1, 2, 3, ...`: successively more detailed tracing messages, shown
  ///    when [traceLevel] >= [msgLevel].
  static void _standardEmitMessage(JpegErrorMgr err, int msgLevel) {
    if (msgLevel < 0) {
      if (err.numWarnings == 0 || err.traceLevel >= 3) {
        err.outputMessage(err);
      }
      err.numWarnings++;
    } else {
      if (err.traceLevel >= msgLevel) {
        err.outputMessage(err);
      }
    }
  }

  /// `output_message` from jerror.c: format and print the message.
  ///
  /// Goes to stderr on native platforms; on the web there is no stderr, so it
  /// goes to the console instead.
  static void _standardOutputMessage(JpegErrorMgr err) {
    final String buffer = err.formatMessage(err);
    writeDiagnostic(buffer);
  }

  /// `format_message` from jerror.c.
  ///
  /// Looks up the message string in the appropriate table, detects whether a
  /// string parameter is expected (by scanning for `%s`), and formats the
  /// result using either the string parameter or up to 8 integer parameters.
  static String _standardFormatMessage(JpegErrorMgr err) {
    final int code = err.msgCode;
    String? msgText;

    // Look up message string in the standard library table.
    if (code > 0 && code <= err.lastJpegMessage) {
      msgText = err.jpegMessageTable[code];
    } else if (err.addonMessageTable != null &&
        code >= err.firstAddonMessage &&
        code <= err.lastAddonMessage) {
      msgText = err.addonMessageTable![code - err.firstAddonMessage];
    }

    // Defend against bogus message number.
    if (msgText == null) {
      err.msgParm.i[0] = code;
      msgText = err.jpegMessageTable[0];
    }

    // Check for string parameter, as indicated by %s in the message text.
    bool isString = false;
    int idx = msgText.indexOf('%');
    if (idx >= 0 && idx + 1 < msgText.length && msgText[idx + 1] == 's') {
      isString = true;
    }

    // Format the message into a buffer.
    if (isString) {
      return _sprintf(msgText, [err.msgParm.s]);
    } else {
      return _sprintf(msgText, err.msgParm.i);
    }
  }

  /// `reset_error_mgr` from jerror.c: reset [numWarnings] and [msgCode].
  /// [traceLevel] is not reset since it is an application-supplied parameter.
  static void _standardResetErrorMgr(JpegErrorMgr err) {
    err.numWarnings = 0;
    err.msgCode = 0;
  }
}

/// Create and return a standard [JpegErrorMgr], mirroring `jpeg_std_error`.
///
/// After this, the application may override some of the method callbacks.
JpegErrorMgr jpegStdError() {
  final JpegErrorMgr err = JpegErrorMgr();
  err.errorExit = JpegErrorMgr._standardErrorExit;
  err.emitMessage = JpegErrorMgr._standardEmitMessage;
  err.outputMessage = JpegErrorMgr._standardOutputMessage;
  err.formatMessage = JpegErrorMgr._standardFormatMessage;
  err.resetErrorMgr = JpegErrorMgr._standardResetErrorMgr;
  err.jpegMessageTable = jpegStdMessageTable;
  err.lastJpegMessage = JMessageCode.jmsgLastMsgcode.index - 1;
  return err;
}

// ---------------------------------------------------------------------------
// Minimal printf-style formatter used to expand JPEG message strings.
// ---------------------------------------------------------------------------

/// Format [fmt] with the given positional [args], supporting a subset of C
/// `printf` conversions sufficient for the JPEG message table:
/// `%d`, `%u`, `%x`, `%02x`, `%04x`, `%c`, `%s`, `%3d`, `%4u`, `%dx%d`, `.%02d`.
///
/// This intentionally handles only the specifiers that appear in
/// [jpegStdMessageTable]; unknown conversions are left untouched.
String _sprintf(String fmt, List<Object> args) {
  final StringBuffer out = StringBuffer();
  int argIndex = 0;

  int i = 0;
  while (i < fmt.length) {
    final int ch = fmt.codeUnitAt(i);
    if (ch != 0x25 /* '%' */ ) {
      out.writeCharCode(ch);
      i++;
      continue;
    }

    // We are at '%'. Parse the conversion.
    i++;
    if (i >= fmt.length) {
      out.writeCharCode(0x25);
      break;
    }

    // Collect optional flags / width / precision up to the conversion char.
    final StringBuffer spec = StringBuffer();
    // Flags.
    while (i < fmt.length &&
        (fmt[i] == '-' ||
            fmt[i] == '+' ||
            fmt[i] == ' ' ||
            fmt[i] == '#' ||
            fmt[i] == '0')) {
      spec.write(fmt[i]);
      i++;
    }
    // Width.
    while (i < fmt.length &&
        fmt.codeUnitAt(i) >= 0x30 &&
        fmt.codeUnitAt(i) <= 0x39) {
      spec.write(fmt[i]);
      i++;
    }
    // Precision.
    if (i < fmt.length && fmt[i] == '.') {
      spec.write('.');
      i++;
      while (i < fmt.length &&
          fmt.codeUnitAt(i) >= 0x30 &&
          fmt.codeUnitAt(i) <= 0x39) {
        spec.write(fmt[i]);
        i++;
      }
    }
    // Length modifiers (ignored for our purposes): h, l, ll, L, z, j, t.
    while (i < fmt.length &&
        (fmt[i] == 'h' ||
            fmt[i] == 'l' ||
            fmt[i] == 'L' ||
            fmt[i] == 'z' ||
            fmt[i] == 'j' ||
            fmt[i] == 't')) {
      i++;
    }

    if (i >= fmt.length) {
      out.writeCharCode(0x25);
      out.write(spec.toString());
      break;
    }

    final String conv = fmt[i];
    i++;
    final Object? arg = argIndex < args.length ? args[argIndex] : null;
    argIndex++;

    switch (conv) {
      case 'd':
      case 'i':
        out.write(
          _formatInt(arg == null ? 0 : (arg as num).toInt(), spec.toString()),
        );
        break;
      case 'u':
        out.write(
          _formatUint(arg == null ? 0 : (arg as num).toInt(), spec.toString()),
        );
        break;
      case 'x':
        out.write(
          _formatHex(arg == null ? 0 : (arg as num).toInt(), spec.toString()),
        );
        break;
      case 'X':
        out.write(
          _formatHex(
            arg == null ? 0 : (arg as num).toInt(),
            spec.toString(),
            upper: true,
          ),
        );
        break;
      case 'c':
        if (arg is num) {
          out.writeCharCode(arg.toInt());
        } else if (arg is String && arg.isNotEmpty) {
          out.write(arg[0]);
        } else {
          out.writeCharCode(0);
        }
        break;
      case 's':
        out.write(arg == null ? '(null)' : arg.toString());
        break;
      case '%':
        out.writeCharCode(0x25);
        argIndex--; // did not consume an argument
        break;
      default:
        // Unknown conversion: emit raw.
        out.writeCharCode(0x25);
        out.write(spec.toString());
        out.write(conv);
        argIndex--;
        break;
    }
  }

  return out.toString();
}

/// Parse the width field out of a printf spec buffer (e.g. "04" or "3").
int _specWidth(String spec) {
  final StringBuffer w = StringBuffer();
  for (int k = 0; k < spec.length; k++) {
    final String c = spec[k];
    if (c.codeUnitAt(0) >= 0x30 && c.codeUnitAt(0) <= 0x39) {
      w.write(c);
    }
  }
  return w.isEmpty ? 0 : int.parse(w.toString());
}

/// Whether the spec requests zero-padding (leading '0' with no '-' flag).
bool _specZeroPad(String spec) {
  for (int k = 0; k < spec.length; k++) {
    if (spec[k] == '0') return true;
    if (spec[k] != '+' && spec[k] != ' ' && spec[k] != '#') break;
  }
  return false;
}

String _formatInt(int value, String spec) {
  final int width = _specWidth(spec);
  final bool zeroPad = _specZeroPad(spec);
  final String sign = value < 0 ? '-' : '';
  final String digits = (value < 0 ? -value : value).toString();
  if (width == 0) return '$sign$digits';
  final int padLen = width - digits.length - sign.length;
  if (padLen <= 0) return '$sign$digits';
  if (zeroPad) {
    return '$sign${'0' * padLen}$digits';
  }
  return '${' ' * padLen}$sign$digits';
}

String _formatUint(int value, String spec) {
  final int width = _specWidth(spec);
  final bool zeroPad = _specZeroPad(spec);
  final String digits = (value < 0 ? value & 0x7fffffff : value).toString();
  if (width == 0) return digits;
  final int padLen = width - digits.length;
  if (padLen <= 0) return digits;
  if (zeroPad) {
    return '${'0' * padLen}$digits';
  }
  return '${' ' * padLen}$digits';
}

String _formatHex(int value, String spec, {bool upper = false}) {
  final int width = _specWidth(spec);
  final bool zeroPad = _specZeroPad(spec);
  String digits = (value & 0xffffffff).toRadixString(16);
  if (upper) digits = digits.toUpperCase();
  if (width == 0) return digits;
  final int padLen = width - digits.length;
  if (padLen <= 0) return digits;
  if (zeroPad) {
    return '${'0' * padLen}$digits';
  }
  return '${' ' * padLen}$digits';
}

// ---------------------------------------------------------------------------
// Helper functions mirroring the ERREXIT / WARNMS / TRACEMS macros.
// ---------------------------------------------------------------------------

/// `ERREXIT(cinfo, code)` — fatal error with no parameters.
Never errexit(dynamic cinfo, JMessageCode code) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.errorExit(err);
  throw JpegError('error_exit returned', code);
}

/// `ERREXIT1(cinfo, code, p1)` — fatal error with one int parameter.
Never errexit1(dynamic cinfo, JMessageCode code, int p1) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.errorExit(err);
  throw JpegError('error_exit returned', code);
}

/// `ERREXIT2(cinfo, code, p1, p2)` — fatal error with two int parameters.
Never errexit2(dynamic cinfo, JMessageCode code, int p1, int p2) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.errorExit(err);
  throw JpegError('error_exit returned', code);
}

/// `ERREXIT3(cinfo, code, p1, p2, p3)` — fatal error with three int parameters.
Never errexit3(dynamic cinfo, JMessageCode code, int p1, int p2, int p3) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.msgParm.i[2] = p3;
  err.errorExit(err);
  throw JpegError('error_exit returned', code);
}

/// `ERREXIT4(cinfo, code, p1, p2, p3, p4)` — fatal error with four int
/// parameters.
Never errexit4(
  dynamic cinfo,
  JMessageCode code,
  int p1,
  int p2,
  int p3,
  int p4,
) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.msgParm.i[2] = p3;
  err.msgParm.i[3] = p4;
  err.errorExit(err);
  throw JpegError('error_exit returned', code);
}

/// `ERREXIT6(cinfo, code, p1..p6)` — fatal error with six int parameters.
Never errexit6(
  dynamic cinfo,
  JMessageCode code,
  int p1,
  int p2,
  int p3,
  int p4,
  int p5,
  int p6,
) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.msgParm.i[2] = p3;
  err.msgParm.i[3] = p4;
  err.msgParm.i[4] = p5;
  err.msgParm.i[5] = p6;
  err.errorExit(err);
  throw JpegError('error_exit returned', code);
}

/// `ERREXITS(cinfo, code, str)` — fatal error with one string parameter.
Never errexits(dynamic cinfo, JMessageCode code, String str) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.setString(str);
  err.errorExit(err);
  throw JpegError('error_exit returned', code);
}

/// `WARNMS(cinfo, code)` — nonfatal warning with no parameters.
void warnms(dynamic cinfo, JMessageCode code) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.emitMessage(err, -1);
}

/// `WARNMS1(cinfo, code, p1)` — nonfatal warning with one int parameter.
void warnms1(dynamic cinfo, JMessageCode code, int p1) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.emitMessage(err, -1);
}

/// `WARNMS2(cinfo, code, p1, p2)` — nonfatal warning with two int parameters.
void warnms2(dynamic cinfo, JMessageCode code, int p1, int p2) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.emitMessage(err, -1);
}

/// `TRACEMS(cinfo, lvl, code)` — trace message with no parameters.
void tracems(dynamic cinfo, int lvl, JMessageCode code) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.emitMessage(err, lvl);
}

/// `TRACEMS1(cinfo, lvl, code, p1)` — trace message with one int parameter.
void tracems1(dynamic cinfo, int lvl, JMessageCode code, int p1) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.emitMessage(err, lvl);
}

/// `TRACEMS2(cinfo, lvl, code, p1, p2)` — trace message with two int
/// parameters.
void tracems2(dynamic cinfo, int lvl, JMessageCode code, int p1, int p2) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.emitMessage(err, lvl);
}

/// `TRACEMS3(cinfo, lvl, code, p1, p2, p3)` — trace message with three int
/// parameters.
void tracems3(
  dynamic cinfo,
  int lvl,
  JMessageCode code,
  int p1,
  int p2,
  int p3,
) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.msgParm.i[2] = p3;
  err.emitMessage(err, lvl);
}

/// `TRACEMS4(cinfo, lvl, code, p1..p4)` — trace message with four int
/// parameters.
void tracems4(
  dynamic cinfo,
  int lvl,
  JMessageCode code,
  int p1,
  int p2,
  int p3,
  int p4,
) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.msgParm.i[2] = p3;
  err.msgParm.i[3] = p4;
  err.emitMessage(err, lvl);
}

/// `TRACEMS5(cinfo, lvl, code, p1..p5)` — trace message with five int
/// parameters.
void tracems5(
  dynamic cinfo,
  int lvl,
  JMessageCode code,
  int p1,
  int p2,
  int p3,
  int p4,
  int p5,
) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.msgParm.i[2] = p3;
  err.msgParm.i[3] = p4;
  err.msgParm.i[4] = p5;
  err.emitMessage(err, lvl);
}

/// `TRACEMS8(cinfo, lvl, code, p1..p8)` — trace message with eight int
/// parameters.
void tracems8(
  dynamic cinfo,
  int lvl,
  JMessageCode code,
  int p1,
  int p2,
  int p3,
  int p4,
  int p5,
  int p6,
  int p7,
  int p8,
) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.reset();
  err.msgParm.i[0] = p1;
  err.msgParm.i[1] = p2;
  err.msgParm.i[2] = p3;
  err.msgParm.i[3] = p4;
  err.msgParm.i[4] = p5;
  err.msgParm.i[5] = p6;
  err.msgParm.i[6] = p7;
  err.msgParm.i[7] = p8;
  err.emitMessage(err, lvl);
}

/// `TRACEMSS(cinfo, lvl, code, str)` — trace message with one string
/// parameter.
void tracemss(dynamic cinfo, int lvl, JMessageCode code, String str) {
  final err = cinfo.err as JpegErrorMgr;
  err.msgCode = code.index;
  err.msgParm.setString(str);
  err.emitMessage(err, lvl);
}
