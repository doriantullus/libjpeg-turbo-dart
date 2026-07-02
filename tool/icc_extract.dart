// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE.md files.

// Extract an embedded ICC profile (like djpeg -icc).
import 'dart:io';
import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart'
    show jpegCreateDecompress, jpegSaveMarkers;
import 'package:libjpeg_turbo_dart/src/jdicc.dart' show jpegReadIccProfile;

void main(List<String> args) {
  final jpeg = File(args[0]).readAsBytesSync();
  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);
  jpegMemSrc(cinfo, jpeg);
  jpegSaveMarkers(cinfo, jpegApp0 + 2, 0xFFFF);
  jpegReadHeader(cinfo, true);
  if (!jpegReadIccProfile(cinfo)) {
    stderr.writeln('no ICC profile found');
    exit(1);
  }
  File(args[1]).writeAsBytesSync(
      cinfo.iccProfileData!.sublist(0, cinfo.iccProfileDataLen));
  stderr.writeln('extracted ${cinfo.iccProfileDataLen} bytes');
}