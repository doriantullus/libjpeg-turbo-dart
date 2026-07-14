// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  for (int it = 0; it < 4; it++) {
    final sw = Stopwatch()..start();
    final cinfo = JpegDecompress();
    cinfo.err = jpegStdError();
    jpegCreateDecompress(cinfo, jpegLibVersion, 0);
    jpegMemSrc(cinfo, jpeg);
    jpegReadHeader(cinfo, true);
    jpegStartDecompress(cinfo);
    final tEntropy = sw.elapsedMicroseconds;
    final w = cinfo.outputWidth,
        h = cinfo.outputHeight,
        nc = cinfo.outputComponents;
    final row = List<int>.filled(w * nc, 0);
    while (cinfo.outputScanline < h) {
      jpegReadScanlines(cinfo, [row], 1);
    }
    final tOut = sw.elapsedMicroseconds - tEntropy;
    jpegFinishDecompress(cinfo);
    jpegDestroyDecompress(cinfo);
    print(
      'entropy+preload: ${(tEntropy / 1000).toStringAsFixed(1)} ms, output pass: ${(tOut / 1000).toStringAsFixed(1)} ms',
    );
  }
}
