// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:typed_data';
import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdhuff.dart';

void main() {
  // 16x16 gradient gray image
  final src = Uint8List(16 * 16);
  for (int y = 0; y < 16; y++)
    for (int x = 0; x < 16; x++) src[y * 16 + x] = (x + y) & 0xFF;

  final tjc = TjInstance.init(TjInit.compress)!;
  tjc.set(TjParam.quality, 100);
  tjc.set(TjParam.subsamp, TjSamp.gray.index);
  final result = tjc.compress8(src, 16, 0, 16, TjPf.gray.index);
  final jpeg = result!.jpegBuf.sublist(0, result.jpegSize);

  // Find scan data
  int sosStart = -1;
  for (int i = 0; i < jpeg.length - 1; i++) {
    if (jpeg[i] == 0xFF && jpeg[i + 1] == 0xDA) {
      int len = (jpeg[i + 2] << 8) | jpeg[i + 3];
      sosStart = i + 2 + len;
      break;
    }
  }
  final scanData = jpeg.sublist(sosStart, jpeg.length - 2);
  stderr.writeln(
    'Scan data (${scanData.length} bytes): ${scanData.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}',
  );

  // Manually decompress using the core API
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  final retcode = jpegReadHeader(cinfo, true);
  stderr.writeln(
    'ReadHeader: $retcode, W=${cinfo.imageWidth} H=${cinfo.imageHeight} ncomp=${cinfo.numComponents}',
  );

  // Set up for grayscale output
  cinfo.outColorSpace = JColorSpace.grayscale;
  cinfo.dctMethod = JDctMethod.islow;

  if (!jpegStartDecompress(cinfo)) {
    stderr.writeln('StartDecompress failed');
    return;
  }
  stderr.writeln(
    'StartDecompress: W=${cinfo.outputWidth} H=${cinfo.outputHeight} mcusPerRow=${cinfo.mcusPerRow} totalImcuRows=${cinfo.totalImcuRows} blocksInMcu=${cinfo.blocksInMcu}',
  );

  // Read scanlines
  final dst = Uint8List(cinfo.outputWidth * cinfo.outputHeight);
  int row = 0;
  while (cinfo.outputScanline < cinfo.outputHeight) {
    final r = List<int>.filled(cinfo.outputWidth, 0);
    jpegReadScanlines(cinfo, [r], 1);
    for (int i = 0; i < cinfo.outputWidth; i++) {
      dst[row * cinfo.outputWidth + i] = r[i];
    }
    row++;
  }

  // Check results
  int maxDiff = 0;
  for (int i = 0; i < dst.length; i++) {
    final d = (src[i] - dst[i]).abs();
    if (d > maxDiff) maxDiff = d;
  }
  stderr.writeln('Max diff: $maxDiff');
  stderr.writeln('Src[0:8]: ${src.sublist(0, 8)}');
  stderr.writeln('Dst[0:8]: ${dst.sublist(0, 8)}');
  stderr.writeln('Src[8:16]: ${src.sublist(8, 16)}');
  stderr.writeln('Dst[8:16]: ${dst.sublist(8, 16)}');

  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
}
