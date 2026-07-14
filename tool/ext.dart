// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

// Extended-pixel-format / RGB565 cross-validation driver, the Dart mirror
// of tool/cext.c: given the same arguments both must produce byte-identical
// raw dumps (dec) and byte-identical JPEGs (enc).  The synthetic input is
// generated in code with the same integer LCG, because the stock cjpeg
// cannot read extended-layout input files.
//
// usage:
//   dart run tool/ext.dart dec in.jpg out.raw <space>
//        [dither none|ordered|fs] [nosmooth] [scale N] [rows N]
//   dart run tool/ext.dart enc out.jpg <w> <h> <seed> <space> [quality N]
//        [prog] [arith] [opt] [restart N] [precision N] [samp HxV]
//        [gray] [rgb]
//
// <space>: rgb extrgb extrgbx extbgr extbgrx extxbgr extxrgb extrgba
//          extbgra extabgr extargb rgb565 gray
//
// Raw dump format matches cext.c: "RAW <w> <h> <ncomp> <maxval>\n"
// followed by rows in scanline order; RGB565 rows are output_width*2
// bytes, other 8-bit rows output_width*ncomp bytes, 12-bit rows 2-byte
// big-endian samples.
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

const Map<String, (JColorSpace, int)> spaceTable = {
  'gray': (JColorSpace.grayscale, 1),
  'rgb': (JColorSpace.rgb, 3),
  'extrgb': (JColorSpace.extRgb, 3),
  'extrgbx': (JColorSpace.extRgbx, 4),
  'extbgr': (JColorSpace.extBgr, 3),
  'extbgrx': (JColorSpace.extBgrx, 4),
  'extxbgr': (JColorSpace.extXbgr, 4),
  'extxrgb': (JColorSpace.extXrgb, 4),
  'extrgba': (JColorSpace.extRgba, 4),
  'extbgra': (JColorSpace.extBgra, 4),
  'extabgr': (JColorSpace.extAbgr, 4),
  'extargb': (JColorSpace.extArgb, 4),
  'rgb565': (JColorSpace.rgb565, 3),
};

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
  final spec = spaceTable[args[4]];
  if (spec == null) {
    stderr.writeln('bad space ${args[4]}');
    return 2;
  }
  final (cs, comps) = spec;
  if (cs == JColorSpace.rgb565) {
    stderr.writeln('cannot encode from rgb565');
    return 2;
  }
  int quality = 75, restart = 0, precision = 8, hs = 0, vs = 0;
  bool progressive = false, arith = false, opt = false;
  bool gray = false, rgbspace = false;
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
      case 'gray':
        gray = true;
        break;
      case 'rgb':
        rgbspace = true;
        break;
      case 'samp':
        final parts = args[++i].split('x');
        hs = int.parse(parts[0]);
        vs = int.parse(parts[1]);
        break;
      default:
        stderr.writeln('bad enc arg ${args[i]}');
        return 2;
    }
  }

  final samples = genSamples(w, h, comps, (1 << precision) - 1, seed);

  final cinfo = JpegCompress();
  cinfo.err = jpegStdError();
  jpegCreateCompress(cinfo);
  jpegMemDest(cinfo, 4 << 20);

  cinfo.imageWidth = w;
  cinfo.imageHeight = h;
  cinfo.inputComponents = comps;
  cinfo.inColorSpace = cs;
  cinfo.dataPrecision = precision;
  jpegSetDefaults(cinfo);
  if (gray) {
    jpegSetColorspace(cinfo, JColorSpace.grayscale);
  } else if (rgbspace) {
    jpegSetColorspace(cinfo, JColorSpace.rgb);
  }
  if (hs > 0) {
    cinfo.compInfo[0].hSampFactor = hs;
    cinfo.compInfo[0].vSampFactor = vs;
  }
  jpegSetQuality(cinfo, quality, false);
  if (progressive) jpegSimpleProgression(cinfo);
  if (arith) cinfo.arithCode = true;
  if (opt) cinfo.optimizeCoding = true;
  if (restart > 0) cinfo.restartInRows = restart;

  jpegStartCompress(cinfo, true);
  int row = 0;
  while (cinfo.nextScanline < cinfo.imageHeight) {
    final r = List<int>.generate(
      w * comps,
      (i) => samples[row * w * comps + i],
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
  final spec = spaceTable[args[2]];
  if (spec == null) {
    stderr.writeln('bad space ${args[2]}');
    return 2;
  }
  final (cs, _) = spec;
  int scale = 0, rows = 1;
  bool nosmooth = false;
  JDitherMode dither = JDitherMode.fs; // library default
  for (int i = 3; i < args.length; i++) {
    switch (args[i]) {
      case 'scale':
        scale = int.parse(args[++i]);
        break;
      case 'nosmooth':
        nosmooth = true;
        break;
      case 'rows':
        rows = int.parse(args[++i]);
        break;
      case 'dither':
        switch (args[++i]) {
          case 'none':
            dither = JDitherMode.none;
            break;
          case 'ordered':
            dither = JDitherMode.ordered;
            break;
          case 'fs':
            dither = JDitherMode.fs;
            break;
          default:
            stderr.writeln('bad dither ${args[i]}');
            return 2;
        }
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
  cinfo.outColorSpace = cs;
  cinfo.ditherMode = dither;
  if (nosmooth) cinfo.doFancyUpsampling = false;
  if (scale > 0) {
    cinfo.scaleNum = scale;
    cinfo.scaleDenom = 8;
  }
  jpegStartDecompress(cinfo);

  final w = cinfo.outputWidth, h = cinfo.outputHeight;
  final nc = cinfo.outputComponents;
  final maxval = (1 << cinfo.dataPrecision) - 1;
  final int rowElems = cs == JColorSpace.rgb565 ? w * 2 : w * nc;
  final sink = File(outPath).openSync(mode: FileMode.write);
  sink.writeStringSync('RAW $w $h $nc $maxval\n');

  final rowBufs = List<List<int>>.generate(
    rows,
    (_) => maxval > 255
        ? Uint16List(rowElems) as List<int>
        : Uint8List(rowElems) as List<int>,
    growable: false,
  );
  final byteRow = Uint8List(rowElems * (maxval > 255 ? 2 : 1));
  while (cinfo.outputScanline < h) {
    final got = jpegReadScanlines(cinfo, rowBufs, rows);
    for (int r = 0; r < got; r++) {
      final row = rowBufs[r];
      if (maxval > 255) {
        for (int i = 0; i < rowElems; i++) {
          byteRow[i * 2] = (row[i] >> 8) & 0xFF;
          byteRow[i * 2 + 1] = row[i] & 0xFF;
        }
        sink.writeFromSync(byteRow);
      } else {
        sink.writeFromSync(row as Uint8List);
      }
    }
  }
  sink.closeSync();
  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
  stderr.writeln('decoded: ${w}x$h comps=$nc maxval=$maxval');
  return 0;
}

void main(List<String> args) {
  if (args.length >= 4 && args[0] == 'dec') {
    exitCode = doDec(args.sublist(1));
  } else if (args.length >= 6 && args[0] == 'enc') {
    exitCode = doEnc(args.sublist(1));
  } else {
    stderr.writeln('usage: ext.dart enc|dec ...');
    exitCode = 2;
  }
}
