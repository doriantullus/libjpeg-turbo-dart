// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:typed_data';
import 'package:test/test.dart';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

void main() {
  test('encode decode single MCU', () {
    // 8x8 solid gray image
    final src = Uint8List(8 * 8);
    for (int i = 0; i < 64; i++) src[i] = 128;

    final tjc = TjInstance.init(TjInit.compress)!;
    tjc.set(TjParam.quality, 100);
    tjc.set(TjParam.subsamp, TjSamp.gray.index);
    final result = tjc.compress8(src, 8, 0, 8, TjPf.gray.index);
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
    // ignore: avoid_print
    print(
      'Scan data (${scanData.length} bytes): ${scanData.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}',
    );

    // Expected: DC code for 0 = "00" (2 bits), AC EOB = "1010" (4 bits)
    // Total = 6 bits = 0b001010, padded with 1s = 0b00101011 = 0x2B
    // ignore: avoid_print
    print('Expected: 2b (1 byte)');

    // Decompress
    final tjd = TjInstance.init(TjInit.decompress)!;
    tjd.decompressHeader(jpeg);
    final dst = Uint8List(8 * 8);
    tjd.decompress8(jpeg, dst, 0, TjPf.gray.index);
    // ignore: avoid_print
    print('Source: ${src.sublist(0, 8)}');
    // ignore: avoid_print
    print('Dest:   ${dst.sublist(0, 8)}');
    // ignore: avoid_print
    print(
      'Match: ${src.length == dst.length && src.asMap().entries.every((e) => (dst[e.key] - e.value).abs() <= 1)}',
    );
  });

  test('encode decode 2x2 MCUs (16x16)', () {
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
    // ignore: avoid_print
    print(
      '16x16 scan data (${scanData.length} bytes): ${scanData.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ')}',
    );

    // Decompress
    final tjd = TjInstance.init(TjInit.decompress)!;
    tjd.decompressHeader(jpeg);
    final dst = Uint8List(16 * 16);
    final rv = tjd.decompress8(jpeg, dst, 0, TjPf.gray.index);
    // ignore: avoid_print
    print('RV: $rv');
    int maxDiff = 0;
    for (int i = 0; i < 256; i++) {
      final d = (src[i] - dst[i]).abs();
      if (d > maxDiff) maxDiff = d;
    }
    // ignore: avoid_print
    print('Max diff: $maxDiff');
    // Print first 8 pixels of first 2 rows
    // ignore: avoid_print
    print('Src row 0: ${src.sublist(0, 8)}');
    // ignore: avoid_print
    print('Dst row 0: ${dst.sublist(0, 8)}');
    // ignore: avoid_print
    print('Src row 8: ${src.sublist(128, 136)}');
    // ignore: avoid_print
    print('Dst row 8: ${dst.sublist(128, 136)}');
  });
}
