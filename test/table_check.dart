// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE.md files.

import 'dart:typed_data';
import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdhuff.dart';

void main() {
  // 16x16 gradient gray image
  final src = Uint8List(16 * 16);
  for (int y = 0; y < 16; y++)
    for (int x = 0; x < 16; x++)
      src[y * 16 + x] = (x + y) & 0xFF;

  final tjc = TjInstance.init(TjInit.compress)!;
  tjc.set(TjParam.quality, 100);
  tjc.set(TjParam.subsamp, TjSamp.gray.index);
  final result = tjc.compress8(src, 16, 0, 16, TjPf.gray.index);
  final jpeg = result!.jpegBuf.sublist(0, result.jpegSize);

  // Set up decompressor and read header
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegReadHeader(cinfo, true);

  // Check Huffman tables
  stderr.writeln('DC table 0: ${cinfo.dcHuffTblPtrs[0] != null}');
  if (cinfo.dcHuffTblPtrs[0] != null) {
    final htbl = cinfo.dcHuffTblPtrs[0]!;
    stderr.writeln('  bits: ${htbl.bits.sublist(0, 17)}');
    stderr.writeln('  huffval: ${htbl.huffval.sublist(0, 12)}');
    final dtbl = jpegMakeDDerivedTbl(true, htbl);
    stderr.writeln('  derived maxcode: ${dtbl.maxcode.sublist(0, 5)}');
    stderr.writeln('  derived valoffset: ${dtbl.valoffset.sublist(0, 5)}');
    stderr.writeln('  ehufco[0]: ${dtbl.lookup[0]}');
  }
  stderr.writeln('AC table 0: ${cinfo.acHuffTblPtrs[0] != null}');
  if (cinfo.acHuffTblPtrs[0] != null) {
    final htbl = cinfo.acHuffTblPtrs[0]!;
    stderr.writeln('  bits: ${htbl.bits.sublist(0, 17)}');
    stderr.writeln('  huffval[0:5]: ${htbl.huffval.sublist(0, 5)}');
    final dtbl = jpegMakeDDerivedTbl(false, htbl);
    stderr.writeln('  lookup[0]: 0x${dtbl.lookup[0].toRadixString(16)}');
    stderr.writeln('  lookup[0] >> 8: ${dtbl.lookup[0] >> 8}');
  }

  // Check source position
  stderr.writeln('src.nextInputByte: ${cinfo.src!.nextInputByte}');
  stderr.writeln('src.bytesInBuffer: ${cinfo.src!.bytesInBuffer}');

  jpegDestroyDecompress(cinfo);
}