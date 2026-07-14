// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:typed_data';
import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdhuff.dart';
import 'package:libjpeg_turbo_dart/src/jpeglib.dart';
import 'package:libjpeg_turbo_dart/src/jerror.dart';
import 'package:libjpeg_turbo_dart/src/jmem_src.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart'
    hide jpegDestroyDecompress;
import 'package:libjpeg_turbo_dart/src/jdapistd.dart';

void main() {
  // 16x16 gradient gray image
  final src = Uint8List(16 * 16);
  for (int y = 0; y < 16; y++)
    for (int x = 0; x < 16; x++) src[y * 16 + x] = (x + y) & 0xFF;

  // Compress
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

  // Manually decode the first few bits
  // DC table 0: symbol 0 = code "00" (2 bits)
  // AC table 0: symbol 0x00 (EOB) = code "1010" (4 bits)
  // First byte: 0xfe = 0b11111110
  // First 2 bits (MSB): 11 → not "00" → not symbol 0

  // Set up decompressor
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);

  stderr.writeln(
    'compInfo[0]: hSamp=${cinfo.compInfo[0].hSampFactor} vSamp=${cinfo.compInfo[0].vSampFactor} dcTbl=${cinfo.compInfo[0].dcTblNo} acTbl=${cinfo.compInfo[0].acTblNo}',
  );
  stderr.writeln('compsInScan: ${cinfo.compsInScan}');
  stderr.writeln('blocksInMcu: ${cinfo.blocksInMcu}');

  // Start decompress
  cinfo.outColorSpace = JColorSpace.grayscale;
  if (!jpegStartDecompress(cinfo)) {
    stderr.writeln('StartDecompress failed');
    jpegDestroyDecompress(cinfo);
    return;
  }

  stderr.writeln(
    'After StartDecompress: compsInScan=${cinfo.compsInScan} blocksInMcu=${cinfo.blocksInMcu} mcusPerRow=${cinfo.mcusPerRow} totalImcuRows=${cinfo.totalImcuRows}',
  );
  stderr.writeln('curCompInfo[0]: ${cinfo.curCompInfo[0]}');
  stderr.writeln('entropy: ${cinfo.entropy}');
  stderr.writeln('entropy.impl: ${cinfo.entropy?.impl}');

  // Read one scanline
  final r = List<int>.filled(cinfo.outputWidth, 0);
  final n = jpegReadScanlines(cinfo, [r], 1);
  stderr.writeln('ReadScanlines: n=$n outputScanline=${cinfo.outputScanline}');
  stderr.writeln('Row: $r');

  jpegFinishDecompress(cinfo);
  jpegDestroyDecompress(cinfo);
}
