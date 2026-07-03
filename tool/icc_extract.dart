// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE.md files.

// Extract an embedded ICC profile (like djpeg -icc).
//
// usage: dart run tool/icc_extract.dart in.jpg out.icc [-chunk N]
//   -chunk N   feed the file through a suspending jpegStreamSrc N bytes at
//              a time instead of jpegMemSrc (exercises saveMarkerReal's
//              incremental resume across suspensions)
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart'
    show jpegCreateDecompress, jpegSaveMarkers;
import 'package:libjpeg_turbo_dart/src/jdicc.dart' show jpegReadIccProfile;

void main(List<String> args) {
  exitCode = runMain(args);
}

/// Body of [main]; returns the exit code instead of calling exit() so the
/// battery test can invoke it in-process.
int runMain(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  int chunk = 0; // 0 = mem src
  for (int i = 2; i < args.length; i++) {
    switch (args[i]) {
      case '-chunk':
        chunk = int.parse(args[++i]);
        break;
      default:
        stderr.writeln('unknown option ${args[i]}');
        return 2;
    }
  }

  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  int feeds = 0;
  if (chunk > 0) {
    final stream = jpegStreamSrc(cinfo);
    int pos = 0;
    jpegSaveMarkers(cinfo, jpegApp0 + 2, 0xFFFF);
    while (jpegReadHeader(cinfo, true) == jpegSuspended) {
      if (pos < jpeg.length) {
        final n = min(chunk, jpeg.length - pos);
        stream.addBytes(Uint8List.sublistView(jpeg, pos, pos + n));
        pos += n;
        feeds++;
      } else {
        stream.end();
      }
    }
    stderr.writeln('feeds: $feeds');
  } else {
    jpegMemSrc(cinfo, jpeg);
    jpegSaveMarkers(cinfo, jpegApp0 + 2, 0xFFFF);
    jpegReadHeader(cinfo, true);
  }
  if (!jpegReadIccProfile(cinfo)) {
    stderr.writeln('no ICC profile found');
    return 1;
  }
  File(args[1]).writeAsBytesSync(
      cinfo.iccProfileData!.sublist(0, cinfo.iccProfileDataLen));
  stderr.writeln('extracted ${cinfo.iccProfileDataLen} bytes');
  return 0;
}
