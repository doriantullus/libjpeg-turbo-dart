// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:typed_data';
import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

void main() {
  final jpegPath =
      '/Users/fredriksmedberg/Code/other/wbw-backup/backup/pictures/bathroom-babes/1508446.jpg';
  final jpegBytes = File(jpegPath).readAsBytesSync();

  // Decompress with djpeg
  final tmp = Directory.systemTemp.createTempSync('crossval');
  Process.runSync('djpeg', [
    '-dct',
    'int',
    '-pnm',
    '-outfile',
    '${tmp.path}/out.ppm',
    jpegPath,
  ]);
  final ppm = File('${tmp.path}/out.ppm').readAsBytesSync();
  tmp.deleteSync(recursive: true);

  // Parse PPM header
  int pos = 2; // skip P6
  int readToken() {
    while (pos < ppm.length) {
      final c = ppm[pos];
      if (c == 0x23) {
        while (pos < ppm.length && ppm[pos] != 0x0A) pos++;
      } else if (c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D)
        pos++;
      else
        break;
    }
    final start = pos;
    while (pos < ppm.length &&
        ppm[pos] != 0x20 &&
        ppm[pos] != 0x09 &&
        ppm[pos] != 0x0A &&
        ppm[pos] != 0x0D)
      pos++;
    return int.parse(String.fromCharCodes(ppm.sublist(start, pos)));
  }

  final w = readToken();
  final h = readToken();
  final maxval = readToken();
  pos++; // skip whitespace
  final djpegPixels = ppm.sublist(pos);

  // Decompress with Dart
  final tjd = TjInstance.init(TjInit.decompress)!;
  tjd.decompressHeader(jpegBytes);
  final dw = tjd.get(TjParam.jpegWidth);
  final dh = tjd.get(TjParam.jpegHeight);
  final dst = Uint8List(dw * dh * 3);
  tjd.decompress8(jpegBytes, dst, 0, TjPf.rgb.index);
  tjd.destroy();

  stderr.writeln(
    'djpeg: ${w}x${h} maxval=$maxval pixels=${djpegPixels.length}',
  );
  stderr.writeln('dart: ${dw}x${dh} pixels=${dst.length}');

  // Compare first 8 pixels
  for (int i = 0; i < 8; i++) {
    final r = i * 3;
    stderr.writeln(
      'pixel[$i]: djpeg=(${djpegPixels[r]},${djpegPixels[r + 1]},${djpegPixels[r + 2]}) dart=(${dst[r]},${dst[r + 1]},${dst[r + 2]})',
    );
  }

  // Check where differences are
  int exactMatch = 0, closeMatch = 0, farOff = 0;
  for (int i = 0; i < dst.length; i++) {
    final d = (dst[i] - djpegPixels[i]).abs();
    if (d == 0)
      exactMatch++;
    else if (d <= 2)
      closeMatch++;
    else
      farOff++;
  }
  stderr.writeln(
    'exact=$exactMatch close=$closeMatch far=$farOff total=${dst.length}',
  );
}
