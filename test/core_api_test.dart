/*
 * core_api_test.dart
 *
 * Unit tests for the core libjpeg API (jpeglib.dart) and related modules.
 *
 * Copyright (C) 2024-2026 D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

void main() {
  // ============================================================
  // Constants and types
  // ============================================================

  group('constants', () {
    test('DCT block size is 8', () {
      expect(dctSize, equals(8));
      expect(dctSize2, equals(64));
    });

    test('table counts', () {
      expect(numQuantTbls, equals(4));
      expect(numHuffTbls, equals(4));
      expect(numArithTbls, equals(16));
    });

    test('max components', () {
      expect(maxComponents, greaterThanOrEqualTo(10));
    });

    test('JPEG marker constants', () {
      expect(jpegEoi, equals(0xD9));
      expect(jpegApp0, equals(0xE0));
      expect(jpegCom, equals(0xFE));
    });

    test('global state constants are distinct', () {
      expect(cStateStart, isNot(equals(cStateScanning)));
      expect(dStateStart, isNot(equals(dStateInheader)));
    });

    test('return codes', () {
      expect(jpegSuspended, equals(0));
      expect(jpegHeaderOk, equals(1));
      expect(jpegHeaderTablesOnly, equals(2));
    });
  });

  // ============================================================
  // Color space helpers
  // ============================================================

  group('color spaces', () {
    test('isExtRgb identifies RGB variants', () {
      expect(isExtRgb(JColorSpace.rgb), isTrue);
      expect(isExtRgb(JColorSpace.extRgb), isTrue);
      expect(isExtRgb(JColorSpace.extRgbx), isTrue);
      expect(isExtRgb(JColorSpace.extBgr), isTrue);
      expect(isExtRgb(JColorSpace.extRgba), isTrue);
      expect(isExtRgb(JColorSpace.grayscale), isFalse);
      expect(isExtRgb(JColorSpace.yCbCr), isFalse);
      expect(isExtRgb(JColorSpace.cmyk), isFalse);
    });

    test('enum values are in expected order', () {
      // The order matters because index is used in table lookups
      expect(JColorSpace.unknown.index, equals(0));
      expect(JColorSpace.grayscale.index, equals(1));
      expect(JColorSpace.rgb.index, equals(2));
      expect(JColorSpace.yCbCr.index, equals(3));
    });
  });

  // ============================================================
  // Error handling
  // ============================================================

  group('error handling', () {
    test('jpegStdError returns a configured error manager', () {
      final err = jpegStdError();
      expect(err, isNotNull);
      expect(err.errorExit, isNotNull);
      expect(err.emitMessage, isNotNull);
      expect(err.outputMessage, isNotNull);
      expect(err.formatMessage, isNotNull);
      expect(err.resetErrorMgr, isNotNull);
      expect(err.jpegMessageTable, isNotEmpty);
    });

    test('errexit throws an exception', () {
      final err = jpegStdError();
      final cinfo = JpegCompress();
      cinfo.err = err;
      expect(
        () => errexit(cinfo, JMessageCode.jerrBadState),
        throwsA(isA<JpegError>()),
      );
    });

    test('JMessageCode has expected entries', () {
      expect(JMessageCode.jmsgNoMessage.index, equals(0));
      expect(JMessageCode.jerrBadState, isNotNull);
      expect(JMessageCode.jerrNotimpl, isNotNull);
    });
  });

  // ============================================================
  // Compression object lifecycle
  // ============================================================

  group('JpegCompress lifecycle', () {
    test('createCompress initializes fields', () {
      final cinfo = JpegCompress();
      cinfo.err = jpegStdError();
      jpegCreateCompress(cinfo);

      expect(cinfo.globalState, equals(cStateStart));
      expect(cinfo.isDecompressor, isFalse);
      expect(cinfo.mem, isNotNull);
      expect(cinfo.imageWidth, equals(0));
      expect(cinfo.imageHeight, equals(0));
      expect(cinfo.dataPrecision, equals(8));
      expect(cinfo.master, isNotNull);

      jpegDestroyCompress(cinfo);
    });

    test('jpegSetDefaults sets up standard tables', () {
      final cinfo = JpegCompress();
      cinfo.err = jpegStdError();
      jpegCreateCompress(cinfo);

      cinfo.imageWidth = 16;
      cinfo.imageHeight = 16;
      cinfo.inputComponents = 3;
      cinfo.inColorSpace = JColorSpace.extRgb;

      jpegSetDefaults(cinfo);

      // After jpegSetDefaults, quantization tables should be allocated
      expect(cinfo.quantTblPtrs[0], isNotNull);
      expect(cinfo.quantTblPtrs[1], isNotNull);
      // Huffman tables should be allocated
      expect(cinfo.dcHuffTblPtrs[0], isNotNull);
      expect(cinfo.acHuffTblPtrs[0], isNotNull);
      // Colorspace should be set to YCbCr for RGB input
      expect(cinfo.jpegColorSpace, equals(JColorSpace.yCbCr));
      expect(cinfo.numComponents, equals(3));

      jpegDestroyCompress(cinfo);
    });

    test('jpegSetQuality modifies quantization tables', () {
      final cinfo = JpegCompress();
      cinfo.err = jpegStdError();
      jpegCreateCompress(cinfo);

      cinfo.imageWidth = 8;
      cinfo.imageHeight = 8;
      cinfo.inputComponents = 3;
      cinfo.inColorSpace = JColorSpace.extRgb;
      jpegSetDefaults(cinfo);

      // jpegSetDefaults sets quality 75 → scaling = 200 - 2*75 = 50
      final q75 = cinfo.quantTblPtrs[0]!.quantval[0];

      jpegSetQuality(cinfo, 50, true);
      final q50 = cinfo.quantTblPtrs[0]!.quantval[0];

      jpegSetQuality(cinfo, 90, true);
      final q90 = cinfo.quantTblPtrs[0]!.quantval[0];

      // Lower quality → higher quantization values (more loss)
      expect(q50, greaterThan(q75));
      // Higher quality → lower quantization values (less loss)
      expect(q90, lessThan(q75));

      jpegDestroyCompress(cinfo);
    });
  });

  // ============================================================
  // Decompression object lifecycle
  // ============================================================

  group('JpegDecompress lifecycle', () {
    test('createDecompress initializes fields', () {
      final cinfo = JpegDecompress();
      cinfo.err = jpegStdError();
      jpegCreateDecompress(cinfo, jpegLibVersion, 0);

      expect(cinfo.globalState, equals(dStateStart));
      expect(cinfo.isDecompressor, isTrue);
      expect(cinfo.mem, isNotNull);
      expect(cinfo.dataPrecision, equals(8));

      jpegDestroyDecompress(cinfo);
    });
  });

  // ============================================================
  // Memory manager
  // ============================================================

  group('memory manager', () {
    test('allocSarray creates a 2D sample array', () {
      final cinfo = JpegCompress();
      cinfo.err = jpegStdError();
      jpegCreateCompress(cinfo);

      final arr = cinfo.mem!.allocSarray!(cinfo, jpoolImage, 16, 8);
      expect(arr, isNotNull);
      expect(arr.length, equals(8));
      expect(arr[0].length, equals(16));

      jpegDestroyCompress(cinfo);
    });

    test('allocBarray creates a 2D block array', () {
      final cinfo = JpegCompress();
      cinfo.err = jpegStdError();
      jpegCreateCompress(cinfo);

      final arr = cinfo.mem!.allocBarray!(cinfo, jpoolImage, 4, 2);
      expect(arr, isNotNull);
      expect(arr.length, equals(2));
      expect(arr[0].length, equals(4));
      expect(arr[0][0].length, equals(dctSize2));

      jpegDestroyCompress(cinfo);
    });
  });

  // ============================================================
  // Memory destination / source
  // ============================================================

  group('memory dest/src', () {
    test('jpegMemDest sets up destination manager', () {
      final cinfo = JpegCompress();
      cinfo.err = jpegStdError();
      jpegCreateCompress(cinfo);

      jpegMemDest(cinfo, 1024);
      expect(cinfo.dest, isNotNull);
      expect(cinfo.dest!.initDestination, isNotNull);
      expect(cinfo.dest!.emptyOutputBuffer, isNotNull);
      expect(cinfo.dest!.termDestination, isNotNull);

      // Initialize and verify buffer is set up
      cinfo.dest!.initDestination!(cinfo);
      expect(cinfo.dest!.buffer, isNotEmpty);
      expect(cinfo.dest!.freeInBuffer, greaterThan(0));

      jpegDestroyCompress(cinfo);
    });

    test('jpegMemSrc sets up source manager', () {
      final cinfo = JpegDecompress();
      cinfo.err = jpegStdError();
      jpegCreateDecompress(cinfo, jpegLibVersion, 0);

      final jpegData = Uint8List.fromList([
        0xFF,
        0xD8,
        0xFF,
        0xD9,
      ]); // SOI + EOI
      jpegMemSrc(cinfo, jpegData);
      expect(cinfo.src, isNotNull);
      expect(cinfo.src!.initSource, isNotNull);
      expect(cinfo.src!.fillInputBuffer, isNotNull);
      expect(cinfo.src!.skipInputData, isNotNull);
      expect(cinfo.src!.termSource, isNotNull);

      // Initialize and verify buffer is set up
      cinfo.src!.initSource!(cinfo);
      expect(cinfo.src!.buffer.length, equals(4));
      expect(cinfo.src!.bytesInBuffer, equals(4));

      jpegDestroyDecompress(cinfo);
    });
  });

  // ============================================================
  // TurboJPEG version and constants
  // ============================================================

  group('TurboJPEG constants', () {
    test('version number', () {
      expect(turbojpegVersionNumber, greaterThan(0));
    });

    test('subsampling count', () {
      expect(tjNumSamp, equals(9));
    });

    test('pixel format count', () {
      expect(tjNumPf, equals(12));
    });

    test('TjSamp enum has all expected values', () {
      expect(TjSamp.values.length, equals(9));
      expect(TjSamp.s444.index, equals(0));
      expect(TjSamp.gray.index, equals(3));
    });

    test('TjPf enum has all expected values', () {
      expect(TjPf.values.length, equals(12));
      expect(TjPf.rgb.index, equals(0));
      expect(TjPf.gray.index, equals(6));
    });

    test('TjCs enum has all expected values', () {
      expect(TjCs.values.length, equals(5));
      expect(TjCs.rgb.index, equals(0));
      expect(TjCs.gray.index, equals(2));
    });
  });
}
