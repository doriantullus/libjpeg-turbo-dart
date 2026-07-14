// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// Decode a JPEG with color quantization and write a PPM/PGM expanded
// through the colormap, matching djpeg's quantized output.
// usage: dart run tool/dec_quant.dart in.jpg out.ppm colors [onepass] [dither]
//    or: dart run tool/dec_quant.dart in.jpg out.ppm map <file.ppm> [dither]
// The map form mirrors djpeg -map: the PPM's unique pixel values become an
// external colormap (quantization via the 2-pass quantizer's mapping pass).
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

// ============================================================
// External colormap reading (ports djpeg's rdcolmap.c, PPM part)
// ============================================================

class _MapReader {
  _MapReader(this.bytes);
  final Uint8List bytes;
  int pos = 0;

  int getc() => pos < bytes.length ? bytes[pos++] : -1;

  /// Read next char, skipping over any comments.
  int pbmGetc() {
    int ch = getc();
    if (ch == 0x23 /* # */ ) {
      do {
        ch = getc();
      } while (ch != 0x0A && ch != -1);
    }
    return ch;
  }

  /// Read an unsigned decimal integer, swallowing one trailing character.
  int readPbmInteger(int maxval) {
    int ch;
    do {
      ch = pbmGetc();
      if (ch == -1) throw const FormatException('bad colormap file');
    } while (ch == 0x20 || ch == 0x09 || ch == 0x0A || ch == 0x0D);
    if (ch < 0x30 || ch > 0x39) {
      throw const FormatException('bad colormap file');
    }
    int val = ch - 0x30;
    while ((ch = pbmGetc()) >= 0x30 && ch <= 0x39) {
      val = val * 10 + (ch - 0x30);
      if (val > maxval) throw const FormatException('value out of range');
    }
    return val;
  }
}

void _addMapEntry(JpegDecompress cinfo, int r, int g, int b) {
  final cmap = cinfo.colormap!;
  final ncolors = cinfo.actualNumberOfColors;
  // Check for duplicate color.
  for (int i = 0; i < ncolors; i++) {
    if (cmap[0][i] == r && cmap[1][i] == g && cmap[2][i] == b) return;
  }
  // Check for map overflow (rdcolmap.c MAXNUMCOLORS = _MAXJSAMPLE + 1).
  if (ncolors >= cinfo.maxSample + 1) {
    throw const FormatException('too many colors');
  }
  cmap[0][ncolors] = r;
  cmap[1][ncolors] = g;
  cmap[2][ncolors] = b;
  cinfo.actualNumberOfColors++;
}

/// Set cinfo.colormap/actualNumberOfColors from a PPM file (djpeg -map).
void readColorMap(JpegDecompress cinfo, Uint8List mapBytes) {
  cinfo.colormap = List.generate(
    3,
    (_) => List<int>.filled(cinfo.maxSample + 1, 0),
  );
  cinfo.actualNumberOfColors = 0;

  final f = _MapReader(mapBytes);
  if (f.getc() != 0x50 /* P */ ) {
    throw const FormatException('bad colormap file (PPM only)');
  }
  final c = f.getc(); // format discriminator
  final w = f.readPbmInteger(65535);
  final h = f.readPbmInteger(65535);
  final maxval = f.readPbmInteger(65535);
  // rdcolmap.c requires maxval == _MAXJSAMPLE (255 at 8-bit, 4095 at
  // 12-bit; only text-format P3 maps actually work above 8-bit).
  if (w <= 0 || h <= 0 || maxval != cinfo.maxSample) {
    throw const FormatException('bad colormap file');
  }
  for (int row = 0; row < h; row++) {
    for (int col = 0; col < w; col++) {
      int r, g, b;
      if (c == 0x33 /* 3 */ ) {
        r = f.readPbmInteger(maxval);
        g = f.readPbmInteger(maxval);
        b = f.readPbmInteger(maxval);
      } else if (c == 0x36 /* 6 */ ) {
        r = f.getc();
        g = f.getc();
        b = f.getc();
        if (r == -1 || g == -1 || b == -1) {
          throw const FormatException('bad colormap file');
        }
      } else {
        throw const FormatException('bad colormap file');
      }
      _addMapEntry(cinfo, r, g, b);
    }
  }
}

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);

  cinfo.quantizeColors = true;
  if (args[2] == 'map') {
    readColorMap(cinfo, File(args[3]).readAsBytesSync());
  } else {
    cinfo.desiredNumberOfColors = int.parse(args[2]);
  }
  if (args.contains('onepass')) cinfo.twoPassQuantize = false;
  if (args.contains('none')) cinfo.ditherMode = JDitherMode.none;
  if (args.contains('ordered')) cinfo.ditherMode = JDitherMode.ordered;

  if (!jpegStartDecompress(cinfo)) {
    stderr.writeln('start failed');
    exit(1);
  }
  final w = cinfo.outputWidth, h = cinfo.outputHeight;
  stderr.writeln(
    'quantized: ${w}x$h outputComponents=${cinfo.outputComponents} actualColors=${cinfo.actualNumberOfColors}',
  );
  final ncomp = cinfo.outColorComponents; // colormap rows
  final maxval = (1 << cinfo.dataPrecision) - 1;
  final pixels = List<int>.filled(w * h * ncomp, 0);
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
  // Match djpeg's PNM output: quantized output is demapped through the
  // colormap and written as 2-byte big-endian samples when maxval > 255.
  out.writeStringSync(
    ncomp == 3 ? 'P6\n$w $h\n$maxval\n' : 'P5\n$w $h\n$maxval\n',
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
