/*
 * libjpeg_turbo_dart.dart
 *
 * Main library export file for the Dart port of libjpeg-turbo.
 *
 * Copyright (C) 2009-2026 D. R. Commander
 * Copyright (C) 1991-2020 Thomas G. Lane, Guido Vollbeding
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 *
 * This software is based in part on the work of the Independent JPEG Group.
 */

// Core configuration and types — these are the primary public API
export 'src/jconfig.dart' hide cLosslessSupported, dLosslessSupported;
export 'src/jmorecfg.dart' hide rightShift;
export 'src/jpeglib.dart' hide JpegErrorMgr;
export 'src/jerror.dart';
export 'src/jutils.dart';
export 'src/jmemmgr.dart';
export 'src/jmem_dest.dart';
export 'src/jmem_src.dart';
export 'src/jstream_src.dart';
export 'src/jcomapi.dart';
export 'src/jpegapicomp.dart';

// DCT/IDCT
export 'src/jdct.dart' hide dctSize, dctSize2, rightShift;
export 'src/jfdct_islow.dart';
export 'src/jfdct_ifast.dart';
export 'src/jfdct_float.dart';
export 'src/jidct_islow.dart';
export 'src/jidct_ifast.dart';
export 'src/jidct_float.dart';
export 'src/jidct_red.dart';

// Huffman coding
export 'src/jhuff_common.dart';
export 'src/jstdhuff.dart';
export 'src/jchuff.dart';
export 'src/jdhuff.dart';

// Arithmetic coding
export 'src/jaricom.dart';
export 'src/jcarith.dart'
    hide
        encodeMcuDcFirst,
        encodeMcuAcFirst,
        encodeMcuDcRefine,
        encodeMcuAcRefine;
export 'src/jdarith.dart'
    hide
        decodeMcuDcFirst,
        decodeMcuAcFirst,
        decodeMcuDcRefine,
        decodeMcuAcRefine;

// Color conversion
export 'src/jccolor.dart'
    hide rgbRgbConvert, rgbGrayConvert, fix, nullConvert, grayscaleConvert;
export 'src/jdcolor.dart'
    hide rgbRgbConvert, rgbGrayConvert, nullConvert, grayscaleConvert;

// Sampling
export 'src/jcsample.dart';
export 'src/jdsample.dart';

// Compression pipeline
export 'src/jcapimin.dart'
    hide jpegDestroyCompress, jpegAbortCompress, jpegCopyCriticalParameters;
export 'src/jcapistd.dart';
export 'src/jcparam.dart';
export 'src/jcinit.dart';
export 'src/jcmaster.dart';
export 'src/jcmarker.dart';
export 'src/jccoefct.dart';
export 'src/jcdctmgr.dart';
export 'src/jcmainct.dart';
export 'src/jcprepct.dart';
export 'src/jcphuff.dart'
    hide
        encodeMcuDcFirst,
        encodeMcuAcFirst,
        encodeMcuDcRefine,
        encodeMcuAcRefine;
export 'src/jclhuff.dart';
export 'src/jcdiffct.dart';
export 'src/jctrans.dart' hide jpegCopyCriticalParameters, jpegSuppressTables;
export 'src/jcicc.dart';

// Decompression pipeline
export 'src/jdapimin.dart'
    hide jpegDestroyDecompress, jpegAbortDecompress, jpegSaveMarkers;
export 'src/jdapistd.dart';
export 'src/jdmaster.dart';
export 'src/jdmarker.dart';
export 'src/jdcoefct.dart' hide startInputPass, startOutputPass;
export 'src/jddctmgr.dart' hide InverseDctMethod;
export 'src/jdmainct.dart';
export 'src/jdpostct.dart';
export 'src/jdmerge.dart';
export 'src/jdphuff.dart'
    hide decodeMcuDcFirst, decodeMcuAcFirst, decodeMcuDcRefine, processRestart;
export 'src/jdlhuff.dart';
export 'src/jddiffct.dart'
    hide startInputPass, startOutputPass, processRestart, consumeData;
export 'src/jdtrans.dart';
export 'src/jdicc.dart';
export 'src/jquant1.dart';
export 'src/jquant2.dart';

// Transform support
export 'src/transupp.dart' hide jpegWriteMarker;

// TurboJPEG API
export 'src/turbojpeg.dart';
export 'src/tjutil.dart';
