// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void run(List<int> jpeg, bool fancy, bool gray) {
  final sw = Stopwatch()..start();
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg is dynamic ? jpeg as dynamic : jpeg);
  jpegReadHeader(cinfo, true);
  cinfo.doFancyUpsampling = fancy;
  if (gray) cinfo.outColorSpace = JColorSpace.grayscale;
  jpegStartDecompress(cinfo);
  final t0 = sw.elapsedMicroseconds;
  final w = cinfo.outputWidth,
      h = cinfo.outputHeight,
      nc = cinfo.outputComponents;
  final row = List<int>.filled(w * nc, 0);
  while (cinfo.outputScanline < h) {
    jpegReadScanlines(cinfo, [row], 1);
  }
  final t1 = sw.elapsedMicroseconds;
  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
  print(
    'fancy=$fancy gray=$gray: entropy ${(t0 / 1000).toStringAsFixed(1)} output ${((t1 - t0) / 1000).toStringAsFixed(1)} ms',
  );
}

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  for (int i = 0; i < 3; i++) {
    run(jpeg, true, false);
    run(jpeg, false, false);
    run(jpeg, true, true);
  }
}
