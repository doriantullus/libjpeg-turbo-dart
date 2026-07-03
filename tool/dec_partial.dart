// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE.md files.

// Partial-decompression driver: mirrors djpeg's -skip and -crop handling
// (jpegSkipScanlines / jpegCropScanline), so output is byte-comparable to
// djpeg for the same options.
//
// usage: dart run tool/dec_partial.dart in.jpg out.pnm -skip Y0,Y1 [opts]
//    or: dart run tool/dec_partial.dart in.jpg out.pnm -crop WxH+X+Y [opts]
//   opts: -scale N/D, -nosmooth, -colors N, -onepass, -dither none
import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final out = args[1];
  bool skip = false, crop = false;
  int skipStart = 0, skipEnd = 0;
  int cropX = 0, cropY = 0, cropWidth = 0, cropHeight = 0;

  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);

  for (int i = 2; i < args.length; i++) {
    switch (args[i]) {
      case '-skip':
        final m = RegExp(r'^(\d+),(\d+)$').firstMatch(args[++i])!;
        skip = true;
        skipStart = int.parse(m.group(1)!);
        skipEnd = int.parse(m.group(2)!);
        break;
      case '-crop':
        final m =
            RegExp(r'^(\d+)x(\d+)\+(\d+)\+(\d+)$').firstMatch(args[++i])!;
        crop = true;
        cropWidth = int.parse(m.group(1)!);
        cropHeight = int.parse(m.group(2)!);
        cropX = int.parse(m.group(3)!);
        cropY = int.parse(m.group(4)!);
        break;
      case '-scale':
        final m = RegExp(r'^(\d+)/(\d+)$').firstMatch(args[++i])!;
        cinfo.scaleNum = int.parse(m.group(1)!);
        cinfo.scaleDenom = int.parse(m.group(2)!);
        break;
      case '-nosmooth':
        cinfo.doFancyUpsampling = false;
        break;
      case '-colors':
        cinfo.quantizeColors = true;
        cinfo.desiredNumberOfColors = int.parse(args[++i]);
        break;
      case '-onepass':
        cinfo.twoPassQuantize = false;
        break;
      case '-dither':
        if (args[++i] == 'none') cinfo.ditherMode = JDitherMode.none;
        break;
      default:
        stderr.writeln('unknown option ${args[i]}');
        exit(2);
    }
  }

  jpegStartDecompress(cinfo);

  final sink = File(out).openSync(mode: FileMode.write);
  // Expand quantized rows through the colormap, as djpeg's PNM writer does.
  final ncomp =
      cinfo.quantizeColors ? cinfo.outColorComponents : cinfo.outputComponents;

  void writeRows(int numRows) {
    final w = cinfo.outputWidth;
    final row = Uint8List(w * cinfo.outputComponents);
    final outRow = cinfo.quantizeColors ? Uint8List(w * ncomp) : row;
    for (int n = 0; n < numRows; n++) {
      jpegReadScanlines(cinfo, [row], 1);
      if (cinfo.quantizeColors) {
        final cmap = cinfo.colormap!;
        for (int i = 0; i < w; i++) {
          for (int c = 0; c < ncomp; c++) {
            outRow[i * ncomp + c] = cmap[c][row[i]];
          }
        }
      }
      sink.writeFromSync(outRow);
    }
  }

  void writeHeader(int w, int h) {
    sink.writeStringSync(ncomp == 3 ? 'P6\n$w $h\n255\n' : 'P5\n$w $h\n255\n');
  }

  if (skip) {
    if (skipStart > skipEnd || skipEnd > cinfo.outputHeight - 1) {
      stderr.writeln('bad skip region');
      exit(2);
    }
    writeHeader(
        cinfo.outputWidth, cinfo.outputHeight - (skipEnd - skipStart + 1));
    writeRows(skipStart - cinfo.outputScanline);
    final tmp = jpegSkipScanlines(cinfo, skipEnd - skipStart + 1);
    if (tmp != skipEnd - skipStart + 1) {
      stderr.writeln(
          'jpegSkipScanlines() returned $tmp rather than ${skipEnd - skipStart + 1}');
      exit(1);
    }
    writeRows(cinfo.outputHeight - cinfo.outputScanline);
  } else if (crop) {
    if (cropX + cropWidth > cinfo.outputWidth ||
        cropY + cropHeight > cinfo.outputHeight) {
      stderr.writeln('bad crop region');
      exit(2);
    }
    // jpegCropScanline realigns the x offset/width to the iMCU grid; the
    // output uses the updated width, as in djpeg.
    final xBox = [cropX], wBox = [cropWidth];
    jpegCropScanline(cinfo, xBox, wBox);
    writeHeader(cinfo.outputWidth, cropHeight);
    var tmp = jpegSkipScanlines(cinfo, cropY);
    if (tmp != cropY) {
      stderr.writeln('jpegSkipScanlines() returned $tmp rather than $cropY');
      exit(1);
    }
    writeRows(cropY + cropHeight - cinfo.outputScanline);
    final tail = cinfo.outputHeight - cropY - cropHeight;
    tmp = jpegSkipScanlines(cinfo, tail);
    if (tmp != tail) {
      stderr.writeln('jpegSkipScanlines() returned $tmp rather than $tail');
      exit(1);
    }
  } else {
    stderr.writeln('need -skip or -crop');
    exit(2);
  }
  sink.closeSync();

  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
}
