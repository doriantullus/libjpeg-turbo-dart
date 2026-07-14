// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// Batch decode driver for the verification battery.
//
// usage: dart run tool/dec_all.dart manifest.txt
// manifest line: <outfile> <mode> <infile>
//   modes: plain | ns (no fancy upsampling) | s<N> (scale N/8)
// Writes maxval-aware PNM (djpeg-compatible).  On a decode error the rows
// completed so far are still written, matching djpeg's partial output.
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  final lines = File(args[0]).readAsLinesSync();
  int ok = 0, failed = 0, caseIdx = 0;
  for (final line in lines) {
    if (line.trim().isEmpty || line.startsWith('#')) continue;
    // Alternate the user row-buffer type so both the Uint8List fast paths
    // and the generic List<int> paths in the converters get exercised.
    final useU8 = (caseIdx++ % 2) == 0;
    final parts = line.split(RegExp(r'\s+'));
    final outPath = parts[0], mode = parts[1], inPath = parts[2];
    final jpeg = File(inPath).readAsBytesSync();
    final cinfo = JpegDecompress();
    cinfo.err = jpegStdError();
    jpegCreateDecompress(cinfo, jpegLibVersion, 0);
    jpegMemSrc(cinfo, jpeg);
    final rows = <List<int>>[];
    int w = 0, h = 0, nc = 0, maxval = 255;
    try {
      jpegReadHeader(cinfo, true);
      if (mode == 'ns') cinfo.doFancyUpsampling = false;
      if (mode.startsWith('s') && mode != 'ns') {
        cinfo.scaleNum = int.parse(mode.substring(1));
        cinfo.scaleDenom = 8;
      }
      jpegStartDecompress(cinfo);
      w = cinfo.outputWidth;
      h = cinfo.outputHeight;
      nc = cinfo.outputComponents;
      maxval = (1 << cinfo.dataPrecision) - 1;
      while (cinfo.outputScanline < h) {
        final List<int> r = (useU8 && maxval <= 255)
            ? Uint8List(w * nc)
            : List<int>.filled(w * nc, 0);
        if (jpegReadScanlines(cinfo, [r], 1) == 0) break;
        rows.add(r);
      }
      jpegFinishDecompress(cinfo);
      jpegDestroyDecompress(cinfo);
      ok++;
    } on JpegError catch (e) {
      stderr.writeln(
        '$outPath: JpegError ${e.message} after ${rows.length} rows',
      );
      failed++;
    }
    if (w == 0) {
      // Header never parsed; write an empty file so cmp shows a clear diff.
      File(outPath).writeAsBytesSync(const []);
      continue;
    }
    final out = File(outPath).openSync(mode: FileMode.write);
    out.writeStringSync(
      nc == 3 ? 'P6\n$w $h\n$maxval\n' : 'P5\n$w $h\n$maxval\n',
    );
    if (maxval > 255) {
      final buf = Uint8List(w * nc * 2);
      for (final r in rows) {
        for (int i = 0; i < w * nc; i++) {
          buf[i * 2] = (r[i] >> 8) & 0xFF;
          buf[i * 2 + 1] = r[i] & 0xFF;
        }
        out.writeFromSync(buf);
      }
    } else {
      final buf = Uint8List(w * nc);
      for (final r in rows) {
        for (int i = 0; i < w * nc; i++) {
          buf[i] = r[i];
        }
        out.writeFromSync(buf);
      }
    }
    out.closeSync();
  }
  stderr.writeln('decoded $ok, errors $failed');
}
