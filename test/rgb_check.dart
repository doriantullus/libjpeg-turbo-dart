// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:typed_data';
import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

void main() {
  // 16x16 solid red RGB
  final src = Uint8List(16 * 16 * 3);
  for (int i = 0; i < 16 * 16; i++) {
    src[i * 3 + 0] = 255; // R
    src[i * 3 + 1] = 0; // G
    src[i * 3 + 2] = 0; // B
  }

  final tjc = TjInstance.init(TjInit.compress)!;
  tjc.set(TjParam.quality, 100);
  tjc.set(TjParam.subsamp, TjSamp.s444.index);
  final result = tjc.compress8(src, 16, 0, 16, TjPf.rgb.index);
  final jpeg = result!.jpegBuf.sublist(0, result.jpegSize);

  final tjd = TjInstance.init(TjInit.decompress)!;
  tjd.decompressHeader(jpeg);
  stderr.writeln(
    'W=${tjd.get(TjParam.jpegWidth)} H=${tjd.get(TjParam.jpegHeight)} subsamp=${tjd.get(TjParam.subsamp)} cs=${tjd.get(TjParam.colorspace)}',
  );

  // Check quantization tables via a separate decompressor
  final cinfo2 = JpegDecompress();
  cinfo2.err = jpegStdError();
  jpegCreateDecompress(cinfo2, jpegLibVersion, 0);
  jpegMemSrc(cinfo2, jpeg);
  jpegReadHeader(cinfo2, true);
  stderr.writeln(
    'After ReadHeader: quantTbl 0: ${cinfo2.quantTblPtrs[0] != null}, quantTbl 1: ${cinfo2.quantTblPtrs[1] != null}',
  );
  for (int i = 0; i < cinfo2.numComponents; i++) {
    stderr.writeln(
      '  comp[$i]: quantTblNo=${cinfo2.compInfo[i].quantTblNo} quantTable=${cinfo2.compInfo[i].quantTable}',
    );
  }
  jpegDestroyDecompress(cinfo2);

  final dst = Uint8List(16 * 16 * 3);
  tjd.decompress8(jpeg, dst, 0, TjPf.rgb.index);

  // Check first pixel
  stderr.writeln('Src pixel 0: R=${src[0]} G=${src[1]} B=${src[2]}');
  stderr.writeln('Dst pixel 0: R=${dst[0]} G=${dst[1]} B=${dst[2]}');
  stderr.writeln('Src pixel 1: R=${src[3]} G=${src[4]} B=${src[5]}');
  stderr.writeln('Dst pixel 1: R=${dst[3]} G=${dst[4]} B=${dst[5]}');

  int maxDiff = 0;
  for (int i = 0; i < dst.length; i++) {
    final d = (src[i] - dst[i]).abs();
    if (d > maxDiff) maxDiff = d;
  }
  stderr.writeln('Max diff: $maxDiff');
}
