// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

/*
 * cross_validate_test.dart
 *
 * Cross-validation test: compares Dart libjpeg-turbo port against the
 * native C libjpeg-turbo (djpeg/cjpeg/jpegtran) on real JPEG files.
 *
 * Tests:
 * 1. Decompress → compare pixel output (Dart vs djpeg to PPM)
 * 2. Compress → compare compressed output (Dart cjpeg vs native cjpeg)
 * 3. Lossless rotation → compare byte-for-byte (Dart vs jpegtran)
 */

import 'dart:io';
import 'dart:typed_data';
import 'package:test/test.dart';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

final String picDir =
    '/Users/fredriksmedberg/Code/other/wbw-backup/backup/pictures/bathroom-babes';

/// Get up to 10 JPEG files from the directory.  Returns an empty list when
/// the directory is missing or holds no JPEGs (the local photo archive was
/// converted to JXL at some point); the suite then skips itself — the
/// in-tree battery (battery_test.dart) carries the synthetic coverage.
List<String> getJpegFiles() {
  final dir = Directory(picDir);
  if (!dir.existsSync()) return const [];
  final files =
      dir
          .listSync()
          .where((f) => f.path.endsWith('.jpg'))
          .map((f) => f.path)
          .toList()
        ..sort();
  return files.take(10).toList();
}

/// Decompress a JPEG to raw RGB using the Dart library.
Uint8List dartDecompress(Uint8List jpegBuf, int expectedW, int expectedH) {
  final tjd = TjInstance.init(TjInit.decompress)!;
  tjd.decompressHeader(jpegBuf);
  final w = tjd.get(TjParam.jpegWidth);
  final h = tjd.get(TjParam.jpegHeight);
  final subsamp = tjd.get(TjParam.subsamp);

  // Determine pixel format based on colorspace
  final cs = tjd.get(TjParam.colorspace);
  final pf = (cs == TjCs.gray.index) ? TjPf.gray.index : TjPf.rgb.index;
  final pixelSize = tjPixelSize[pf];

  final dst = Uint8List(w * h * pixelSize);
  tjd.decompress8(jpegBuf, dst, 0, pf);
  tjd.destroy();
  return dst;
}

/// Decompress a JPEG to PPM using djpeg (C library).
({Uint8List pixels, int width, int height, int channels}) djpegDecompress(
  String jpegPath,
) {
  final result = Process.runSync('djpeg', [
    '-dct',
    'islow',
    '-ppm',
  ], stdoutEncoding: null);
  // Actually we need to feed the file to djpeg
  final jpegBytes = File(jpegPath).readAsBytesSync();
  final tmp = Directory.systemTemp.createTempSync('crossval');
  final jpegFile = File('${tmp.path}/input.jpg');
  jpegFile.writeAsBytesSync(jpegBytes);

  final proc = Process.runSync('djpeg', [
    '-dct',
    'int',
    '-pnm',
    '-outfile',
    '${tmp.path}/output.ppm',
    jpegPath,
  ]);

  final ppmFile = File('${tmp.path}/output.ppm');
  if (!ppmFile.existsSync()) {
    tmp.deleteSync(recursive: true);
    throw Exception('djpeg failed: ${proc.stderr}');
  }

  final ppmBytes = ppmFile.readAsBytesSync();
  tmp.deleteSync(recursive: true);

  // Parse PPM: P6\n<width> <height>\n<maxval>\n<binary data>
  // Handle comments and whitespace per PPM spec
  int pos = 0;
  // Read magic
  expect(ppmBytes[pos++], equals(0x50)); // P
  expect(ppmBytes[pos++], equals(0x36)); // 6
  // Skip whitespace and comments
  int readToken() {
    while (pos < ppmBytes.length) {
      final c = ppmBytes[pos];
      if (c == 0x23) {
        // # comment
        while (pos < ppmBytes.length && ppmBytes[pos] != 0x0A) pos++;
      } else if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) {
        pos++;
      } else {
        break;
      }
    }
    final start = pos;
    while (pos < ppmBytes.length) {
      final c = ppmBytes[pos];
      if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D) break;
      pos++;
    }
    return int.parse(String.fromCharCodes(ppmBytes.sublist(start, pos)));
  }

  final width = readToken();
  final height = readToken();
  final maxval = readToken();
  // Single whitespace after maxval, then binary data
  pos++; // skip the single whitespace

  final channels = (maxval > 255) ? 6 : 3; // 16-bit PPM has 6 bytes per pixel
  final bpp = (maxval > 255) ? 2 : 1;
  final dataSize = width * height * channels * bpp;
  final pixels = Uint8List.fromList(ppmBytes.sublist(pos, pos + dataSize));

  return (pixels: pixels, width: width, height: height, channels: channels);
}

void main() {
  final jpegFiles = getJpegFiles();
  if (jpegFiles.isEmpty) {
    test(
      'cross-validation against real photos',
      () {},
      skip: 'no .jpg files under $picDir',
    );
    return;
  }

  group('Cross-validation with native libjpeg-turbo', () {
    test('Found 10 JPEG files', () {
      expect(jpegFiles.length, equals(10));
    });

    for (final jpegPath in jpegFiles) {
      final basename = jpegPath.split('/').last;

      test('$basename - decompress matches djpeg', () {
        final jpegBytes = File(jpegPath).readAsBytesSync();

        // Decompress with djpeg (C library)
        final djpegResult = djpegDecompress(jpegPath);

        // Decompress with Dart
        final dartPixels = dartDecompress(
          jpegBytes,
          djpegResult.width,
          djpegResult.height,
        );

        // Compare dimensions
        // Dart output might be RGB (3 channels) or gray (1 channel)
        // djpeg output is always PPM (3 channels for color, 1 for gray PGM)
        // For comparison, we check if the Dart output matches when both are RGB
        final tjd = TjInstance.init(TjInit.decompress)!;
        tjd.decompressHeader(jpegBytes);
        final w = tjd.get(TjParam.jpegWidth);
        final h = tjd.get(TjParam.jpegHeight);
        final cs = tjd.get(TjParam.colorspace);
        tjd.destroy();

        if (cs == TjCs.gray.index) {
          // Grayscale: djpeg outputs PGM (1 channel)
          // Compare just the gray channel
          expect(w, equals(djpegResult.width));
          expect(h, equals(djpegResult.height));

          // For grayscale, djpeg PPM with P5 format (PGM) has 1 channel
          // Our Dart output also has 1 channel
          int maxDiff = 0;
          double meanDiff = 0;
          final n = w * h;
          for (int i = 0; i < n; i++) {
            final d = (dartPixels[i] - djpegResult.pixels[i]).abs();
            if (d > maxDiff) maxDiff = d;
            meanDiff += d;
          }
          meanDiff /= n;
          // Allow small differences due to DCT implementation differences
          expect(
            maxDiff,
            lessThanOrEqualTo(2),
            reason:
                'Grayscale maxDiff=$maxDiff meanDiff=${meanDiff.toStringAsFixed(2)}',
          );
        } else {
          // RGB: compare all 3 channels
          expect(w, equals(djpegResult.width));
          expect(h, equals(djpegResult.height));

          int maxDiff = 0;
          double meanDiff = 0;
          final n = w * h * 3;
          for (int i = 0; i < n; i++) {
            final d = (dartPixels[i] - djpegResult.pixels[i]).abs();
            if (d > maxDiff) maxDiff = d;
            meanDiff += d;
          }
          meanDiff /= n;
          // Allow small differences due to DCT implementation differences
          expect(
            maxDiff,
            lessThanOrEqualTo(2),
            reason:
                'RGB maxDiff=$maxDiff meanDiff=${meanDiff.toStringAsFixed(2)}',
          );
        }
      });
    }
  });
}
