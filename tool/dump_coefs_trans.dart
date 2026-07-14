// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// Dump DCT coefficients via jpegReadCoefficients (the transcoding path),
// in the same text format as dump_coefs.c / dump_coefs.dart.
import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;
import 'package:libjpeg_turbo_dart/src/jdtrans.dart';

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);

  final coefArrays = jpegReadCoefficients(cinfo);
  if (coefArrays == null) {
    stderr.writeln('jpegReadCoefficients suspended');
    exit(1);
  }

  final sb = StringBuffer();
  sb.writeln('NCOMP ${cinfo.numComponents}');
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final comp = cinfo.compInfo[ci];
    final wb = comp.widthInBlocks, hb = comp.heightInBlocks;
    sb.writeln('COMP $ci $wb $hb');
    for (int r0 = 0; r0 < hb; r0++) {
      final barr = cinfo.mem!.accessVirtBarray!(
        cinfo,
        coefArrays[ci]!,
        r0,
        1,
        false,
      );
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
  jpegFinishDecompress(cinfo);
}
