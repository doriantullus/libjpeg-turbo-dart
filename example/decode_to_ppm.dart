// Decode a JPEG file to a binary PPM (P6), the way djpeg -ppm does.
//
// Uses dart:io, so this one is native-only. See example.dart for the
// in-memory version that also runs on the web.
//
// Run it with:  dart run example/decode_to_ppm.dart input.jpg [output.ppm]

import 'dart:io';
import 'dart:typed_data';

import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

void main(List<String> args) {
  if (args.isEmpty || args.length > 2) {
    stderr.writeln('usage: decode_to_ppm.dart input.jpg [output.ppm]');
    exitCode = 2;
    return;
  }
  final inputPath = args[0];
  final outputPath = args.length == 2
      ? args[1]
      : '${inputPath.replaceAll(RegExp(r'\.jpe?g$', caseSensitive: false), '')}'
            '.ppm';

  final jpeg = File(inputPath).readAsBytesSync();

  final cinfo = JpegDecompress();
  cinfo.err = jpegStdError();
  jpegCreateDecompress(cinfo, jpegLibVersion, 0);

  try {
    jpegMemSrc(cinfo, jpeg);
    jpegReadHeader(cinfo, true);

    // Ask for RGB output regardless of how the file is stored (grayscale,
    // YCbCr, CMYK, ...). Set this before jpegStartDecompress.
    cinfo.outColorSpace = JColorSpace.rgb;

    jpegStartDecompress(cinfo);

    final w = cinfo.outputWidth;
    final h = cinfo.outputHeight;
    final nc = cinfo.outputComponents;
    final maxval = cinfo.maxSample;

    final out = File(outputPath).openSync(mode: FileMode.write);
    try {
      out.writeStringSync('P6\n$w $h\n$maxval\n');
      final row = Uint8List(w * nc);
      while (cinfo.outputScanline < h) {
        jpegReadScanlines(cinfo, [row], 1);
        out.writeFromSync(row);
      }
    } finally {
      out.closeSync();
    }

    jpegFinishDecompress(cinfo);
    stdout.writeln('wrote $outputPath (${w}x$h, $nc components)');
  } on JpegError catch (e) {
    stderr.writeln('could not decode $inputPath: ${e.message}');
    exitCode = 1;
  } finally {
    jpegDestroyDecompress(cinfo);
  }
}
