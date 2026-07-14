// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE files.

/*
 * battery_test.dart
 *
 * The cross-validation batteries, self-contained: a deterministic corpus
 * is synthesized and compressed with cjpeg at setup, then
 *
 *  1. decode battery  — library output must be bit-exact vs djpeg
 *     (baseline/progressive/arithmetic lossy 8/12-bit, lossless
 *     8..16-bit, DRI, odd dims, all subsamplings, truncated/corrupt,
 *     N/8 scaling, -nosmooth, color quantization),
 *  2. encoder battery — library output must be byte-identical vs cjpeg
 *     across the option matrix,
 *  3. transform battery — library output must be byte-identical vs
 *     jpegtran (incl. -roll when the installed jpegtran supports it).
 *
 * The tests reuse the verified tool/ drivers directly so there is no
 * drift between manual battery runs and `dart test`.  Everything is
 * skipped when the native libjpeg-turbo tools are not on PATH.
 */

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:libjpeg_turbo_dart/libjpeg_turbo_dart.dart';
import 'package:libjpeg_turbo_dart/src/jdapimin.dart' show jpegCreateDecompress;
import 'package:test/test.dart';

import '../tool/cmyk.dart' as cmyk_tool;
import '../tool/dec16.dart' as dec16_tool;
import '../tool/dec_all.dart' as dec_all;
import '../tool/dec_buf.dart' as dec_buf;
import '../tool/dec_partial.dart' as dec_partial;
import '../tool/dec_quant.dart' as dec_quant;
import '../tool/dec_stream.dart' as dec_stream;
import '../tool/enc.dart' as enc_tool;
import '../tool/ext.dart' as ext_tool;
import '../tool/icc_extract.dart' as icc_tool;
import '../tool/tran.dart' as tran_tool;

// ============================================================
// Native tool discovery
// ============================================================

bool _haveTool(String name) {
  try {
    Process.runSync(
      name,
      ['-version'],
      stdoutEncoding: null,
      stderrEncoding: null,
    );
    return true;
  } on ProcessException {
    return false;
  }
}

final bool _haveTools =
    _haveTool('djpeg') && _haveTool('cjpeg') && _haveTool('jpegtran');

/// True when the installed djpeg is >= 3.2.  The port tracks the 3.2.0
/// sources; 3.1.x djpeg produces different best-effort output for one of
/// the truncated-progressive cases (upstream behavior change).
bool _djpegAtLeast32() {
  final r = Process.runSync('djpeg', ['-version']);
  final out = '${r.stdout}\n${r.stderr}';
  final m = RegExp(r'version (\d+)\.(\d+)').firstMatch(out);
  if (m == null) return false;
  final major = int.parse(m.group(1)!), minor = int.parse(m.group(2)!);
  return major > 3 || (major == 3 && minor >= 2);
}

// ============================================================
// Deterministic test images (integer-only PRNG, stable across runs)
// ============================================================

Uint8List _makePnm(int w, int h, int ncomp, int maxval, int seed) {
  final header = ascii.encode('P${ncomp == 3 ? 6 : 5}\n$w $h\n$maxval\n');
  final bytesPerSample = maxval > 255 ? 2 : 1;
  final data = Uint8List(header.length + w * h * ncomp * bytesPerSample);
  data.setRange(0, header.length, header);
  int rng = seed;
  int noise() {
    rng = (rng * 1103515245 + 12345) & 0x7FFFFFFF;
    return (rng >> 16) & 0x1F;
  }

  int o = header.length;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      for (int c = 0; c < ncomp; c++) {
        // Smooth gradients per channel plus mild noise, so the JPEG
        // spectrum is realistic (plenty of nonzero AC, some flat runs).
        int v8 = ((x * 255) ~/ w + (y * 191) ~/ h + c * 37 + noise()) & 0xFF;
        int v = maxval == 255 ? v8 : (v8 * maxval) ~/ 255;
        if (bytesPerSample == 2) {
          data[o++] = (v >> 8) & 0xFF;
          data[o++] = v & 0xFF;
        } else {
          data[o++] = v;
        }
      }
    }
  }
  return data;
}

// ============================================================
// Helpers
// ============================================================

late Directory _tmp;
String _p(String name) => '${_tmp.path}/$name';

void _run(String tool, List<String> args, {bool allowFail = false}) {
  final r = Process.runSync(tool, args);
  if (!allowFail && r.exitCode != 0) {
    fail('$tool ${args.join(' ')} failed (${r.exitCode}): ${r.stderr}');
  }
}

void _expectFilesEqual(String refPath, String outPath) {
  final ref = File(refPath).readAsBytesSync();
  final out = File(outPath).readAsBytesSync();
  if (ref.length != out.length) {
    fail('$outPath: length ${out.length} != reference ${ref.length}');
  }
  for (int i = 0; i < ref.length; i++) {
    if (ref[i] != out[i]) {
      fail('$outPath: differs from reference at byte $i');
    }
  }
}

void _expectBytesEqual(List<int> ref, List<int> out, String what) {
  if (ref.length != out.length) {
    fail('$what: length ${out.length} != reference ${ref.length}');
  }
  for (int i = 0; i < ref.length; i++) {
    if (ref[i] != out[i]) {
      fail('$what: differs from reference at byte $i');
    }
  }
}

// ============================================================
// Extended pixel formats — layouts and PNM helpers
// ============================================================

// space -> (colorspace, pixelSize, rOff, gOff, bOff, alphaOff); alpha/X
// positions get _MAXJSAMPLE on decode and are ignored on encode
// (jmorecfg.h EXT_* offsets).
const Map<String, (JColorSpace, int, int, int, int, int)> _extLayouts = {
  'extrgb': (JColorSpace.extRgb, 3, 0, 1, 2, -1),
  'extrgbx': (JColorSpace.extRgbx, 4, 0, 1, 2, 3),
  'extbgr': (JColorSpace.extBgr, 3, 2, 1, 0, -1),
  'extbgrx': (JColorSpace.extBgrx, 4, 2, 1, 0, 3),
  'extxbgr': (JColorSpace.extXbgr, 4, 3, 2, 1, 0),
  'extxrgb': (JColorSpace.extXrgb, 4, 1, 2, 3, 0),
  'extrgba': (JColorSpace.extRgba, 4, 0, 1, 2, 3),
  'extbgra': (JColorSpace.extBgra, 4, 2, 1, 0, 3),
  'extabgr': (JColorSpace.extAbgr, 4, 3, 2, 1, 0),
  'extargb': (JColorSpace.extArgb, 4, 1, 2, 3, 0),
};

typedef _Pnm = ({int w, int h, int ncomp, int maxval, Uint16List samples});

/// Parse a djpeg-written PNM (P5/P6, no comments, 2-byte BE when
/// maxval > 255).
_Pnm _parsePnm(Uint8List bytes) {
  int pos = 0;
  String token() {
    while (bytes[pos] == 0x20 ||
        bytes[pos] == 0x0A ||
        bytes[pos] == 0x0D ||
        bytes[pos] == 0x09) {
      pos++;
    }
    final start = pos;
    while (bytes[pos] != 0x20 &&
        bytes[pos] != 0x0A &&
        bytes[pos] != 0x0D &&
        bytes[pos] != 0x09) {
      pos++;
    }
    return ascii.decode(bytes.sublist(start, pos));
  }

  final magic = token();
  final ncomp = magic == 'P6' ? 3 : 1;
  final w = int.parse(token());
  final h = int.parse(token());
  final maxval = int.parse(token());
  pos++; // single whitespace after maxval
  final samples = Uint16List(w * h * ncomp);
  if (maxval > 255) {
    for (int i = 0; i < samples.length; i++) {
      samples[i] = (bytes[pos] << 8) | bytes[pos + 1];
      pos += 2;
    }
  } else {
    for (int i = 0; i < samples.length; i++) {
      samples[i] = bytes[pos++];
    }
  }
  return (w: w, h: h, ncomp: ncomp, maxval: maxval, samples: samples);
}

/// Build the raw dump tool/ext.dart must produce for [space] from a djpeg
/// PNM reference of the same decode (plain RGB or grayscale): the extended
/// formats are the reference pixels re-ordered with maxval in the alpha/X
/// slot, and non-dithered RGB565 packs them ((r<<8)&0xF800 | (g<<3)&0x7E0 |
/// b>>3, little-endian).
Uint8List _expectedExtDump(String refPnmPath, String space) {
  final pnm = _parsePnm(File(refPnmPath).readAsBytesSync());
  final is565 = space == 'rgb565';
  final ps = is565 ? 3 : _extLayouts[space]!.$2;
  final header = ascii.encode('RAW ${pnm.w} ${pnm.h} $ps ${pnm.maxval}\n');
  final bytesPerSample = pnm.maxval > 255 ? 2 : 1;
  final npix = pnm.w * pnm.h;
  final body = Uint8List(is565 ? npix * 2 : npix * ps * bytesPerSample);
  int op = 0;
  for (int i = 0; i < npix; i++) {
    final int r = pnm.samples[i * pnm.ncomp];
    final int g = pnm.ncomp == 3 ? pnm.samples[i * 3 + 1] : r;
    final int b = pnm.ncomp == 3 ? pnm.samples[i * 3 + 2] : r;
    if (is565) {
      final v = ((r << 8) & 0xF800) | ((g << 3) & 0x7E0) | (b >> 3);
      body[op++] = v & 0xFF;
      body[op++] = (v >> 8) & 0xFF;
    } else {
      final (_, _, rOff, gOff, bOff, aOff) = _extLayouts[space]!;
      final pix = List<int>.filled(ps, 0);
      pix[rOff] = r;
      pix[gOff] = g;
      pix[bOff] = b;
      if (aOff >= 0) pix[aOff] = pnm.maxval;
      for (int c = 0; c < ps; c++) {
        if (bytesPerSample == 2) {
          body[op++] = (pix[c] >> 8) & 0xFF;
          body[op++] = pix[c] & 0xFF;
        } else {
          body[op++] = pix[c];
        }
      }
    }
  }
  final out = Uint8List(header.length + body.length);
  out.setRange(0, header.length, header);
  out.setRange(header.length, out.length, body);
  return out;
}

/// Encode a PPM through the library with extended-layout input rows.
/// The alpha/X slots are filled with rotating garbage — the encoder must
/// ignore them.  [target]: 'ycc' (default), 'gray', or 'rgb'.
Uint8List _encodeExtFromPpm(
  String ppmPath,
  String space, {
  String target = 'ycc',
  int quality = 85,
  int precision = 8,
}) {
  final (cs, ps, rOff, gOff, bOff, aOff) = _extLayouts[space]!;
  final pnm = _parsePnm(File(ppmPath).readAsBytesSync());

  final cinfo = JpegCompress();
  cinfo.err = jpegStdError();
  jpegCreateCompress(cinfo);
  jpegMemDest(cinfo, 1 << 20);
  cinfo.imageWidth = pnm.w;
  cinfo.imageHeight = pnm.h;
  cinfo.inputComponents = ps;
  cinfo.inColorSpace = cs;
  cinfo.dataPrecision = precision;
  jpegSetDefaults(cinfo);
  if (target == 'gray') {
    jpegSetColorspace(cinfo, JColorSpace.grayscale);
  } else if (target == 'rgb') {
    jpegSetColorspace(cinfo, JColorSpace.rgb);
  }
  jpegSetQuality(cinfo, quality, false);

  jpegStartCompress(cinfo, true);
  final row = precision == 8 ? Uint8List(pnm.w * ps) : Uint16List(pnm.w * ps);
  int garbage = 0;
  while (cinfo.nextScanline < cinfo.imageHeight) {
    final y = cinfo.nextScanline;
    for (int x = 0; x < pnm.w; x++) {
      final base = (y * pnm.w + x) * 3;
      row[x * ps + rOff] = pnm.samples[base];
      row[x * ps + gOff] = pnm.samples[base + 1];
      row[x * ps + bOff] = pnm.samples[base + 2];
      if (aOff >= 0) {
        garbage = (garbage * 17 + 3) & pnm.maxval;
        row[x * ps + aOff] = garbage;
      }
    }
    jpegWriteScanlines(cinfo, [row], 1);
  }
  jpegFinishCompress(cinfo);
  final bytes = jpegMemDestGetBuffer(cinfo);
  jpegDestroyCompress(cinfo);
  return bytes;
}

// ============================================================
// Corpus definition
// ============================================================

// name -> (input pnm, cjpeg/enc flags).  Flag strings are shared verbatim
// between cjpeg and tool/enc.dart, which parses the same option names.
const List<(String, String, List<String>)> _corpus = [
  ('base420', 'img.ppm', ['-quality', '85']),
  ('base444', 'img.ppm', ['-quality', '95', '-sample', '1x1']),
  ('base422', 'img.ppm', ['-sample', '2x1']),
  ('base440', 'img.ppm', ['-sample', '1x2']),
  ('q10', 'img.ppm', ['-quality', '10']),
  ('q100', 'img.ppm', ['-quality', '100']),
  ('gray', 'gray.pgm', []),
  ('opt', 'img.ppm', ['-optimize']),
  ('prog', 'img.ppm', ['-progressive']),
  ('proggray', 'gray.pgm', ['-progressive']),
  ('arith', 'img.ppm', ['-arithmetic']),
  ('arithprog', 'img.ppm', ['-arithmetic', '-progressive']),
  ('dri', 'img.ppm', ['-restart', '2']),
  ('drib', 'img.ppm', ['-restart', '7B']),
  ('driprog', 'img.ppm', ['-progressive', '-restart', '1']),
  ('odd', 'odd.ppm', ['-quality', '90']),
  ('oddprog', 'odd.ppm', ['-progressive']),
  ('tiny', 'tiny.ppm', []),
  ('ll1', 'img.ppm', ['-lossless', '1']),
  ('ll5pt2', 'img.ppm', ['-lossless', '5,2']),
  ('ll7', 'odd.ppm', ['-lossless', '7']),
  ('llgray', 'gray.pgm', ['-lossless', '4']),
  ('lldri', 'img.ppm', ['-lossless', '2', '-restart', '3']),
  ('ll12', 'img12.ppm', ['-lossless', '4', '-precision', '12']),
  ('ll16', 'img16.ppm', ['-lossless', '1', '-precision', '16']),
  // Input smoothing (context-row downsamplers; 422 mixes a context-using
  // luma method with the plain h2v1 chroma method).
  ('smooth420', 'img.ppm', ['-smooth', '25']),
  ('smooth444', 'img.ppm', ['-smooth', '10', '-sample', '1x1']),
  ('smooth422odd', 'odd.ppm', ['-smooth', '50', '-sample', '2x1']),
  ('smoothgray', 'gray.pgm', ['-smooth', '100']),
  ('smoothprog', 'img.ppm', ['-smooth', '15', '-progressive']),
  // 12-bit lossy (cjpeg/djpeg -precision 12; 2-byte big-endian PNM).
  ('p12_q85', 'img12L.ppm', ['-quality', '85', '-precision', '12']),
  (
    'p12_444',
    'img12L.ppm',
    ['-quality', '95', '-sample', '1x1', '-precision', '12'],
  ),
  ('p12_422', 'img12L.ppm', ['-sample', '2x1', '-precision', '12']),
  ('p12_gray', 'gray12.pgm', ['-precision', '12']),
  ('p12_prog', 'img12L.ppm', ['-progressive', '-precision', '12']),
  ('p12_arith', 'img12L.ppm', ['-arithmetic', '-precision', '12']),
  ('p12_opt', 'img12L.ppm', ['-optimize', '-precision', '12']),
  ('p12_dri', 'img12L.ppm', ['-restart', '2', '-precision', '12']),
  ('p12_odd', 'odd12.ppm', ['-quality', '90', '-precision', '12']),
  ('p12_smooth', 'img12L.ppm', ['-smooth', '50', '-precision', '12']),
];

// Decode battery cases: (case name, corpus jpg, dec_all mode, djpeg flags).
List<(String, String, String, List<String>)> _decodeCases() {
  final cases = <(String, String, String, List<String>)>[
    for (final (name, _, _) in _corpus) (name, '$name.jpg', 'plain', []),
    ('trunc_base', 'trunc_base.jpg', 'plain', []),
    ('trunc_prog30', 'trunc_prog30.jpg', 'plain', []),
    ('trunc_prog70', 'trunc_prog70.jpg', 'plain', []),
    ('corrupt', 'corrupt.jpg', 'plain', []),
    ('ns_base', 'base420.jpg', 'ns', ['-nosmooth']),
    ('ns_422', 'base422.jpg', 'ns', ['-nosmooth']),
    ('ns_p12', 'p12_q85.jpg', 'ns', ['-nosmooth']),
  ];
  for (final n in [1, 3, 8, 11, 16]) {
    cases.add(('scale${n}b', 'base420.jpg', 's$n', ['-scale', '$n/8']));
    cases.add(('scale${n}p', 'prog.jpg', 's$n', ['-scale', '$n/8']));
  }
  // 12-bit scaled decoding (reduced-size and expanding IDCTs).
  cases.add(('scale4_p12', 'p12_q85.jpg', 's4', ['-scale', '4/8']));
  cases.add(('scale15_p12', 'p12_q85.jpg', 's15', ['-scale', '15/8']));
  return cases;
}

// Encoder battery cases (flags shared verbatim with cjpeg).
const List<(String, String, List<String>)> _encodeCases = _corpus;

// Transform battery cases: (name, source jpg, jpegtran/tran flags).
const List<(String, String, List<String>)> _transformCases = [
  ('rot90', 'base420.jpg', ['-rotate', '90']),
  ('rot180', 'prog.jpg', ['-rotate', '180']),
  ('rot270', 'base422.jpg', ['-rotate', '270']),
  ('fliph', 'base420.jpg', ['-flip', 'horizontal']),
  ('flipv', 'odd.jpg', ['-flip', 'vertical']),
  ('fliph_trim', 'odd.jpg', ['-flip', 'horizontal', '-trim']),
  ('transpose', 'base440.jpg', ['-transpose']),
  ('transverse', 'base420.jpg', ['-transverse']),
  ('crop', 'base420.jpg', ['-crop', '40x40+7+9']),
  ('wipe', 'base420.jpg', ['-wipe', '24x24+8+8']),
  ('grayscale', 'base420.jpg', ['-grayscale']),
  ('recode_prog', 'base420.jpg', ['-progressive']),
  ('recode_opt', 'arith.jpg', ['-optimize']),
  ('recode_arith', 'base420.jpg', ['-arithmetic']),
  ('rot90_dri', 'dri.jpg', ['-rotate', '90']),
  ('copy_none', 'base420.jpg', ['-copy', 'none']),
  ('rot90_p12', 'p12_q85.jpg', ['-rotate', '90']),
];

void main() {
  if (!_haveTools) {
    test(
      'native cross-validation batteries',
      () {},
      skip: 'djpeg/cjpeg/jpegtran not found on PATH',
    );
    return;
  }

  // Probe once whether the installed jpegtran supports -roll (3.2+).
  late final bool haveRoll;
  // Probe once whether the installed djpeg supports -precision (present in
  // 3.2 builds; dropped from the 3.1.4.1 Homebrew djpeg, though cjpeg keeps
  // it).  Needed only for the shadow-recovery reference.
  late final bool haveDjpegPrecision;

  setUpAll(() {
    _tmp = Directory.systemTemp.createTempSync('ljt_battery_');

    // Source images (deterministic).
    File(_p('img.ppm')).writeAsBytesSync(_makePnm(96, 112, 3, 255, 7));
    File(_p('odd.ppm')).writeAsBytesSync(_makePnm(61, 45, 3, 255, 11));
    File(_p('tiny.ppm')).writeAsBytesSync(_makePnm(3, 2, 3, 255, 13));
    File(_p('gray.pgm')).writeAsBytesSync(_makePnm(80, 64, 1, 255, 17));
    File(_p('img12.ppm')).writeAsBytesSync(_makePnm(32, 24, 3, 4095, 19));
    File(_p('img16.ppm')).writeAsBytesSync(_makePnm(24, 16, 3, 65535, 23));
    File(_p('img12L.ppm')).writeAsBytesSync(_makePnm(96, 112, 3, 4095, 29));
    File(_p('odd12.ppm')).writeAsBytesSync(_makePnm(61, 45, 3, 4095, 31));
    File(_p('gray12.pgm')).writeAsBytesSync(_makePnm(80, 64, 1, 4095, 37));

    // Corpus JPEGs via cjpeg.
    for (final (name, input, flags) in _corpus) {
      _run('cjpeg', [...flags, '-outfile', _p('$name.jpg'), _p(input)]);
    }

    // Truncated and corrupt variants (deterministic).
    final base = File(_p('base420.jpg')).readAsBytesSync();
    final prog = File(_p('prog.jpg')).readAsBytesSync();
    File(
      _p('trunc_base.jpg'),
    ).writeAsBytesSync(base.sublist(0, base.length ~/ 2));
    File(
      _p('trunc_prog30.jpg'),
    ).writeAsBytesSync(prog.sublist(0, (prog.length * 3) ~/ 10));
    File(
      _p('trunc_prog70.jpg'),
    ).writeAsBytesSync(prog.sublist(0, (prog.length * 7) ~/ 10));
    final corrupt = Uint8List.fromList(prog);
    corrupt[(corrupt.length * 6) ~/ 10] ^= 0x55;
    File(_p('corrupt.jpg')).writeAsBytesSync(corrupt);

    // djpeg references + one batched run of the library decoder.
    final manifest = StringBuffer();
    for (final (name, jpg, mode, flags) in _decodeCases()) {
      _run('djpeg', [
        ...flags,
        '-outfile',
        _p('ref_$name.pnm'),
        _p(jpg),
      ], allowFail: true); // truncated/corrupt exit nonzero, output is kept
      manifest.writeln('${_p('out_$name.pnm')} $mode ${_p(jpg)}');
    }
    File(_p('manifest.txt')).writeAsStringSync(manifest.toString());
    dec_all.main([_p('manifest.txt')]);

    // External colormap files (djpeg -map): 30 unique colors plus two
    // duplicates (dedup must match rdcolmap.c), and a full 256-color map.
    final cmap = BytesBuilder()..add(ascii.encode('P6\n32 1\n255\n'));
    int crng = 99;
    final cmapColors = <List<int>>[];
    for (int i = 0; i < 30; i++) {
      crng = (crng * 1103515245 + 12345) & 0x7FFFFFFF;
      cmapColors.add([(crng >> 16) & 255, (crng >> 8) & 255, crng & 255]);
    }
    cmapColors.add(cmapColors[0]);
    cmapColors.add(cmapColors[5]);
    cmapColors.forEach(cmap.add);
    File(_p('cmap32.ppm')).writeAsBytesSync(cmap.toBytes());
    final cmap2 = BytesBuilder()..add(ascii.encode('P6\n256 1\n255\n'));
    for (int i = 0; i < 256; i++) {
      cmap2.add([(i * 7) & 255, (i * 13) & 255, (i * 29) & 255]);
    }
    File(_p('cmap256.ppm')).writeAsBytesSync(cmap2.toBytes());

    // ICC-embedded variant: a 150 KB deterministic profile spans three
    // APP2 chunks (65519-byte payload each).
    final icc = Uint8List(150000);
    int rng = 42;
    for (int i = 0; i < icc.length; i++) {
      rng = (rng * 1103515245 + 12345) & 0x7FFFFFFF;
      icc[i] = (rng >> 16) & 0xFF;
    }
    File(_p('icc.bin')).writeAsBytesSync(icc);
    _run('jpegtran', [
      '-icc',
      _p('icc.bin'),
      '-outfile',
      _p('icc.jpg'),
      _p('base420.jpg'),
    ]);

    final probe = Process.runSync('jpegtran', [
      '-roll',
      '+1+1',
      '-outfile',
      _p('rollprobe.jpg'),
      _p('base420.jpg'),
    ]);
    haveRoll = probe.exitCode == 0;

    final precProbe = Process.runSync('djpeg', [
      '-precision',
      '12',
      '-outfile',
      _p('precprobe.pnm'),
      _p('base420.jpg'),
    ]);
    haveDjpegPrecision = precProbe.exitCode == 0;
  });

  tearDownAll(() {
    _tmp.deleteSync(recursive: true);
  });

  group('decode battery (bit-exact vs djpeg)', () {
    for (final (name, _, _, _) in _decodeCases()) {
      test(name, () {
        if (name == 'trunc_prog30' && !_djpegAtLeast32()) {
          // Verified against djpeg 3.2.0 (which the port's sources track):
          // outputs are bit-exact.  djpeg 3.1.x renders this particular
          // mid-scan truncation differently.
          markTestSkipped('djpeg < 3.2 differs on this truncation point');
          return;
        }
        _expectFilesEqual(_p('ref_$name.pnm'), _p('out_$name.pnm'));
      });
    }

    // Color quantization (separate driver).
    for (final (name, flags, quantArgs) in [
      ('quant256_2pass', ['-colors', '256'], ['256']),
      ('quant256_1pass', ['-colors', '256', '-onepass'], ['256', 'onepass']),
      (
        'quant16_nodither',
        ['-colors', '16', '-dither', 'none'],
        ['16', 'none'],
      ),
    ]) {
      test(name, () {
        _run('djpeg', [
          ...flags,
          '-outfile',
          _p('ref_$name.ppm'),
          _p('base420.jpg'),
        ]);
        dec_quant.main([_p('base420.jpg'), _p('out_$name.ppm'), ...quantArgs]);
        _expectFilesEqual(_p('ref_$name.ppm'), _p('out_$name.ppm'));
      });
    }

    // 12-bit color quantization: two-pass and one-pass (djpeg demaps the
    // quantized rows through the colormap, so output is maxval-4095 PNM).
    for (final (name, flags, quantArgs) in [
      ('quant32_p12_2pass', ['-colors', '32'], ['32']),
      ('quant32_p12_1pass', ['-colors', '32', '-onepass'], ['32', 'onepass']),
    ]) {
      test(name, () {
        _run('djpeg', [
          ...flags,
          '-outfile',
          _p('ref_$name.ppm'),
          _p('p12_q85.jpg'),
        ]);
        dec_quant.main([_p('p12_q85.jpg'), _p('out_$name.ppm'), ...quantArgs]);
        _expectFilesEqual(_p('ref_$name.ppm'), _p('out_$name.ppm'));
      });
    }

    // Shadow recovery: djpeg -precision 12 on an 8-bit lossy JPEG decodes
    // at 12-bit depth (the IDCT scales samples x16 instead of clamping).
    // Verified bit-exact against a djpeg-static built from the in-repo
    // 3.2.0 sources; skipped when the installed djpeg lacks -precision.
    test('shadow12_base420', () {
      if (!haveDjpegPrecision) {
        markTestSkipped('installed djpeg lacks -precision (needs a 3.2 build)');
        return;
      }
      _run('djpeg', [
        '-precision',
        '12',
        '-outfile',
        _p('ref_shadow12_base420.pnm'),
        _p('base420.jpg'),
      ]);
      dec16_tool.main([
        _p('base420.jpg'),
        _p('out_shadow12_base420.pnm'),
        '-precision',
        '12',
      ]);
      _expectFilesEqual(
        _p('ref_shadow12_base420.pnm'),
        _p('out_shadow12_base420.pnm'),
      );
    });

    // External colormap quantization (djpeg -map): the PPM's unique pixels
    // become the colormap; mapping runs through the 2-pass quantizer's
    // second pass.  The gray case exercises the fallback where jdmaster
    // discards the external map (out_color_components != 3) and quantizes
    // with the 1-pass gray quantizer instead.
    for (final (name, jpg, map, extra) in [
      ('extmap_fs', 'base420.jpg', 'cmap32.ppm', <String>[]),
      ('extmap_none', 'base420.jpg', 'cmap32.ppm', ['none']),
      ('extmap_ordered', 'base420.jpg', 'cmap32.ppm', ['ordered']),
      ('extmap_256', 'base420.jpg', 'cmap256.ppm', <String>[]),
      ('extmap_prog', 'prog.jpg', 'cmap32.ppm', <String>[]),
      ('extmap_odd', 'odd.jpg', 'cmap32.ppm', <String>[]),
      ('extmap_gray', 'gray.jpg', 'cmap32.ppm', <String>[]),
    ]) {
      test(name, () {
        final dflags = extra.isEmpty ? <String>[] : ['-dither', extra.first];
        _run('djpeg', [
          '-map',
          _p(map),
          ...dflags,
          '-outfile',
          _p('ref_$name.pnm'),
          _p(jpg),
        ]);
        dec_quant.main([
          _p(jpg),
          _p('out_$name.pnm'),
          'map',
          _p(map),
          ...extra,
        ]);
        _expectFilesEqual(_p('ref_$name.pnm'), _p('out_$name.pnm'));
      });
    }
  });

  group('partial decompression battery (skip/crop, bit-exact vs djpeg)', () {
    // jpegSkipScanlines (-skip Y0,Y1) and jpegCropScanline (-crop WxH+X+Y),
    // driven exactly as djpeg drives them (tool/dec_partial.dart).  Covers
    // iMCU-aligned and unaligned regions, the context-row (fancy h2v2),
    // plain, and merged upsamplers, single-scan entropy-discard (baseline,
    // arithmetic, DRI) and the buffered multi-scan path (progressive),
    // scaled decoding, 1-pass quantization, and the narrow-crop upsampler
    // re-init.  Note: merged h2v2 skips (-nosmooth 420) are only compared
    // for even pre-skip row counts — djpeg itself (3.1.4 and 3.2.0)
    // produces corrupt output ("premature end of data segment") when the
    // rows read before the skip leave the merged upsampler's spare row
    // full; the port reproduces C's row-shifted output in that case except
    // for the final garbage row.
    for (final (name, jpg, flags) in [
      ('skip420_na', 'base420.jpg', ['-skip', '5,59']),
      ('skip420_al', 'base420.jpg', ['-skip', '16,79']),
      ('skip420_tiny', 'base420.jpg', ['-skip', '9,11']),
      ('skip420_bot', 'base420.jpg', ['-skip', '40,111']),
      ('skip444', 'base444.jpg', ['-skip', '3,61']),
      ('skip422', 'base422.jpg', ['-skip', '5,50']),
      ('skip440', 'base440.jpg', ['-skip', '5,59']),
      ('skipgray', 'gray.jpg', ['-skip', '7,33']),
      ('skipprog', 'prog.jpg', ['-skip', '5,59']),
      ('skiparith', 'arith.jpg', ['-skip', '5,59']),
      ('skipdri', 'dri.jpg', ['-skip', '5,59']),
      ('skipns422', 'base422.jpg', ['-nosmooth', '-skip', '5,50']),
      ('skipns420even', 'base420.jpg', ['-nosmooth', '-skip', '4,59']),
      ('skipodd', 'odd.jpg', ['-skip', '5,27']),
      ('skipscale', 'base420.jpg', ['-scale', '4/8', '-skip', '3,10']),
      (
        'skipquant',
        'base420.jpg',
        ['-colors', '32', '-onepass', '-skip', '5,59'],
      ),
      ('crop420_al', 'base420.jpg', ['-crop', '32x32+16+16']),
      ('crop420_na', 'base420.jpg', ['-crop', '30x30+7+9']),
      ('crop420_y0', 'base420.jpg', ['-crop', '40x20+5+0']),
      ('crop420_narrow', 'base420.jpg', ['-crop', '2x8+31+8']),
      ('crop444', 'base444.jpg', ['-crop', '30x30+7+9']),
      ('crop422', 'base422.jpg', ['-crop', '30x30+7+9']),
      ('cropgray', 'gray.jpg', ['-crop', '30x30+7+9']),
      ('cropprog', 'prog.jpg', ['-crop', '30x30+7+9']),
      ('croparith', 'arith.jpg', ['-crop', '30x30+7+9']),
      ('cropdri', 'dri.jpg', ['-crop', '30x30+7+9']),
      ('cropns', 'base420.jpg', ['-nosmooth', '-crop', '32x16+16+16']),
      ('cropodd', 'odd.jpg', ['-crop', '23x19+11+6']),
      ('cropscale', 'base420.jpg', ['-scale', '4/8', '-crop', '20x20+3+2']),
      (
        'cropquant',
        'base420.jpg',
        ['-colors', '32', '-onepass', '-crop', '30x30+7+9'],
      ),
      ('skip_p12', 'p12_q85.jpg', ['-skip', '5,59']),
      ('crop_p12', 'p12_q85.jpg', ['-crop', '30x30+7+9']),
    ]) {
      test(name, () {
        _run('djpeg', [...flags, '-outfile', _p('ref_$name.pnm'), _p(jpg)]);
        dec_partial.main([_p(jpg), _p('out_$name.pnm'), ...flags]);
        _expectFilesEqual(_p('ref_$name.pnm'), _p('out_$name.pnm'));
      });
    }
  });

  group('encoder battery (byte-identical vs cjpeg)', () {
    // The corpus generation already ran cjpeg with each flag set; encode
    // the same inputs with the library and compare byte-for-byte.
    for (final (name, input, flags) in _encodeCases) {
      test(name, () {
        enc_tool.main([_p(input), _p('enc_$name.jpg'), ...flags]);
        _expectFilesEqual(_p('$name.jpg'), _p('enc_$name.jpg'));
      });
    }
  });

  group('scan-script battery (cjpeg -scans parity)', () {
    // Custom scan scripts: encode must be byte-identical to cjpeg -scans,
    // and decoding the result must be bit-exact vs djpeg.  Sequential
    // multi-scan scripts exercised two previously-dead paths: the jchuff
    // encoder carried a stale cached destination position into the second
    // scan (overwriting its own DHT/SOS markers), and the jdhuff decoder
    // built derived Huffman tables once at init instead of per scan (C
    // builds them in start_pass), so DHTs arriving between scans crashed.
    setUpAll(() {
      File(_p('seq_split.scans')).writeAsStringSync('0;\n1;\n2;\n');
      File(_p('prog_wiz.scans')).writeAsStringSync(
        '# wizard-style progressive: spectral selection + successive\n'
        '# approximation, with commas/dashes as separators\n'
        '0,1,2: 0-0,   0, 1 ;\n'
        '0:     1-2,   0, 2 ;\n'
        '0:     3-5,   0, 2 ;\n'
        '1:     1-63,  0, 1 ;\n'
        '2:     1-63,  0, 1 ;\n'
        '0:     6-9,   0, 2 ;\n'
        '0:     10-63, 0, 2 ;\n'
        '0:     1-63,  2, 1 ;\n'
        '0:     1-63,  1, 0 ;\n'
        '1:     1-63,  1, 0 ;\n'
        '2:     1-63,  1, 0 ;\n'
        '0,1,2: 0-0,   1, 0 ;\n',
      );
      File(_p('ll_split.scans')).writeAsStringSync(
        '# lossless: one scan per component, predictor 1, Pt 0\n'
        '0: 1 0 0 0;\n1: 1 0 0 0;\n2: 1 0 0 0;\n',
      );
    });

    for (final (name, input, script, flags) in [
      ('scans_seq', 'img.ppm', 'seq_split.scans', <String>[]),
      ('scans_seq_opt', 'img.ppm', 'seq_split.scans', ['-optimize']),
      ('scans_seq_dri', 'img.ppm', 'seq_split.scans', ['-restart', '1']),
      ('scans_seq_arith', 'img.ppm', 'seq_split.scans', ['-arithmetic']),
      ('scans_wiz', 'img.ppm', 'prog_wiz.scans', <String>[]),
      ('scans_wiz_arith', 'img.ppm', 'prog_wiz.scans', ['-arithmetic']),
      ('scans_wiz_p12', 'img12L.ppm', 'prog_wiz.scans', ['-precision', '12']),
      ('scans_seq_p12', 'img12L.ppm', 'seq_split.scans', ['-precision', '12']),
      ('scans_ll', 'img.ppm', 'll_split.scans', ['-lossless', '4']),
    ]) {
      test(name, () {
        _run('cjpeg', [
          ...flags,
          '-scans',
          _p(script),
          '-outfile',
          _p('$name.jpg'),
          _p(input),
        ]);
        enc_tool.main([
          _p(input),
          _p('enc_$name.jpg'),
          ...flags,
          '-scans',
          _p(script),
        ]);
        _expectFilesEqual(_p('$name.jpg'), _p('enc_$name.jpg'));
        // Decode side: multi-scan sequential / custom progressive decode.
        _run('djpeg', ['-outfile', _p('ref_$name.pnm'), _p('$name.jpg')]);
        dec16_tool.main([_p('$name.jpg'), _p('out_$name.pnm')]);
        _expectFilesEqual(_p('ref_$name.pnm'), _p('out_$name.pnm'));
      });
    }

    test('invalid script raises JpegError (C parity)', () {
      // AC scan with more than one component: cjpeg errors with
      // "Invalid progressive/lossless parameters at scan script entry 1".
      final cinfo = JpegCompress();
      cinfo.err = jpegStdError();
      jpegCreateCompress(cinfo);
      jpegMemDest(cinfo, 1 << 16);
      cinfo.imageWidth = 8;
      cinfo.imageHeight = 8;
      cinfo.inputComponents = 3;
      cinfo.inColorSpace = JColorSpace.rgb;
      jpegSetDefaults(cinfo);
      cinfo.scanInfo = [
        JpegScanInfo()
          ..compsInScan = 2
          ..componentIndex[0] = 0
          ..componentIndex[1] = 1
          ..ss = 1
          ..se = 63,
      ];
      cinfo.numScans = 1;
      expect(() => jpegStartCompress(cinfo, true), throwsA(isA<JpegError>()));
    });
  });

  group('transform battery (byte-identical vs jpegtran)', () {
    for (final (name, src, flags) in _transformCases) {
      test(name, () {
        _run('jpegtran', [...flags, '-outfile', _p('jt_$name.jpg'), _p(src)]);
        tran_tool.main([_p(src), _p('dt_$name.jpg'), ...flags]);
        _expectFilesEqual(_p('jt_$name.jpg'), _p('dt_$name.jpg'));
      });
    }

    test('drop', () {
      _run('jpegtran', [
        '-drop',
        '+16+16',
        _p('odd.jpg'),
        '-outfile',
        _p('jt_drop.jpg'),
        _p('base420.jpg'),
      ]);
      tran_tool.main([
        _p('base420.jpg'),
        _p('dt_drop.jpg'),
        '-drop',
        '+16+16',
        _p('odd.jpg'),
      ]);
      _expectFilesEqual(_p('jt_drop.jpg'), _p('dt_drop.jpg'));
    });

    test('roll', () {
      if (!haveRoll) {
        markTestSkipped('installed jpegtran predates -roll (needs 3.2+)');
        return;
      }
      _run('jpegtran', [
        '-roll',
        '+24+9',
        '-outfile',
        _p('jt_roll.jpg'),
        _p('base420.jpg'),
      ]);
      tran_tool.main([_p('base420.jpg'), _p('dt_roll.jpg'), '-roll', '+24+9']);
      _expectFilesEqual(_p('jt_roll.jpg'), _p('dt_roll.jpg'));
    });
  });

  group('cmyk/ycck battery', () {
    // cjpeg cannot read 4-component input, so the CMYK corpus is generated
    // by tool/cmyk.dart from a deterministic in-code image.  The encoder
    // and raw-dump decoder were verified byte-identical against a C
    // reference driver (tool/ccmyk.c, built on the no-SIMD 3.2.0 static
    // lib) across the option matrix incl. 12-bit; in-tree we keep the
    // checks that need only PATH tools: djpeg must decode our generated
    // files, and our decppm output (wrppm.c put_cmyk cmyk->rgb double
    // math) must be byte-identical to djpeg's PPM of the same file —
    // which validates encode and decode ends together.  jpegtran
    // transforms of 4-component files must be byte-identical too
    // (-progressive re-encoding also exercises jpegSimpleProgression's
    // generic non-YCbCr script, whose fill_scans port advanced no
    // pointer at all before this battery existed).
    for (final (name, extra) in [
      ('cmyk_base', <String>['cmyk']),
      ('cmyk_prog', ['cmyk', 'prog']),
      ('cmyk_arith', ['cmyk', 'arith']),
      ('ycck_base', <String>['ycck']),
      ('ycck_prog', ['ycck', 'prog']),
      ('ycck_arith', ['ycck', 'arith']),
      ('ycck_dri', ['ycck', 'restart', '2']),
      ('ycck_q10', ['ycck', 'quality', '10']),
      ('ycck_p12', ['ycck', 'precision', '12']),
      ('cmyk_p12_prog', ['cmyk', 'precision', '12', 'prog']),
    ]) {
      test(name, () {
        final odd = name.contains('odd');
        final dims = odd ? ['61', '45'] : ['96', '112'];
        cmyk_tool.main(['enc', _p('$name.jpg'), ...dims, '41', ...extra]);
        _run('djpeg', ['-outfile', _p('ref_$name.ppm'), _p('$name.jpg')]);
        cmyk_tool.main(['decppm', _p('$name.jpg'), _p('out_$name.ppm')]);
        _expectFilesEqual(_p('ref_$name.ppm'), _p('out_$name.ppm'));
      });
    }

    test('ycck_odd', () {
      cmyk_tool.main(['enc', _p('ycck_odd.jpg'), '61', '45', '43', 'ycck']);
      _run('djpeg', ['-outfile', _p('ref_ycck_odd.ppm'), _p('ycck_odd.jpg')]);
      cmyk_tool.main(['decppm', _p('ycck_odd.jpg'), _p('out_ycck_odd.ppm')]);
      _expectFilesEqual(_p('ref_ycck_odd.ppm'), _p('out_ycck_odd.ppm'));
    });

    test('transforms of 4-component files (byte-identical vs jpegtran)', () {
      cmyk_tool.main(['enc', _p('ycck_t.jpg'), '96', '112', '41', 'ycck']);
      _run('jpegtran', [
        '-rotate',
        '90',
        '-outfile',
        _p('jt_ycck.jpg'),
        _p('ycck_t.jpg'),
      ]);
      tran_tool.main([_p('ycck_t.jpg'), _p('dt_ycck.jpg'), '-rotate', '90']);
      _expectFilesEqual(_p('jt_ycck.jpg'), _p('dt_ycck.jpg'));
      _run('jpegtran', [
        '-progressive',
        '-outfile',
        _p('jt_cmyk_pr.jpg'),
        _p('ycck_t.jpg'),
      ]);
      tran_tool.main([_p('ycck_t.jpg'), _p('dt_cmyk_pr.jpg'), '-progressive']);
      _expectFilesEqual(_p('jt_cmyk_pr.jpg'), _p('dt_cmyk_pr.jpg'));
    });
  });

  group('extended pixel formats / RGB565 battery', () {
    // The full matrix (all EXT_* spaces x fancy/merged h2v1+h2v2 x dithered
    // RGB565 x multi-row reads x scaling x 8/12-bit, 236 cases) was
    // verified byte-identical against a C reference driver (tool/cext.c,
    // built on the no-SIMD 3.2.0 static lib) paired with tool/ext.dart.
    // In-tree we keep the checks that need only PATH tools, derived from
    // djpeg references: an extended-format decode must equal the plain
    // RGB/gray djpeg output re-ordered with maxval alpha/X fill (the C
    // routines are the same math with different store offsets), and
    // non-dithered RGB565 must equal the same pixels packed 5-6-5
    // little-endian.  Dithered RGB565 adds to the pre-clamp sums, so it
    // cannot be derived from a djpeg reference and stays with the C-driver
    // battery.  Merged-path cases (nosmooth) pin the jdmrgext.c/jdmrg565.c
    // ports against djpeg -nosmooth references — jdmerge.dart previously
    // routed every extended format through the plain-RGB routine.
    void expectExtDecode(
      String name,
      String jpg,
      String refPnm,
      String space,
      List<String> extra,
    ) {
      ext_tool.main(['dec', _p(jpg), _p('ext_$name.raw'), space, ...extra]);
      _expectBytesEqual(
        _expectedExtDump(_p(refPnm), space),
        File(_p('ext_$name.raw')).readAsBytesSync(),
        'ext_$name',
      );
    }

    // Fancy upsampling (plain upsampler + jdcolor converters), 420 source.
    for (final space in [..._extLayouts.keys, 'rgb565']) {
      test('fancy420_$space', () {
        expectExtDecode(
          'f420_$space',
          'base420.jpg',
          'ref_base420.pnm',
          space,
          space == 'rgb565' ? ['dither', 'none'] : [],
        );
      });
    }

    // Merged upsampling (h2v2 with spare row, h2v1), even and odd dims.
    for (final space in ['extrgb', 'extbgra', 'extxrgb', 'extabgr', 'rgb565']) {
      test('merged420_$space', () {
        expectExtDecode(
          'm420_$space',
          'base420.jpg',
          'ref_ns_base.pnm',
          space,
          [
            'nosmooth',
            if (space == 'rgb565') ...['dither', 'none'],
          ],
        );
      });
    }
    for (final space in ['extbgr', 'extrgba', 'rgb565']) {
      test('merged422_$space', () {
        expectExtDecode('m422_$space', 'base422.jpg', 'ref_ns_422.pnm', space, [
          'nosmooth',
          if (space == 'rgb565') ...['dither', 'none'],
        ]);
      });
    }
    test('merged_odd_dims', () {
      _run('djpeg', [
        '-nosmooth',
        '-outfile',
        _p('ref_ns_odd.pnm'),
        _p('odd.jpg'),
      ]);
      expectExtDecode('modd_extbgra', 'odd.jpg', 'ref_ns_odd.pnm', 'extbgra', [
        'nosmooth',
      ]);
      expectExtDecode('modd_rgb565', 'odd.jpg', 'ref_ns_odd.pnm', 'rgb565', [
        'nosmooth',
        'dither',
        'none',
      ]);
    });

    // Grayscale and RGB JPEG sources (gray->ext and rgb->ext converters).
    for (final space in ['extrgba', 'extbgr', 'rgb565']) {
      test('graysrc_$space', () {
        expectExtDecode(
          'gray_$space',
          'gray.jpg',
          'ref_gray.pnm',
          space,
          space == 'rgb565' ? ['dither', 'none'] : [],
        );
      });
    }
    test('rgbsrc', () {
      _run('cjpeg', ['-rgb', '-outfile', _p('rgbsrc.jpg'), _p('img.ppm')]);
      _run('djpeg', ['-outfile', _p('ref_rgbsrc.pnm'), _p('rgbsrc.jpg')]);
      for (final space in ['extbgrx', 'extargb', 'rgb565']) {
        expectExtDecode(
          'rgbsrc_$space',
          'rgbsrc.jpg',
          'ref_rgbsrc.pnm',
          space,
          space == 'rgb565' ? ['dither', 'none'] : [],
        );
      }
    });

    // 12-bit extended output (fancy and merged), 2-byte BE dumps with
    // 4095 alpha/X fill.
    for (final space in ['extrgb', 'extbgra']) {
      test('p12_fancy_$space', () {
        expectExtDecode(
          'p12f_$space',
          'p12_q85.jpg',
          'ref_p12_q85.pnm',
          space,
          [],
        );
      });
    }
    test('p12_merged_extbgra', () {
      expectExtDecode(
        'p12m_extbgra',
        'p12_q85.jpg',
        'ref_ns_p12.pnm',
        'extbgra',
        ['nosmooth'],
      );
    });

    // Encode from extended-layout input: identical R/G/B with garbage in
    // the alpha/X slots must produce the byte-identical cjpeg output of
    // the plain-RGB equivalent.
    for (final space in _extLayouts.keys) {
      test('enc_$space', () {
        _expectBytesEqual(
          File(_p('base420.jpg')).readAsBytesSync(),
          _encodeExtFromPpm(_p('img.ppm'), space),
          'enc_$space',
        );
      });
    }
    test('enc_gray_target', () {
      _run('cjpeg', [
        '-grayscale',
        '-outfile',
        _p('cjgray.jpg'),
        _p('img.ppm'),
      ]);
      _expectBytesEqual(
        File(_p('cjgray.jpg')).readAsBytesSync(),
        _encodeExtFromPpm(
          _p('img.ppm'),
          'extbgra',
          target: 'gray',
          quality: 75,
        ),
        'enc_gray_target',
      );
    });
    test('enc_rgb_target', () {
      _run('cjpeg', ['-rgb', '-outfile', _p('cjrgb.jpg'), _p('img.ppm')]);
      _expectBytesEqual(
        File(_p('cjrgb.jpg')).readAsBytesSync(),
        _encodeExtFromPpm(_p('img.ppm'), 'extxbgr', target: 'rgb', quality: 75),
        'enc_rgb_target',
      );
    });
    test('enc_p12_extbgra', () {
      _expectBytesEqual(
        File(_p('p12_q85.jpg')).readAsBytesSync(),
        _encodeExtFromPpm(_p('img12L.ppm'), 'extbgra', precision: 12),
        'enc_p12_extbgra',
      );
    });
  });

  group('buffered-image battery', () {
    // Every output pass was verified byte-exact against a C driver built
    // from the libjpeg-turbo 3.2.0 sources (see TODO.md); in-tree we check
    // the invariants that need no extra native tooling.  The absorb-all
    // schedule renders every pass from the final coefficients while the
    // incremental schedule renders each scan as it arrives (matching C),
    // so only the final passes are comparable across schedules — and both
    // must equal djpeg's plain decode of the same file.
    for (final (name, scans) in [
      ('base420', 1),
      ('prog', 10),
      ('arithprog', 10),
      ('driprog', 10),
    ]) {
      test(name, () {
        dec_buf.main([_p('$name.jpg'), _p('buf_$name')]);
        dec_buf.main([_p('$name.jpg'), _p('bufinc_$name'), '-inc']);
        for (int p = 1; p <= scans; p++) {
          final pp = p.toString().padLeft(2, '0');
          expect(
            File(_p('buf_${name}_p$pp.pnm')).existsSync(),
            isTrue,
            reason: 'missing output pass $p',
          );
          expect(
            File(_p('bufinc_${name}_p$pp.pnm')).existsSync(),
            isTrue,
            reason: 'missing incremental output pass $p',
          );
        }
        expect(
          File(
            _p('buf_${name}_p${(scans + 1).toString().padLeft(2, '0')}.pnm'),
          ).existsSync(),
          isFalse,
          reason: 'unexpected extra output pass',
        );
        final last = scans.toString().padLeft(2, '0');
        _expectFilesEqual(_p('ref_$name.pnm'), _p('buf_${name}_p$last.pnm'));
        _expectFilesEqual(_p('ref_$name.pnm'), _p('bufinc_${name}_p$last.pnm'));
      });
    }

    test('external colormap switch (jpegNewColormap)', () {
      // No native driver reaches this path (djpeg has no buffered mode),
      // so verify the invariant: on a single-scan file each buffered
      // output pass renders from the same final coefficients, so a pass
      // mapped through an external colormap must equal the plain
      // external-quant decode with that map — including after swapping
      // maps between passes with jpegNewColormap (which must reset the
      // quantizer's cached inverse colormap).
      dec_quant.main([
        _p('base420.jpg'),
        _p('nc_plain32.ppm'),
        'map',
        _p('cmap32.ppm'),
      ]);
      dec_quant.main([
        _p('base420.jpg'),
        _p('nc_plain256.ppm'),
        'map',
        _p('cmap256.ppm'),
      ]);

      final jpeg = File(_p('base420.jpg')).readAsBytesSync();
      final cinfo = JpegDecompress();
      cinfo.err = jpegStdError();
      jpegCreateDecompress(cinfo, jpegLibVersion, 0);
      jpegMemSrc(cinfo, jpeg);
      jpegReadHeader(cinfo, true);
      cinfo.bufferedImage = true;
      cinfo.quantizeColors = true;
      dec_quant.readColorMap(cinfo, File(_p('cmap32.ppm')).readAsBytesSync());
      expect(jpegStartDecompress(cinfo), isTrue);

      Uint8List renderPass() {
        final w = cinfo.outputWidth, h = cinfo.outputHeight;
        final pixels = Uint8List(w * h * 3);
        final r = List<int>.filled(w, 0);
        int row = 0;
        while (cinfo.outputScanline < h) {
          jpegReadScanlines(cinfo, [r], 1);
          final cmap = cinfo.colormap!;
          for (int i = 0; i < w; i++) {
            for (int c = 0; c < 3; c++) {
              pixels[(row * w + i) * 3 + c] = cmap[c][r[i]];
            }
          }
          row++;
        }
        return pixels;
      }

      expect(jpegStartOutput(cinfo, 1), isTrue);
      final pass1 = renderPass();
      expect(jpegFinishOutput(cinfo), isTrue);

      dec_quant.readColorMap(cinfo, File(_p('cmap256.ppm')).readAsBytesSync());
      jpegNewColormap(cinfo);
      expect(jpegStartOutput(cinfo, 1), isTrue);
      final pass2 = renderPass();
      expect(jpegFinishOutput(cinfo), isTrue);
      expect(jpegFinishDecompress(cinfo), isTrue);
      jpegDestroyDecompress(cinfo);

      Uint8List pnmBody(String path) {
        final b = File(path).readAsBytesSync();
        int nl = 0, i = 0;
        while (nl < 3) {
          if (b[i++] == 0x0A) nl++;
        }
        return Uint8List.sublistView(b, i);
      }

      expect(pass1, equals(pnmBody(_p('nc_plain32.ppm'))));
      expect(pass2, equals(pnmBody(_p('nc_plain256.ppm'))));
    });
  });

  group('streaming source battery (suspension)', () {
    // Chunk-fed suspending source: output must be byte-identical to the
    // djpeg reference (equivalently, to the mem-src decode).
    for (final (name, chunk) in [
      ('base420', 1),
      ('base420', 4096),
      ('prog', 7),
      ('gray', 1),
      ('odd', 1),
      ('dri', 1),
      ('drib', 3),
      ('driprog', 7),
      ('ll1', 7),
      ('lldri', 3),
      ('ll16', 7),
      ('p12_q85', 7),
    ]) {
      test('${name}_chunk$chunk', () {
        final rc = dec_stream.runMain([
          _p('$name.jpg'),
          _p('st_${name}_c$chunk.pnm'),
          '-chunk',
          '$chunk',
        ]);
        expect(rc, 0);
        _expectFilesEqual(_p('ref_$name.pnm'), _p('st_${name}_c$chunk.pnm'));
      });
    }

    test('truncated stream (best-effort parity)', () {
      // Feeding a prefix and signalling end-of-stream must decode exactly
      // like a mem-src decode of a truncated file of the same prefix.
      final half = File(_p('base420.jpg')).lengthSync() ~/ 2;
      final rc = dec_stream.runMain([
        _p('base420.jpg'),
        _p('st_trunc.pnm'),
        '-chunk',
        '11',
        '-limit',
        '$half',
      ]);
      expect(rc, 0);
      _expectFilesEqual(_p('ref_trunc_base.pnm'), _p('st_trunc.pnm'));
    });

    test('buffered-image over streaming source', () {
      // Compare each schedule against its mem-src counterpart from the
      // buffered-image battery (absorb-all and incremental render
      // intermediate passes differently, so they are separate references).
      final rc = dec_stream.runMain([
        _p('prog.jpg'),
        _p('st_buf'),
        '-bufimage',
        '-chunk',
        '17',
      ]);
      expect(rc, 0);
      final rc2 = dec_stream.runMain([
        _p('prog.jpg'),
        _p('st_bufinc'),
        '-bufinc',
        '-chunk',
        '17',
      ]);
      expect(rc2, 0);
      for (int p = 1; p <= 10; p++) {
        final pp = p.toString().padLeft(2, '0');
        _expectFilesEqual(_p('buf_prog_p$pp.pnm'), _p('st_buf_p$pp.pnm'));
        _expectFilesEqual(_p('bufinc_prog_p$pp.pnm'), _p('st_bufinc_p$pp.pnm'));
      }
    });

    test('arithmetic cannot suspend (C parity)', () {
      // jdarith.c has no suspension support: ERREXIT(JERR_CANT_SUSPEND).
      final rc = dec_stream.runMain([
        _p('arith.jpg'),
        _p('st_arith.pnm'),
        '-chunk',
        '64',
      ]);
      expect(rc, 3);
    });

    test('saved markers resume incrementally (ICC over 1-byte chunks)', () {
      // The 150 KB profile spans three APP2 chunks; chunk=1 suspends
      // saveMarkerReal on nearly every byte, exercising the C bytes_read
      // resume path (mem-src extraction of the same file is the control).
      final rcMem = icc_tool.runMain([_p('icc.jpg'), _p('icc_mem.bin')]);
      expect(rcMem, 0);
      _expectFilesEqual(_p('icc.bin'), _p('icc_mem.bin'));
      final rcSt = icc_tool.runMain([
        _p('icc.jpg'),
        _p('icc_st.bin'),
        '-chunk',
        '1',
      ]);
      expect(rcSt, 0);
      _expectFilesEqual(_p('icc.bin'), _p('icc_st.bin'));
    });
  });
}
