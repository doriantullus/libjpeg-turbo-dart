// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE.md files.

// Decode a JPEG with color quantization and write a PPM/PGM expanded
// through the colormap, matching djpeg's quantized output.
// usage: dart run tool/dec_quant.dart in.jpg out.ppm colors [onepass] [dither]
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final colors = int.parse(args[2]);
  final onepass = args.contains('onepass');
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);

  cinfo.quantizeColors = true;
  cinfo.desiredNumberOfColors = colors;
  if (onepass) cinfo.twoPassQuantize = false;
  if (args.contains('none')) cinfo.ditherMode = JDitherMode.none;
  if (args.contains('ordered')) cinfo.ditherMode = JDitherMode.ordered;

  if (!jpegStartDecompress(cinfo)) {
    stderr.writeln('start failed');
    exit(1);
  }
  final w = cinfo.outputWidth, h = cinfo.outputHeight;
  stderr.writeln(
      'quantized: ${w}x$h outputComponents=${cinfo.outputComponents} actualColors=${cinfo.actualNumberOfColors}');
  final ncomp = cinfo.outColorComponents; // colormap rows
  final pixels = Uint8List(w * h * ncomp);
  int row = 0;
  while (cinfo.outputScanline < h) {
    final r = List<int>.filled(w, 0);
    jpegReadScanlines(cinfo, [r], 1);
    final cmap = cinfo.colormap!;
    for (int i = 0; i < w; i++) {
      for (int c = 0; c < ncomp; c++) {
        pixels[(row * w + i) * ncomp + c] = cmap[c][r[i]];
      }
    }
    row++;
  }
  final out = File(args[1]).openSync(mode: FileMode.write);
  out.writeStringSync(ncomp == 3 ? 'P6\n$w $h\n255\n' : 'P5\n$w $h\n255\n');
  out.writeFromSync(pixels);
  out.closeSync();
  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
}