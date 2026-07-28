// Rotate a JPEG losslessly, the way jpegtran -rotate does.
//
// This transforms the DCT coefficients directly: the image is never
// decompressed to pixels and re-encoded, so nothing is lost and no
// generational quality loss accumulates.
//
// Run it with:
//   dart run example/lossless_rotate.dart input.jpg output.jpg [90|180|270]

import 'dart:io';

import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';

void main(List<String> args) {
  if (args.length < 2 || args.length > 3) {
    stderr.writeln(
      'usage: lossless_rotate.dart input.jpg output.jpg [90|180|270]',
    );
    exitCode = 2;
    return;
  }
  final degrees = args.length == 3 ? args[2] : '90';
  final transform = switch (degrees) {
    '90' => JXformCode.rot90,
    '180' => JXformCode.rot180,
    '270' => JXformCode.rot270,
    _ => null,
  };
  if (transform == null) {
    stderr.writeln('rotation must be 90, 180, or 270');
    exitCode = 2;
    return;
  }

  final jpeg = File(args[0]).readAsBytesSync();

  final srcinfo = JpegDecompress();
  srcinfo.err = jpegStdError();
  jpegCreateDecompress(srcinfo, jpegLibVersion, 0);

  final dstinfo = JpegCompress();
  dstinfo.err = jpegStdError();
  jpegCreateCompress(dstinfo);

  try {
    final info = JpegTransformInfo();
    info.transform = transform;
    // Rotating an image whose dimensions are not a multiple of the iMCU size
    // leaves edge blocks that cannot be transformed losslessly. `trim`
    // discards them; without it those edges are kept but are not reversible.
    info.trim = true;

    jpegMemSrc(srcinfo, jpeg);

    // Preserve comments and Exif/ICC markers across the transform.
    jcopyMarkersSetup(srcinfo, JCopyOption.all);

    jpegReadHeader(srcinfo, true);

    // Any workspace a transform needs must be requested before
    // jpegReadCoefficients, so allocation is sized correctly.
    if (!jtransformRequestWorkspace(srcinfo, info)) {
      stderr.writeln('transformation is not perfect for this image');
      exitCode = 1;
      return;
    }

    // Read the source image as DCT coefficients rather than pixels.
    final srcCoefArrays = jpegReadCoefficients(srcinfo)!;

    // Carry over the parameters that must survive transcoding.
    jpegCopyCriticalParameters(srcinfo, dstinfo);

    // Adjust the destination for the transform, and find out which
    // coefficient arrays hold the output.
    final dstCoefArrays = jtransformAdjustParameters(
      srcinfo,
      dstinfo,
      srcCoefArrays.cast<JvirtBarrayPtr>(),
      info,
    );

    jpegMemDest(dstinfo, jpeg.length + (1 << 16));

    // Starts the compressor; no pixel data is written here.
    jpegWriteCoefficients(dstinfo, dstCoefArrays);

    jcopyMarkersExecute(srcinfo, dstinfo, JCopyOption.all);

    jtransformExecuteTransform(
      srcinfo,
      dstinfo,
      srcCoefArrays.cast<JvirtBarrayPtr>(),
      info,
    );

    jpegFinishCompress(dstinfo);
    final bytes = jpegMemDestGetBuffer(dstinfo);
    jpegFinishDecompress(srcinfo);

    File(args[1]).writeAsBytesSync(bytes);
    stdout.writeln(
      'rotated $degrees degrees: ${args[0]} (${jpeg.length} bytes) '
      '-> ${args[1]} (${bytes.length} bytes)',
    );
  } on JpegError catch (e) {
    stderr.writeln('could not transform ${args[0]}: ${e.message}');
    exitCode = 1;
  } finally {
    jpegDestroyCompress(dstinfo);
    jpegDestroyDecompress(srcinfo);
  }
}
