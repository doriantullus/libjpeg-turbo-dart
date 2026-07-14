// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);
  jpegStartDecompress(cinfo);
  while (cinfo.outputScanline < cinfo.outputHeight) {
    final r = List<int>.filled(cinfo.outputWidth * cinfo.outputComponents, 0);
    jpegReadScanlines(cinfo, [r], 1);
  }
  print(
    'lastGoodImcuRow=${cinfo.master!.lastGoodImcuRow} totalImcuRows=${cinfo.totalImcuRows} inputScan=${cinfo.inputScanNumber} outputScan=${cinfo.outputScanNumber}',
  );
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    print('  cur ci=$ci: ${cinfo.coefBits![ci].sublist(0, 10)}');
    print(
      '  prev ci=$ci: ${cinfo.coefBits![ci + cinfo.numComponents].sublist(0, 10)}',
    );
  }
  jpegFinishDecompress(cinfo);
}
