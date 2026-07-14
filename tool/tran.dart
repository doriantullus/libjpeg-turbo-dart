// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// jpegtran-equivalent driver for cross-validation.
//
// usage: dart run tool/tran.dart in.jpg out.jpg [options]
//   -flip horizontal|vertical
//   -rotate 90|180|270
//   -transpose | -transverse
//   -crop WxH+X+Y
//   -wipe WxH+X+Y
//   -drop +X+Y file.jpg
//   -grayscale
//   -trim | -perfect
//   -optimize
//   -progressive
//   -arithmetic
//   -restart N|NB
//   -copy none|comments|all|icc
//   -icc FILE
import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;
import 'package:libjpeg_turbo_dart/src/jctrans.dart'
    show jpegWriteCoefficients, jpegCopyCriticalParameters;

void main(List<String> args) {
  final inPath = args[0], outPath = args[1];
  final info = JpegTransformInfo();
  var copyOption = jcopyoptDefault;
  String? dropFilename;
  String? iccFilename;
  bool progressive = false, optimize = false, arithmetic = false;
  int restart = 0;
  bool restartInBlocks = false;

  for (int i = 2; i < args.length; i++) {
    switch (args[i]) {
      case '-flip':
        info.transform = args[++i] == 'horizontal'
            ? JXformCode.flipH
            : JXformCode.flipV;
        break;
      case '-rotate':
        final deg = args[++i];
        info.transform = deg == '90'
            ? JXformCode.rot90
            : deg == '180'
            ? JXformCode.rot180
            : JXformCode.rot270;
        break;
      case '-transpose':
        info.transform = JXformCode.transpose;
        break;
      case '-transverse':
        info.transform = JXformCode.transverse;
        break;
      case '-crop':
        if (!jtransformParseCropSpec(info, args[++i])) {
          stderr.writeln('bad crop spec');
          exit(2);
        }
        info.crop = true;
        break;
      case '-wipe':
        if (!jtransformParseCropSpec(info, args[++i])) {
          stderr.writeln('bad wipe spec');
          exit(2);
        }
        info.transform = JXformCode.wipe;
        break;
      case '-roll':
        if (!jtransformParseCropSpec(info, args[++i]) ||
            info.cropWidthSet != JCropCode.unset ||
            info.cropHeightSet != JCropCode.unset) {
          stderr.writeln('bad roll spec');
          exit(2);
        }
        info.transform = JXformCode.roll;
        break;
      case '-drop':
        if (!jtransformParseCropSpec(info, args[++i]) ||
            info.cropWidthSet != JCropCode.unset ||
            info.cropHeightSet != JCropCode.unset) {
          stderr.writeln('bad drop spec');
          exit(2);
        }
        dropFilename = args[++i];
        info.transform = JXformCode.drop;
        break;
      case '-grayscale':
        info.forceGrayscale = true;
        break;
      case '-trim':
        info.trim = true;
        break;
      case '-perfect':
        info.perfect = true;
        break;
      case '-optimize':
        optimize = true;
        break;
      case '-progressive':
        progressive = true;
        break;
      case '-arithmetic':
        arithmetic = true;
        break;
      case '-restart':
        var v = args[++i];
        if (v.endsWith('B') || v.endsWith('b')) {
          restartInBlocks = true;
          v = v.substring(0, v.length - 1);
        }
        restart = int.parse(v);
        break;
      case '-icc':
        iccFilename = args[++i];
        break;
      case '-copy':
        switch (args[++i]) {
          case 'none':
            copyOption = JCopyOption.none;
            break;
          case 'comments':
            copyOption = JCopyOption.comments;
            break;
          case 'all':
            copyOption = JCopyOption.all;
            break;
          case 'icc':
            copyOption = JCopyOption.icc;
            break;
        }
        break;
      default:
        stderr.writeln('unknown option ${args[i]}');
        exit(2);
    }
  }

  final jpeg = File(inPath).readAsBytesSync();

  List<int>? iccProfile;
  if (iccFilename != null) {
    iccProfile = File(iccFilename).readAsBytesSync();
    // Embedding a new profile supersedes any existing one (as in jpegtran).
    if (copyOption == JCopyOption.all) {
      copyOption = JCopyOption.allExceptIcc;
    }
    if (copyOption == JCopyOption.icc) {
      copyOption = JCopyOption.none;
    }
  }

  final srcinfo = JpegDecompress();
  srcinfo.err = jpegStdError();
  jpegCreateDecompress(srcinfo, jpegLibVersion, 0);

  final dstinfo = JpegCompress();
  dstinfo.err = jpegStdError();
  jpegCreateCompress(dstinfo);

  jpegMemSrc(srcinfo, jpeg);

  // Enable saving of extra markers that we want to copy
  jcopyMarkersSetup(srcinfo, copyOption);

  jpegReadHeader(srcinfo, true);

  // Set up the drop source, if any (mirrors jpegtran.c).
  JpegDecompress? dropinfo;
  if (dropFilename != null) {
    dropinfo = JpegDecompress();
    dropinfo.err = jpegStdError();
    jpegCreateDecompress(dropinfo, jpegLibVersion, 0);
    jpegMemSrc(dropinfo, File(dropFilename).readAsBytesSync());
    jpegReadHeader(dropinfo, true);
    info.cropWidth = dropinfo.imageWidth;
    info.cropWidthSet = JCropCode.pos;
    info.cropHeight = dropinfo.imageHeight;
    info.cropHeightSet = JCropCode.pos;
    info.dropPtr = dropinfo;
  }

  // Any space needed by a transform option must be requested before
  // jpegReadCoefficients so that memory allocation will be done right.
  if (!jtransformRequestWorkspace(srcinfo, info)) {
    stderr.writeln('transformation is not perfect');
    exit(2);
  }

  if (dropinfo != null) {
    info.dropCoefArrays = jpegReadCoefficients(
      dropinfo,
    )!.cast<JvirtBarrayPtr>();
  }

  // Read source file as DCT coefficients
  final srcCoefArrays = jpegReadCoefficients(srcinfo)!;

  // Initialize destination compression parameters from source values
  jpegCopyCriticalParameters(srcinfo, dstinfo);

  // Adjust destination parameters if required by transform options;
  // also find out which set of coefficient arrays will hold the output.
  final dstCoefArrays = jtransformAdjustParameters(
    srcinfo,
    dstinfo,
    srcCoefArrays.cast<JvirtBarrayPtr>(),
    info,
  );

  if (progressive) jpegSimpleProgression(dstinfo);
  if (arithmetic) dstinfo.arithCode = true;
  if (optimize) dstinfo.optimizeCoding = true;
  if (restart > 0) {
    if (restartInBlocks) {
      dstinfo.restartInterval = restart;
    } else {
      dstinfo.restartInRows = restart;
    }
  }

  // Specify data destination for compression
  jpegMemDest(dstinfo, 4 << 20);

  // Start compressor (note no image data is actually written here)
  jpegWriteCoefficients(dstinfo, dstCoefArrays);

  // Copy to the output file any extra markers that we want to preserve
  jcopyMarkersExecute(srcinfo, dstinfo, copyOption);

  if (iccProfile != null) {
    jpegWriteIccProfile(dstinfo, iccProfile, iccProfile.length);
  }

  // Execute image transformation, if any
  jtransformExecuteTransform(
    srcinfo,
    dstinfo,
    srcCoefArrays.cast<JvirtBarrayPtr>(),
    info,
  );

  // Finish compression and release memory
  jpegFinishCompress(dstinfo);
  final bytes = jpegMemDestGetBuffer(dstinfo);
  File(outPath).writeAsBytesSync(bytes);
  jpegFinishDecompress(srcinfo);
  if (dropinfo != null) {
    jpegFinishDecompress(dropinfo);
    jpegDestroyDecompress(dropinfo);
  }
  jpegDestroyCompress(dstinfo);
  jpegDestroyDecompress(srcinfo);
  stderr.writeln('wrote ${bytes.length} bytes');
}
