// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE.md files.

import 'dart:typed_data';
import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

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

  final tjd = TjInstance.init(TjInit.decompress)!;
  tjd.decompressHeader(jpeg);
  final dst = Uint8List(16 * 16);
  tjd.decompress8(jpeg, dst, 0, TjPf.gray.index);

  int maxDiff = 0;
  double meanDiff = 0;
  for (int i = 0; i < 256; i++) {
    final d = (src[i] - dst[i]).abs();
    if (d > maxDiff) maxDiff = d;
    meanDiff += d;
  }
  meanDiff /= 256;
  stderr.writeln('Max diff: $maxDiff, Mean diff: $meanDiff');
  stderr.writeln('Src[0:16]: ${src.sublist(0, 16)}');
  stderr.writeln('Dst[0:16]: ${dst.sublist(0, 16)}');
  stderr.writeln('Src[16:32]: ${src.sublist(16, 32)}');
  stderr.writeln('Dst[16:32]: ${dst.sublist(16, 32)}');
}