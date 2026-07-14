// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// CMYK / YCCK cross-validation driver, the Dart mirror of tool/ccmyk.c:
// given the same arguments both must produce byte-identical JPEGs (enc)
// and byte-identical raw dumps (dec).  The synthetic CMYK input is
// generated in code with the same integer LCG, because the stock cjpeg
// cannot read 4-component input files.
//
// usage:
//   dart run tool/cmyk.dart enc out.jpg <w> <h> <seed> <cmyk|ycck>
//        [quality N] [prog] [arith] [opt] [restart N] [precision N]
//   dart run tool/cmyk.dart dec in.jpg out.raw [scale N]   (N/8 scaling)
//   dart run tool/cmyk.dart decppm in.jpg out.ppm
//
// Raw dump format: "RAW <w> <h> <ncomp> <maxval>\n" followed by samples in
// scanline order, 2-byte big-endian when maxval > 255 else 1 byte.
// decppm mirrors djpeg's PNM output for CMYK/YCCK JPEGs (wrppm.c put_cmyk:
// each CMYK pixel converted to RGB with cmyk.h cmyk_to_rgb double math),
// so it is byte-comparable against `djpeg -outfile out.ppm in.jpg`.
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

List<int> genSamples(int w, int h, int ncomp, int maxval, int seed) {
  final out = List<int>.filled(w * h * ncomp, 0);
  int rng = seed;
  int i = 0;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      for (int c = 0; c < ncomp; c++) {
        rng = (rng * 1103515245 + 12345) & 0x7FFFFFFF;
        final v8 =
            ((x * 255) ~/ w + (y * 191) ~/ h + c * 37 + ((rng >> 16) & 0x1F)) &
            0xFF;
        out[i++] = maxval == 255 ? v8 : (v8 * maxval) ~/ 255;
      }
    }
  }
  return out;
}

int doEnc(List<String> args) {
  final outPath = args[0];
  final w = int.parse(args[1]), h = int.parse(args[2]);
  final seed = int.parse(args[3]);
  final ycck = args[4] == 'ycck';
  int quality = 75, restart = 0, precision = 8;
  bool progressive = false, arith = false, opt = false;
  for (int i = 5; i < args.length; i++) {
    switch (args[i]) {
      case 'quality':
        quality = int.parse(args[++i]);
        break;
      case 'prog':
        progressive = true;
        break;
      case 'arith':
        arith = true;
        break;
      case 'opt':
        opt = true;
        break;
      case 'restart':
        restart = int.parse(args[++i]);
        break;
      case 'precision':
        precision = int.parse(args[++i]);
        break;
      default:
        stderr.writeln('bad enc arg ${args[i]}');
        return 2;
    }
  }

  final samples = genSamples(w, h, 4, (1 << precision) - 1, seed);

  final cinfo = JpegCompress();
  cinfo.err = jpegStdError();
  jpegCreateCompress(cinfo);
  jpegMemDest(cinfo, 4 << 20);

  cinfo.imageWidth = w;
  cinfo.imageHeight = h;
  cinfo.inputComponents = 4;
  cinfo.inColorSpace = JColorSpace.cmyk;
  cinfo.dataPrecision = precision;
  jpegSetDefaults(cinfo);
  if (ycck) jpegSetColorspace(cinfo, JColorSpace.yCck);
  jpegSetQuality(cinfo, quality, false);
  if (progressive) jpegSimpleProgression(cinfo);
  if (arith) cinfo.arithCode = true;
  if (opt) cinfo.optimizeCoding = true;
  if (restart > 0) cinfo.restartInRows = restart;

  jpegStartCompress(cinfo, true);
  int row = 0;
  while (cinfo.nextScanline < cinfo.imageHeight) {
    final r = List<int>.generate(
      w * 4,
      (i) => samples[row * w * 4 + i],
      growable: false,
    );
    jpegWriteScanlines(cinfo, [r], 1);
    row++;
  }
  jpegFinishCompress(cinfo);
  final bytes = jpegMemDestGetBuffer(cinfo);
  File(outPath).writeAsBytesSync(bytes);
  jpegDestroyCompress(cinfo);
  stderr.writeln('wrote ${bytes.length} bytes');
  return 0;
}

int doDec(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final outPath = args[1];
  int scale = 0;
  for (int i = 2; i < args.length; i++) {
    switch (args[i]) {
      case 'scale':
        scale = int.parse(args[++i]);
        break;
      default:
        stderr.writeln('bad dec arg ${args[i]}');
        return 2;
    }
  }

  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);
  if (scale > 0) {
    cinfo.scaleNum = scale;
    cinfo.scaleDenom = 8;
  }
  jpegStartDecompress(cinfo);

  final w = cinfo.outputWidth, h = cinfo.outputHeight;
  final nc = cinfo.outputComponents;
  final maxval = (1 << cinfo.dataPrecision) - 1;
  final sink = File(outPath).openSync(mode: FileMode.write);
  sink.writeStringSync('RAW $w $h $nc $maxval\n');
  final row = List<int>.filled(w * nc, 0);
  final byteRow = Uint8List(w * nc * (maxval > 255 ? 2 : 1));
  while (cinfo.outputScanline < h) {
    jpegReadScanlines(cinfo, [row], 1);
    if (maxval > 255) {
      for (int i = 0; i < row.length; i++) {
        byteRow[i * 2] = (row[i] >> 8) & 0xFF;
        byteRow[i * 2 + 1] = row[i] & 0xFF;
      }
    } else {
      for (int i = 0; i < row.length; i++) {
        byteRow[i] = row[i];
      }
    }
    sink.writeFromSync(byteRow);
  }
  sink.closeSync();
  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
  stderr.writeln('decoded: ${w}x$h comps=$nc maxval=$maxval');
  return 0;
}

int doDecPpm(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final outPath = args[1];

  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);
  jpegStartDecompress(cinfo);

  final w = cinfo.outputWidth, h = cinfo.outputHeight;
  final nc = cinfo.outputComponents;
  if (nc != 4) {
    stderr.writeln('decppm expects a 4-component (CMYK/YCCK) JPEG');
    return 2;
  }
  final maxval = (1 << cinfo.dataPrecision) - 1;
  final maxvalD = maxval.toDouble();
  final sink = File(outPath).openSync(mode: FileMode.write);
  sink.writeStringSync('P6\n$w $h\n$maxval\n');
  final row = List<int>.filled(w * 4, 0);
  final byteRow = Uint8List(w * 3 * (maxval > 255 ? 2 : 1));
  while (cinfo.outputScanline < h) {
    jpegReadScanlines(cinfo, [row], 1);
    int op = 0;
    for (int i = 0; i < w; i++) {
      // cmyk.h cmyk_to_rgb: r = (double)c * (double)k / maxval + 0.5,
      // truncated (as djpeg's put_cmyk does per pixel).
      final int k = row[i * 4 + 3];
      final int r = (row[i * 4] * k / maxvalD + 0.5).toInt();
      final int g = (row[i * 4 + 1] * k / maxvalD + 0.5).toInt();
      final int b = (row[i * 4 + 2] * k / maxvalD + 0.5).toInt();
      if (maxval > 255) {
        byteRow[op++] = (r >> 8) & 0xFF;
        byteRow[op++] = r & 0xFF;
        byteRow[op++] = (g >> 8) & 0xFF;
        byteRow[op++] = g & 0xFF;
        byteRow[op++] = (b >> 8) & 0xFF;
        byteRow[op++] = b & 0xFF;
      } else {
        byteRow[op++] = r;
        byteRow[op++] = g;
        byteRow[op++] = b;
      }
    }
    sink.writeFromSync(byteRow);
  }
  sink.closeSync();
  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
  stderr.writeln('decoded: ${w}x$h cmyk->rgb maxval=$maxval');
  return 0;
}

void main(List<String> args) {
  if (args.length >= 2 && args[0] == 'enc') {
    exitCode = doEnc(args.sublist(1));
  } else if (args.length >= 2 && args[0] == 'dec') {
    exitCode = doDec(args.sublist(1));
  } else if (args.length >= 2 && args[0] == 'decppm') {
    exitCode = doDecPpm(args.sublist(1));
  } else {
    stderr.writeln('usage: cmyk.dart enc|dec|decppm ...');
    exitCode = 2;
  }
}
