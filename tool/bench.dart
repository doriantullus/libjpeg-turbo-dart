// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// Decode/encode benchmark.
// usage: bench <file.jpg> <file.ppm> [iters]
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

int decodeOnce(Uint8List jpeg, bool u8Rows) {
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);
  jpegStartDecompress(cinfo);
  final w = cinfo.outputWidth,
      h = cinfo.outputHeight,
      nc = cinfo.outputComponents;
  final List<int> row = u8Rows
      ? Uint8List(w * nc)
      : List<int>.filled(w * nc, 0);
  int checksum = 0;
  while (cinfo.outputScanline < h) {
    jpegReadScanlines(cinfo, [row], 1);
    checksum = (checksum + row[0] + row[w * nc - 1]) & 0xFFFFFF;
  }
  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
  return checksum;
}

int encodeOnce(int w, int h, List<int> samples) {
  final cinfo = JpegCompress();
  cinfo.err = jpegStdError();
  jpegCreateCompress(cinfo);
  jpegMemDest(cinfo, 4 << 20);
  cinfo.imageWidth = w;
  cinfo.imageHeight = h;
  cinfo.inputComponents = 3;
  cinfo.inColorSpace = JColorSpace.rgb;
  jpegSetDefaults(cinfo);
  jpegSetQuality(cinfo, 85, false);
  jpegStartCompress(cinfo, true);
  final row = List<int>.filled(w * 3, 0);
  int r = 0;
  while (cinfo.nextScanline < cinfo.imageHeight) {
    for (int i = 0; i < w * 3; i++) {
      row[i] = samples[r * w * 3 + i];
    }
    jpegWriteScanlines(cinfo, [row], 1);
    r++;
  }
  jpegFinishCompress(cinfo);
  final n = jpegMemDestGetBuffer(cinfo).length;
  jpegDestroyCompress(cinfo);
  return n;
}

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final ppm = File(args[1]).readAsBytesSync();
  final iters = args.length > 2 ? int.parse(args[2]) : 5;

  // parse ppm
  final parts = String.fromCharCodes(ppm.sublist(0, 32)).split(RegExp(r'\s+'));
  final w = int.parse(parts[1]), h = int.parse(parts[2]);
  int hdr = 0, fields = 0;
  while (fields < 4) {
    if (ppm[hdr] == 0x20 || ppm[hdr] == 0x0A || ppm[hdr] == 0x09) fields++;
    hdr++;
  }
  final samples = ppm.sublist(hdr);

  final u8Rows = args.length > 3 && args[3] == 'u8';
  decodeOnce(jpeg, u8Rows); // warmup
  var sw = Stopwatch()..start();
  int cs = 0;
  for (int i = 0; i < iters; i++) {
    cs = decodeOnce(jpeg, u8Rows);
  }
  sw.stop();
  final tag = u8Rows ? ' [u8 rows]' : '';
  print(
    'decode$tag: ${(sw.elapsedMilliseconds / iters).toStringAsFixed(1)} ms/iter (checksum $cs)',
  );

  encodeOnce(w, h, samples); // warmup
  sw = Stopwatch()..start();
  int n = 0;
  for (int i = 0; i < iters; i++) {
    n = encodeOnce(w, h, samples);
  }
  sw.stop();
  print(
    'encode: ${(sw.elapsedMilliseconds / iters).toStringAsFixed(1)} ms/iter ($n bytes)',
  );
}
