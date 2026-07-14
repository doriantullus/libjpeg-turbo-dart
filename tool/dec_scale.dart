// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final num = int.parse(args[2]), den = int.parse(args[3]);
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);
  cinfo.scaleNum = num;
  cinfo.scaleDenom = den;
  if (!jpegStartDecompress(cinfo)) {
    stderr.writeln('start failed');
    exit(1);
  }
  final w = cinfo.outputWidth,
      h = cinfo.outputHeight,
      nc = cinfo.outputComponents;
  stderr.writeln('scaled output: ${w}x$h comps=$nc');
  final maxval = (1 << cinfo.dataPrecision) - 1;
  final pixels = List<int>.filled(w * h * nc, 0);
  int row = 0;
  while (cinfo.outputScanline < h) {
    final r = List<int>.filled(w * nc, 0);
    jpegReadScanlines(cinfo, [r], 1);
    for (int i = 0; i < w * nc; i++) {
      pixels[row * w * nc + i] = r[i];
    }
    row++;
  }
  final out = File(args[1]).openSync(mode: FileMode.write);
  // Match djpeg's PNM output: 2-byte big-endian samples when maxval > 255
  // (see tool/dec16.dart).
  out.writeStringSync(
    nc == 3 ? 'P6\n$w $h\n$maxval\n' : 'P5\n$w $h\n$maxval\n',
  );
  if (maxval > 255) {
    final buf = Uint8List(pixels.length * 2);
    for (int i = 0; i < pixels.length; i++) {
      buf[i * 2] = (pixels[i] >> 8) & 0xFF;
      buf[i * 2 + 1] = pixels[i] & 0xFF;
    }
    out.writeFromSync(buf);
  } else {
    out.writeFromSync(Uint8List.fromList(pixels));
  }
  out.closeSync();
  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
}
