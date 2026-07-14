// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// Buffered-image mode decode driver (jpegStartOutput/jpegFinishOutput).
// Pair with tool/cdec_buf.c (identical logic against the C library) for
// bit-exact cross-validation of every output pass.
//
// usage: dart run tool/dec_buf.dart in.jpg outprefix [options]
//   -inc          on-demand schedule: run each scan's output pass while its
//                 input is still being consumed (default: absorb the whole
//                 file first, then one output pass per scan)
//   -colors N     2-pass color quantization per output pass (FS dither)
//   -onepass      with -colors: 1-pass quantization (ordered dither)
//   -last         write only the final pass (outprefix.pnm), not per-scan
//
// Output files: <outprefix>_pNN.pnm per output pass (or <outprefix>.pnm
// with -last).
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final prefix = args[1];
  bool inc = false, onepass = false, lastOnly = false;
  int colors = 0;
  for (int i = 2; i < args.length; i++) {
    switch (args[i]) {
      case '-inc':
        inc = true;
        break;
      case '-colors':
        colors = int.parse(args[++i]);
        break;
      case '-onepass':
        onepass = true;
        break;
      case '-last':
        lastOnly = true;
        break;
      default:
        stderr.writeln('unknown option ${args[i]}');
        exit(2);
    }
  }

  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);

  cinfo.bufferedImage = true;
  if (colors > 0) {
    cinfo.quantizeColors = true;
    cinfo.desiredNumberOfColors = colors;
    if (onepass) {
      cinfo.twoPassQuantize = false;
      cinfo.ditherMode = JDitherMode.ordered;
      cinfo.enable1passQuant = true;
    } else {
      cinfo.twoPassQuantize = true;
      cinfo.enable2passQuant = true;
    }
  }

  jpegStartDecompress(cinfo);

  final w = cinfo.outputWidth, h = cinfo.outputHeight;
  final nc = cinfo.outputComponents;
  final maxval = (1 << cinfo.dataPrecision) - 1;
  final List<int> r = maxval > 255
      ? List<int>.filled(w * nc, 0)
      : Uint8List(w * nc);
  int pass = 0;

  // Match djpeg's PNM output: 2-byte big-endian samples when maxval > 255
  // (see tool/dec16.dart).
  void writeSamples(RandomAccessFile out, List<int> samples) {
    if (maxval > 255) {
      final buf = Uint8List(samples.length * 2);
      for (int i = 0; i < samples.length; i++) {
        buf[i * 2] = (samples[i] >> 8) & 0xFF;
        buf[i * 2 + 1] = samples[i] & 0xFF;
      }
      out.writeFromSync(buf);
    } else {
      out.writeFromSync(
        samples is Uint8List ? samples : Uint8List.fromList(samples),
      );
    }
  }

  void writePass(List<int> pixels, bool isLast) {
    pass++;
    if (lastOnly && !isLast) return;
    final path = lastOnly
        ? '$prefix.pnm'
        : '${prefix}_p${pass.toString().padLeft(2, '0')}.pnm';
    final out = File(path).openSync(mode: FileMode.write);
    if (cinfo.quantizeColors) {
      // Emit quantized output as PPM through the colormap, like djpeg does.
      out.writeStringSync('P6\n$w $h\n$maxval\n');
      final cmap = cinfo.colormap!;
      final ncomp = cinfo.outColorComponents;
      final line = List<int>.filled(w * 3, 0);
      for (int y = 0; y < h; y++) {
        for (int x = 0; x < w; x++) {
          final idx = pixels[y * w + x];
          if (ncomp == 3) {
            line[x * 3] = cmap[0][idx];
            line[x * 3 + 1] = cmap[1][idx];
            line[x * 3 + 2] = cmap[2][idx];
          } else {
            line[x * 3] = line[x * 3 + 1] = line[x * 3 + 2] = cmap[0][idx];
          }
        }
        writeSamples(out, line);
      }
    } else {
      out.writeStringSync(
        nc == 3 ? 'P6\n$w $h\n$maxval\n' : 'P5\n$w $h\n$maxval\n',
      );
      writeSamples(out, pixels);
    }
    out.closeSync();
  }

  List<int> readPass() {
    final List<int> pixels = maxval > 255
        ? List<int>.filled(w * h * nc, 0)
        : Uint8List(w * h * nc);
    int row = 0;
    while (cinfo.outputScanline < h) {
      final got = jpegReadScanlines(cinfo, [r], 1);
      if (got == 0) {
        stderr.writeln('unexpected suspension at row $row');
        exit(1);
      }
      pixels.setRange(row * w * nc, (row + 1) * w * nc, r);
      row++;
    }
    return pixels;
  }

  if (!inc) {
    // Absorb the entire file into the coefficient buffer first.
    while (jpegConsumeInput(cinfo) != jpegReachedEoi) {}
    final nscans = cinfo.inputScanNumber;
    for (int scan = 1; scan <= nscans; scan++) {
      jpegStartOutput(cinfo, scan);
      final pixels = readPass();
      jpegFinishOutput(cinfo);
      writePass(pixels, scan == nscans);
    }
  } else {
    // On-demand schedule: output pass runs while the scan's own input is
    // still being consumed (exercises interleaved consume/decompress).
    int scan = 1;
    for (;;) {
      jpegStartOutput(cinfo, scan);
      final pixels = readPass();
      jpegFinishOutput(cinfo);
      final done = jpegInputComplete(cinfo) && scan >= cinfo.inputScanNumber;
      writePass(pixels, done);
      if (done) break;
      scan++;
    }
  }

  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
  stderr.writeln('passes: $pass');
}
