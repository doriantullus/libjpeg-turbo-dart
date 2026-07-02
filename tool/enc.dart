// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE.md files.

// cjpeg-equivalent encoder driver for cross-validation.
//
// usage: dart run tool/enc.dart in.ppm out.jpg [options]
//   -quality N       (default 75)
//   -sample HxV      luma sampling factors (default 2x2 for color)
//   -grayscale
//   -progressive
//   -arithmetic
//   -lossless PSV[,Pt]
//   -restart N | NB  (rows, or blocks with B suffix)
//   -optimize
//   -precision N     (data precision, default 8)
//   -smooth N        input smoothing factor 1..100
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

class Pnm {
  late int width, height, ncomp, maxval;
  late List<int> samples; // one int per sample
}

Pnm readPnm(String path) {
  final d = File(path).readAsBytesSync();
  final p = Pnm();
  int pos = 0;
  String token() {
    // skip whitespace and comments
    while (true) {
      while (pos < d.length &&
          (d[pos] == 0x20 || d[pos] == 0x09 || d[pos] == 0x0A || d[pos] == 0x0D)) {
        pos++;
      }
      if (pos < d.length && d[pos] == 0x23) {
        while (pos < d.length && d[pos] != 0x0A) {
          pos++;
        }
        continue;
      }
      break;
    }
    final start = pos;
    while (pos < d.length &&
        d[pos] != 0x20 && d[pos] != 0x09 && d[pos] != 0x0A && d[pos] != 0x0D) {
      pos++;
    }
    return String.fromCharCodes(d.sublist(start, pos));
  }

  final magic = token();
  p.ncomp = magic == 'P6' ? 3 : 1;
  p.width = int.parse(token());
  p.height = int.parse(token());
  p.maxval = int.parse(token());
  pos++; // single whitespace after maxval
  final n = p.width * p.height * p.ncomp;
  p.samples = List<int>.filled(n, 0);
  if (p.maxval > 255) {
    for (int i = 0; i < n; i++) {
      p.samples[i] = (d[pos + i * 2] << 8) | d[pos + i * 2 + 1];
    }
  } else {
    for (int i = 0; i < n; i++) {
      p.samples[i] = d[pos + i];
    }
  }
  return p;
}

void main(List<String> args) {
  final inPath = args[0], outPath = args[1];
  int quality = 75;
  int sampH = 0, sampV = 0;
  bool grayscale = false, progressive = false, arithmetic = false;
  bool optimize = false, forceBaseline = false;
  int losslessPsv = 0, losslessPt = 0;
  int restart = 0;
  bool restartInBlocks = false;
  int precision = 8;
  int smooth = 0;

  for (int i = 2; i < args.length; i++) {
    switch (args[i]) {
      case '-quality':
        quality = int.parse(args[++i]);
        break;
      case '-sample':
        final hv = args[++i].split('x');
        sampH = int.parse(hv[0]);
        sampV = int.parse(hv[1]);
        break;
      case '-baseline':
        forceBaseline = true;
        break;
      case '-grayscale':
        grayscale = true;
        break;
      case '-progressive':
        progressive = true;
        break;
      case '-arithmetic':
        arithmetic = true;
        break;
      case '-optimize':
        optimize = true;
        break;
      case '-lossless':
        final parts = args[++i].split(',');
        losslessPsv = int.parse(parts[0]);
        if (parts.length > 1) losslessPt = int.parse(parts[1]);
        break;
      case '-restart':
        var v = args[++i];
        if (v.endsWith('B') || v.endsWith('b')) {
          restartInBlocks = true;
          v = v.substring(0, v.length - 1);
        }
        restart = int.parse(v);
        break;
      case '-precision':
        precision = int.parse(args[++i]);
        break;
      case '-smooth':
        smooth = int.parse(args[++i]);
        break;
      default:
        stderr.writeln('unknown option ${args[i]}');
        exit(2);
    }
  }

  final pnm = readPnm(inPath);

  // Rescale input samples to the target precision's range, as cjpeg's
  // rdppm.c does: rescale[i] = (i * MAXJSAMPLE + maxval/2) / maxval.
  final maxJ = (1 << precision) - 1;
  if (pnm.maxval != maxJ) {
    for (int i = 0; i < pnm.samples.length; i++) {
      final v = pnm.samples[i];
      pnm.samples[i] = (v * maxJ + pnm.maxval ~/ 2) ~/ pnm.maxval;
    }
  }

  final cinfo = JpegCompress();
  cinfo.err = jpegStdError();
  jpegCreateCompress(cinfo);
  jpegMemDest(cinfo, 4 << 20);

  cinfo.imageWidth = pnm.width;
  cinfo.imageHeight = pnm.height;
  cinfo.inputComponents = pnm.ncomp;
  cinfo.inColorSpace =
      pnm.ncomp == 3 ? JColorSpace.rgb : JColorSpace.grayscale;
  cinfo.dataPrecision = precision;

  jpegSetDefaults(cinfo);
  jpegSetQuality(cinfo, quality, forceBaseline);
  if (grayscale) jpegSetColorspace(cinfo, JColorSpace.grayscale);
  if (sampH != 0) {
    cinfo.compInfo[0].hSampFactor = sampH;
    cinfo.compInfo[0].vSampFactor = sampV;
    for (int ci = 1; ci < cinfo.numComponents; ci++) {
      cinfo.compInfo[ci].hSampFactor = 1;
      cinfo.compInfo[ci].vSampFactor = 1;
    }
  }
  if (smooth > 0) cinfo.smoothingFactor = smooth;
  if (losslessPsv > 0) jpegEnableLossless(cinfo, losslessPsv, losslessPt);
  if (progressive) jpegSimpleProgression(cinfo);
  if (arithmetic) cinfo.arithCode = true;
  if (optimize) cinfo.optimizeCoding = true;
  if (restart > 0) {
    if (restartInBlocks) {
      cinfo.restartInterval = restart;
    } else {
      cinfo.restartInRows = restart;
    }
  }

  jpegStartCompress(cinfo, true);
  final w = pnm.width, nc = pnm.ncomp;
  int row = 0;
  while (cinfo.nextScanline < cinfo.imageHeight) {
    final r = List<int>.generate(
        w * nc, (i) => pnm.samples[row * w * nc + i],
        growable: false);
    jpegWriteScanlines(cinfo, [r], 1);
    row++;
  }
  jpegFinishCompress(cinfo);
  final bytes = jpegMemDestGetBuffer(cinfo);
  File(outPath).writeAsBytesSync(bytes);
  jpegDestroyCompress(cinfo);
  stderr.writeln('wrote ${bytes.length} bytes');
}