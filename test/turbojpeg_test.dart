/*
 * roundtrip_test.dart
 *
 * Roundtrip compression/decompression tests for libjpeg-turbo-dart.
 *
 * Tests the TurboJPEG API: compress an image, decompress it back,
 * and verify the output matches the input within expected tolerance.
 *
 * Copyright (C) 2024-2026 D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

/// Create a solid-color image of the given dimensions.
Uint8List _solidImage(int width, int height, int pixelSize, List<int> color) {
  final buf = Uint8List(width * height * pixelSize);
  for (int i = 0; i < width * height; i++) {
    for (int c = 0; c < pixelSize; c++) {
      buf[i * pixelSize + c] = color[c % color.length];
    }
  }
  return buf;
}

/// Create a gradient image where each pixel's value depends on (x, y).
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

/// Compute the maximum absolute difference between two buffers.
int _maxDiff(Uint8List a, Uint8List b) {
  final n = a.length < b.length ? a.length : b.length;
  int maxD = 0;
  for (int i = 0; i < n; i++) {
    final d = (a[i] - b[i]).abs();
    if (d > maxD) maxD = d;
  }
  return maxD;
}

/// Compute the mean absolute difference between two buffers.
double _meanDiff(Uint8List a, Uint8List b) {
  final n = a.length < b.length ? a.length : b.length;
  if (n == 0) return 0.0;
  int sum = 0;
  for (int i = 0; i < n; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / n;
}

void main() {
  // ============================================================
  // TurboJPEG API: compress → decompress roundtrip
  // ============================================================

  group('TurboJPEG roundtrip - grayscale', () {
    test('8x8 solid gray, quality 100, 4:4:4', () {
      const width = 8;
      const height = 8;
      const pixelSize = 1;
      final src = _solidImage(width, height, pixelSize, [128]);

      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 100);
      tjc.set(TjParam.subsamp, TjSamp.s444.index);

      final result = tjc.compress8(src, width, 0, height, TjPf.gray.index);
      expect(result, isNotNull);
      expect(result!.jpegSize, greaterThan(0));

      final tjd = TjInstance.init(TjInit.decompress)!;
      tjd.decompressHeader(result.jpegBuf.sublist(0, result.jpegSize));
      expect(tjd.get(TjParam.jpegWidth), equals(width));
      expect(tjd.get(TjParam.jpegHeight), equals(height));

      final dst = Uint8List(width * height * pixelSize);
      final rv = tjd.decompress8(
        result.jpegBuf.sublist(0, result.jpegSize),
        dst,
        0,
        TjPf.gray.index,
      );
      expect(rv, equals(0));

      // At quality 100 with 4:4:4, the roundtrip should be nearly lossless
      // for a solid-color image.
      expect(_maxDiff(src, dst), lessThanOrEqualTo(1));

      tjc.destroy();
      tjd.destroy();
    });

    test('32x32 gradient gray, quality 90', () {
      const width = 32;
      const height = 32;
      const pixelSize = 1;
      final src = _gradientImage(width, height, pixelSize);

      for (final subsamp in [TjSamp.s444.index, TjSamp.gray.index]) {
        final tjc = TjInstance.init(TjInit.compress)!;
        tjc.set(TjParam.quality, 90);
        tjc.set(TjParam.subsamp, subsamp);

        final result = tjc.compress8(src, width, 0, height, TjPf.gray.index);
        expect(result, isNotNull);
        expect(result!.jpegSize, greaterThan(0));

        final tjd = TjInstance.init(TjInit.decompress)!;
        tjd.decompressHeader(result.jpegBuf.sublist(0, result.jpegSize));
        expect(tjd.get(TjParam.jpegWidth), equals(width));
        expect(tjd.get(TjParam.jpegHeight), equals(height));

        final dst = Uint8List(width * height * pixelSize);
        final rv = tjd.decompress8(
          result.jpegBuf.sublist(0, result.jpegSize),
          dst,
          0,
          TjPf.gray.index,
        );
        expect(rv, equals(0));

        // Quality 90 should give a reasonable result.
        expect(_meanDiff(src, dst), lessThan(20.0));

        tjc.destroy();
        tjd.destroy();
      }
    });
  });

  group('TurboJPEG roundtrip - RGB', () {
    test('16x16 solid red, quality 100, 4:4:4', () {
      const width = 16;
      const height = 16;
      const pixelSize = 3;
      final src = _solidImage(width, height, pixelSize, [255, 0, 0]);

      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 100);
      tjc.set(TjParam.subsamp, TjSamp.s444.index);

      final result = tjc.compress8(src, width, 0, height, TjPf.rgb.index);
      expect(result, isNotNull);
      expect(result!.jpegSize, greaterThan(0));

      final tjd = TjInstance.init(TjInit.decompress)!;
      tjd.decompressHeader(result.jpegBuf.sublist(0, result.jpegSize));
      expect(tjd.get(TjParam.jpegWidth), equals(width));
      expect(tjd.get(TjParam.jpegHeight), equals(height));

      final dst = Uint8List(width * height * pixelSize);
      final rv = tjd.decompress8(
        result.jpegBuf.sublist(0, result.jpegSize),
        dst,
        0,
        TjPf.rgb.index,
      );
      expect(rv, equals(0));

      // Quality 100, 4:4:4, solid color → near-lossless
      expect(_maxDiff(src, dst), lessThanOrEqualTo(2));

      tjc.destroy();
      tjd.destroy();
    });

    test('32x32 gradient RGB, quality 95, 4:2:0', () {
      const width = 32;
      const height = 32;
      const pixelSize = 3;
      final src = _gradientImage(width, height, pixelSize);

      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 95);
      tjc.set(TjParam.subsamp, TjSamp.s420.index);

      final result = tjc.compress8(src, width, 0, height, TjPf.rgb.index);
      expect(result, isNotNull);
      expect(result!.jpegSize, greaterThan(0));

      final tjd = TjInstance.init(TjInit.decompress)!;
      tjd.decompressHeader(result.jpegBuf.sublist(0, result.jpegSize));
      expect(tjd.get(TjParam.jpegWidth), equals(width));
      expect(tjd.get(TjParam.jpegHeight), equals(height));
      expect(tjd.get(TjParam.subsamp), equals(TjSamp.s420.index));

      final dst = Uint8List(width * height * pixelSize);
      final rv = tjd.decompress8(
        result.jpegBuf.sublist(0, result.jpegSize),
        dst,
        0,
        TjPf.rgb.index,
      );
      expect(rv, equals(0));

      // 4:2:0 subsampling + quality 95 → some chroma loss expected.
      expect(_meanDiff(src, dst), lessThan(50.0));

      tjc.destroy();
      tjd.destroy();
    });

    test('64x64 gradient RGB, quality 75, 4:2:2', () {
      const width = 64;
      const height = 64;
      const pixelSize = 3;
      final src = _gradientImage(width, height, pixelSize);

      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 75);
      tjc.set(TjParam.subsamp, TjSamp.s422.index);

      final result = tjc.compress8(src, width, 0, height, TjPf.rgb.index);
      expect(result, isNotNull);
      expect(result!.jpegSize, greaterThan(0));

      final tjd = TjInstance.init(TjInit.decompress)!;
      tjd.decompressHeader(result.jpegBuf.sublist(0, result.jpegSize));
      expect(tjd.get(TjParam.jpegWidth), equals(width));
      expect(tjd.get(TjParam.jpegHeight), equals(height));
      expect(tjd.get(TjParam.subsamp), equals(TjSamp.s422.index));

      final dst = Uint8List(width * height * pixelSize);
      final rv = tjd.decompress8(
        result.jpegBuf.sublist(0, result.jpegSize),
        dst,
        0,
        TjPf.rgb.index,
      );
      expect(rv, equals(0));

      // Quality 75 is lossy but should still be recognizable.
      expect(_meanDiff(src, dst), lessThan(45.0));

      tjc.destroy();
      tjd.destroy();
    });
  });

  // ============================================================
  // Header parsing
  // ============================================================

  group('decompressHeader', () {
    test('returns correct dimensions and subsampling', () {
      const width = 48;
      const height = 36;
      const pixelSize = 3;
      final src = _gradientImage(width, height, pixelSize);

      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 90);
      tjc.set(TjParam.subsamp, TjSamp.s420.index);
      final result = tjc.compress8(src, width, 0, height, TjPf.rgb.index);
      expect(result, isNotNull);

      final tjd = TjInstance.init(TjInit.decompress)!;
      final rv = tjd.decompressHeader(
        result!.jpegBuf.sublist(0, result.jpegSize),
      );
      expect(rv, equals(0));
      expect(tjd.get(TjParam.jpegWidth), equals(width));
      expect(tjd.get(TjParam.jpegHeight), equals(height));
      expect(tjd.get(TjParam.subsamp), equals(TjSamp.s420.index));

      tjc.destroy();
      tjd.destroy();
    });

    test('returns gray subsampling for grayscale images', () {
      const width = 16;
      const height = 16;
      final src = _solidImage(width, height, 1, [200]);

      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 100);
      tjc.set(TjParam.subsamp, TjSamp.gray.index);
      final result = tjc.compress8(src, width, 0, height, TjPf.gray.index);
      expect(result, isNotNull);

      final tjd = TjInstance.init(TjInit.decompress)!;
      tjd.decompressHeader(result!.jpegBuf.sublist(0, result.jpegSize));
      expect(tjd.get(TjParam.subsamp), equals(TjSamp.gray.index));

      tjc.destroy();
      tjd.destroy();
    });
  });

  // ============================================================
  // JPEG structure validation
  // ============================================================

  group('JPEG structure', () {
    test('output starts with SOI marker (0xFF 0xD8)', () {
      const width = 8;
      const height = 8;
      final src = _solidImage(width, height, 1, [100]);

      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 90);
      tjc.set(TjParam.subsamp, TjSamp.gray.index);
      final result = tjc.compress8(src, width, 0, height, TjPf.gray.index);
      expect(result, isNotNull);
      expect(result!.jpegSize, greaterThan(2));

      final jpeg = result.jpegBuf.sublist(0, result.jpegSize);
      expect(jpeg[0], equals(0xFF));
      expect(jpeg[1], equals(0xD8)); // SOI

      tjc.destroy();
    });

    test('output ends with EOI marker (0xFF 0xD9)', () {
      const width = 8;
      const height = 8;
      final src = _solidImage(width, height, 1, [100]);

      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 90);
      tjc.set(TjParam.subsamp, TjSamp.gray.index);
      final result = tjc.compress8(src, width, 0, height, TjPf.gray.index);
      expect(result, isNotNull);

      final jpeg = result!.jpegBuf.sublist(0, result.jpegSize);
      expect(jpeg[jpeg.length - 2], equals(0xFF));
      expect(jpeg[jpeg.length - 1], equals(0xD9)); // EOI

      tjc.destroy();
    });

    test('compressed size is smaller than raw for reasonable images', () {
      const width = 64;
      const height = 64;
      const pixelSize = 3;
      final src = _solidImage(width, height, pixelSize, [128, 64, 192]);

      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 75);
      tjc.set(TjParam.subsamp, TjSamp.s420.index);
      final result = tjc.compress8(src, width, 0, height, TjPf.rgb.index);
      expect(result, isNotNull);

      // A solid-color image should compress very well.
      expect(result!.jpegSize, lessThan(width * height * pixelSize));

      tjc.destroy();
    });
  });

  // ============================================================
  // Error handling
  // ============================================================

  group('error handling', () {
    test('compress without quality set returns null', () {
      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.subsamp, TjSamp.s444.index);
      // Don't set quality
      final src = _solidImage(8, 8, 1, [128]);
      final result = tjc.compress8(src, 8, 0, 8, TjPf.gray.index);
      expect(result, isNull);
      tjc.destroy();
    });

    test('compress with invalid pixel format returns null', () {
      final tjc = TjInstance.init(TjInit.compress)!;
      tjc.set(TjParam.quality, 90);
      tjc.set(TjParam.subsamp, TjSamp.s444.index);
      final src = _solidImage(8, 8, 1, [128]);
      final result = tjc.compress8(src, 8, 0, 8, 99); // invalid pf
      expect(result, isNull);
      tjc.destroy();
    });

    test('decompress with empty buffer returns -1', () {
      final tjd = TjInstance.init(TjInit.decompress)!;
      final rv = tjd.decompress8(
        Uint8List(0),
        Uint8List(10),
        0,
        TjPf.gray.index,
      );
      expect(rv, equals(-1));
      tjd.destroy();
    });
  });

  // ============================================================
  // Buffer size helpers
  // ============================================================

  group('buffer size helpers', () {
    test('jpegBufSize returns positive value', () {
      expect(
        TjInstance.jpegBufSize(100, 100, TjSamp.s444.index),
        greaterThan(0),
      );
      expect(
        TjInstance.jpegBufSize(100, 100, TjSamp.s420.index),
        greaterThan(0),
      );
      expect(
        TjInstance.jpegBufSize(100, 100, TjSamp.gray.index),
        greaterThan(0),
      );
    });

    test('tjPixelSize returns correct sizes', () {
      expect(tjPixelSize[TjPf.rgb.index], equals(3));
      expect(tjPixelSize[TjPf.gray.index], equals(1));
      expect(tjPixelSize[TjPf.rgba.index], equals(4));
      expect(tjPixelSize[TjPf.cmyk.index], equals(4));
    });

    test('tjMCUWidth/Height are correct', () {
      expect(tjMCUWidth[TjSamp.s444.index], equals(8));
      expect(tjMCUHeight[TjSamp.s444.index], equals(8));
      expect(tjMCUWidth[TjSamp.s422.index], equals(16));
      expect(tjMCUHeight[TjSamp.s420.index], equals(16));
    });
  });
}
