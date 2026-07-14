// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// Decode a JPEG with the Dart port and dump the whole-image DCT coefficient
// buffer in the same text format as dump_coefs.c. Also writes a PPM/PGM.
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;
import 'package:libjpeg_turbo_dart/src/jdcoefct.dart'
    hide startInputPass, startOutputPass;

void main(List<String> args) {
  if (args.length < 2) {
    stderr.writeln('usage: dart dump_coefs.dart in.jpg out.txt [out.ppm]');
    exit(1);
  }
  final jpeg = File(args[0]).readAsBytesSync();

  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);
  cinfo.dctMethod = JDctMethod.islow;

  if (!jpegStartDecompress(cinfo)) {
    stderr.writeln('StartDecompress failed');
    exit(1);
  }
  final w = cinfo.outputWidth, h = cinfo.outputHeight;
  final nc = cinfo.outputComponents;
  stderr.writeln(
    'decoded header: ${w}x$h comps=$nc progressive=${cinfo.progressiveMode}',
  );

  final pixels = Uint8List(w * h * nc);
  int row = 0;
  while (cinfo.outputScanline < h) {
    final r = List<int>.filled(w * nc, 0);
    jpegReadScanlines(cinfo, [r], 1);
    for (int i = 0; i < w * nc; i++) {
      pixels[row * w * nc + i] = r[i];
    }
    row++;
  }

  // Dump coefficients BEFORE finish (virtual arrays live until destroy).
  // (Lossless images have no DCT coefficient buffer.)
  final coef = cinfo.coef is MyCoefController
      ? cinfo.coef as MyCoefController
      : null;
  final sb = StringBuffer();
  sb.writeln('NCOMP ${cinfo.numComponents}');
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final comp = cinfo.compInfo[ci];
    final wb = comp.widthInBlocks, hb = comp.heightInBlocks;
    sb.writeln('COMP $ci $wb $hb');
    final whole = coef?.wholeImage[ci];
    if (whole == null) {
      stderr.writeln('component $ci has no whole-image buffer (single-pass?)');
      continue;
    }
    for (int r0 = 0; r0 < hb; r0++) {
      final barr = cinfo.mem!.accessVirtBarray!(cinfo, whole, r0, 1, false);
      for (int col = 0; col < wb; col++) {
        sb.write('$r0 $col:');
        final blk = barr[0][col];
        for (int k = 0; k < 64; k++) {
          sb.write(' ${blk[k]}');
        }
        sb.writeln();
      }
    }
  }
  File(args[1]).writeAsStringSync(sb.toString());

  if (args.length >= 3) {
    final out = File(args[2]).openSync(mode: FileMode.write);
    if (nc == 3) {
      out.writeStringSync('P6\n$w $h\n255\n');
    } else {
      out.writeStringSync('P5\n$w $h\n255\n');
    }
    out.writeFromSync(pixels);
    out.closeSync();
  }

  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
}
