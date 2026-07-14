// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:io';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

Uint8List _gradientImage(int width, int height, int pixelSize) {
  final buf = Uint8List(width * height * pixelSize);
  for (int y = 0; y < height; y++) {
    for (int x = 0; x < width; x++) {
      final idx = (y * width + x) * pixelSize;
      for (int c = 0; c < pixelSize; c++) {
        buf[idx + c] = ((x + y + c * 37) & 0xFF);
      }
    }
  }
  return buf;
}

String hexdump(Uint8List data, {int start = 0, int? end}) {
  end = end ?? data.length;
  final sb = StringBuffer();
  for (int i = start; i < end; i++) {
    if ((i - start) % 16 == 0)
      sb.write('\n${i.toRadixString(16).padLeft(4, '0')}: ');
    sb.write('${data[i].toRadixString(16).padLeft(2, '0')} ');
  }
  return sb.toString();
}

void main() {
  const width = 32;
  const height = 32;
  final src = _gradientImage(width, height, 1);

  final tjc = TjInstance.init(TjInit.compress)!;
  tjc.set(TjParam.quality, 90);
  tjc.set(TjParam.subsamp, TjSamp.s444.index);

  final result = tjc.compress8(src, width, 0, height, TjPf.gray.index);
  final jpeg = result!.jpegBuf.sublist(0, result.jpegSize);

  print('JPEG size: ${jpeg.length} bytes');

  // Find SOS marker and dump scan data
  int i = 0;
  while (i < jpeg.length - 1) {
    if (jpeg[i] == 0xFF && jpeg[i + 1] == 0xDA) {
      final sosLen = (jpeg[i + 2] << 8) | jpeg[i + 3];
      final scanStart = i + 2 + sosLen;
      print(
        'SOS at offset 0x${i.toRadixString(16)}, length $sosLen, scan data starts at 0x${scanStart.toRadixString(16)}',
      );
      // Find EOI
      int eoi = scanStart;
      while (eoi < jpeg.length - 1) {
        if (jpeg[eoi] == 0xFF && jpeg[eoi + 1] == 0xD9) break;
        eoi++;
      }
      final scanLen = eoi - scanStart;
      print(
        'Scan data length: $scanLen bytes (offset 0x${scanStart.toRadixString(16)} to 0x${eoi.toRadixString(16)})',
      );
      print('Scan data:${hexdump(jpeg, start: scanStart, end: eoi)}');
      break;
    }
    i++;
  }
  tjc.destroy();

  // Now decompress and trace
  final tjd = TjInstance.init(TjInit.decompress)!;
  tjd.decompressHeader(jpeg);
  final dst = Uint8List(width * height);
  final rv = tjd.decompress8(jpeg, dst, 0, TjPf.gray.index);
  print('decompress8 returned $rv');
  int maxD = 0;
  for (int k = 0; k < src.length; k++) {
    final d = (src[k] - dst[k]).abs();
    if (d > maxD) maxD = d;
  }
  print('max diff: $maxD');
  tjd.destroy();
}
