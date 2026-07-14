// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jcopyMarkersSetup(cinfo, JCopyOption.all);
  jpegReadHeader(cinfo, true);
  var m = cinfo.markerList;
  int n = 0;
  while (m != null) {
    print(
      'marker 0x${m.marker.toRadixString(16)} origLen=${m.originalLength} dataLen=${m.dataLength}',
    );
    n++;
    m = m.next;
  }
  print('total saved markers: $n');
}
