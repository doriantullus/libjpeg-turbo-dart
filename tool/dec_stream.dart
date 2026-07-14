// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// Streaming (suspending-source) decode driver.  Feeds the JPEG data to the
// decompressor in chunks through jpegStreamSrc, exercising the suspension
// plumbing at every level (marker reading, entropy decoding, restarts,
// multi-scan absorption).  Output must be byte-identical to the mem-src
// decode of the same bytes.
//
// usage: dart run tool/dec_stream.dart in.jpg out [options]
//   -chunk N     feed N bytes per suspension (default 4096)
//   -limit B     feed only the first B bytes, then signal end-of-stream
//                (truncated-stream best-effort decode)
//   -bufimage    buffered-image mode: absorb all scans (suspending), then
//                one output pass per scan -> out_pNN.pnm
//   -bufinc      buffered-image mode, incremental: output pass per scan
//                interleaved with (suspending) input consumption
// Plain mode writes a single PNM to `out`.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  exitCode = runMain(args);
}

/// Body of [main]; returns the exit code instead of calling exit() so the
/// battery test can invoke it in-process (3 = JpegError, e.g. the expected
/// jerrCantSuspend for arithmetic streams).
int runMain(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final out = args[1];
  int chunk = 4096;
  int limit = jpeg.length;
  bool bufimage = false, bufinc = false;
  for (int i = 2; i < args.length; i++) {
    switch (args[i]) {
      case '-chunk':
        chunk = int.parse(args[++i]);
        break;
      case '-limit':
        limit = min(int.parse(args[++i]), jpeg.length);
        break;
      case '-bufimage':
        bufimage = true;
        break;
      case '-bufinc':
        bufinc = true;
        break;
      default:
        stderr.writeln('unknown option ${args[i]}');
        return 2;
    }
  }

  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  final stream = jpegStreamSrc(cinfo);

  int pos = 0;
  int feeds = 0;
  void feed() {
    if (pos < limit) {
      final n = min(chunk, limit - pos);
      stream.addBytes(Uint8List.sublistView(jpeg, pos, pos + n));
      pos += n;
      feeds++;
    } else {
      stream.end();
    }
  }

  try {
    while (jpegReadHeader(cinfo, true) == jpegSuspended) {
      feed();
    }
    if (bufimage || bufinc) {
      cinfo.bufferedImage = true;
    }
    while (!jpegStartDecompress(cinfo)) {
      feed();
    }

    final w = cinfo.outputWidth, h = cinfo.outputHeight;
    final nc = cinfo.outputComponents;
    final maxval = (1 << cinfo.dataPrecision) - 1;
    final List<int> r = maxval > 255
        ? List<int>.filled(w * nc, 0)
        : Uint8List(w * nc);

    List<int> readPass() {
      final pixels = maxval > 255
          ? List<int>.filled(w * h * nc, 0)
          : Uint8List(w * h * nc) as List<int>;
      int row = 0;
      while (cinfo.outputScanline < h) {
        final got = jpegReadScanlines(cinfo, [r], 1);
        if (got == 0) {
          feed();
          continue;
        }
        pixels.setRange(row * w * nc, (row + 1) * w * nc, r);
        row++;
      }
      return pixels;
    } // readPass

    void writePnm(String path, List<int> pixels) {
      // Match djpeg's PNM output, including 2-byte big-endian samples for
      // >8-bit data precision (see tool/dec16.dart).
      final f = File(path).openSync(mode: FileMode.write);
      f.writeStringSync(
        nc == 3 ? 'P6\n$w $h\n$maxval\n' : 'P5\n$w $h\n$maxval\n',
      );
      if (maxval > 255) {
        final buf = Uint8List(pixels.length * 2);
        for (int i = 0; i < pixels.length; i++) {
          buf[i * 2] = (pixels[i] >> 8) & 0xFF;
          buf[i * 2 + 1] = pixels[i] & 0xFF;
        }
        f.writeFromSync(buf);
      } else {
        f.writeFromSync(pixels as Uint8List);
      }
      f.closeSync();
    }

    if (!bufimage && !bufinc) {
      final pixels = readPass();
      while (!jpegFinishDecompress(cinfo)) {
        feed();
      }
      writePnm(out, pixels);
    } else if (bufimage) {
      // Absorb the whole stream into the coefficient buffer, suspending
      // for input as needed, then run one output pass per scan.
      for (;;) {
        final ret = jpegConsumeInput(cinfo);
        if (ret == jpegReachedEoi) break;
        if (ret == jpegSuspended) feed();
      }
      final nscans = cinfo.inputScanNumber;
      for (int scan = 1; scan <= nscans; scan++) {
        while (!jpegStartOutput(cinfo, scan)) {
          feed();
        }
        final pixels = readPass();
        while (!jpegFinishOutput(cinfo)) {
          feed();
        }
        writePnm('${out}_p${scan.toString().padLeft(2, '0')}.pnm', pixels);
      }
      while (!jpegFinishDecompress(cinfo)) {
        feed();
      }
    } else {
      // Incremental: decompress each scan while its input is still
      // arriving (suspension inside the output pass).
      int scan = 1;
      for (;;) {
        while (!jpegStartOutput(cinfo, scan)) {
          feed();
        }
        final pixels = readPass();
        while (!jpegFinishOutput(cinfo)) {
          feed();
        }
        writePnm('${out}_p${scan.toString().padLeft(2, '0')}.pnm', pixels);
        if (jpegInputComplete(cinfo) && scan >= cinfo.inputScanNumber) {
          break;
        }
        scan++;
      }
      while (!jpegFinishDecompress(cinfo)) {
        feed();
      }
    }
    jpegDestroyDecompress(cinfo);
    stderr.writeln('feeds: $feeds');
  } on JpegError catch (e) {
    stderr.writeln('JpegError: ${e.message}');
    return 3;
  }
  return 0;
}
