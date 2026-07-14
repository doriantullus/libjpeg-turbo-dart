// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// Decode a (possibly >8-bit) JPEG and write a PPM/PGM with the appropriate
// maxval, matching djpeg's output format for 12/16-bit data.
//
// usage: dart run tool/dec16.dart in.jpg out.pnm [-precision N]
//   -precision N   force cinfo.dataPrecision after jpegReadHeader, as
//                  djpeg -precision does (N=12 on an 8-bit lossy JPEG
//                  exercises the shadow-recovery x16 IDCT scaling path).
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  final positional = <String>[];
  int forcedPrecision = 0;
  for (int i = 0; i < args.length; i++) {
    if (args[i] == '-precision') {
      forcedPrecision = int.parse(args[++i]);
    } else {
      positional.add(args[i]);
    }
  }
  final jpeg = File(positional[0]).readAsBytesSync();
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);
  // djpeg.c re-parses options after jpeg_read_header and may override the
  // data precision (only 12 is accepted by djpeg -precision).
  if (forcedPrecision != 0) cinfo.dataPrecision = forcedPrecision;
  if (!jpegStartDecompress(cinfo)) {
    stderr.writeln('start failed');
    exit(1);
  }
  final w = cinfo.outputWidth, h = cinfo.outputHeight;
  final nc = cinfo.outputComponents;
  final prec = cinfo.dataPrecision;
  final maxval = (1 << prec) - 1;
  stderr.writeln('decoded: ${w}x$h comps=$nc precision=$prec');
  final rows = <List<int>>[];
  while (cinfo.outputScanline < h) {
    final r = List<int>.filled(w * nc, 0);
    jpegReadScanlines(cinfo, [r], 1);
    rows.add(r);
  }
  final out = File(positional[1]).openSync(mode: FileMode.write);
  out.writeStringSync(
    nc == 3 ? 'P6\n$w $h\n$maxval\n' : 'P5\n$w $h\n$maxval\n',
  );
  if (maxval > 255) {
    final buf = Uint8List(w * nc * 2);
    for (final r in rows) {
      for (int i = 0; i < w * nc; i++) {
        buf[i * 2] = (r[i] >> 8) & 0xFF; // big-endian per PNM spec
        buf[i * 2 + 1] = r[i] & 0xFF;
      }
      out.writeFromSync(buf);
    }
  } else {
    for (final r in rows) {
      out.writeFromSync(Uint8List.fromList(r));
    }
  }
  out.closeSync();
  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
}
