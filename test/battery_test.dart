// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// and LICENSE.md files.

/*
 * battery_test.dart
 *
 * The cross-validation batteries, self-contained: a deterministic corpus
 * is synthesized and compressed with cjpeg at setup, then
 *
 *  1. decode battery  — library output must be bit-exact vs djpeg
 *     (baseline/progressive/arithmetic/lossless 8..16-bit, DRI, odd
 *     dims, all subsamplings, truncated/corrupt, N/8 scaling, -nosmooth,
 *     color quantization),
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

import 'package:test/test.dart';

import '../tool/dec_all.dart' as dec_all;
import '../tool/dec_buf.dart' as dec_buf;
import '../tool/dec_quant.dart' as dec_quant;
import '../tool/dec_stream.dart' as dec_stream;
import '../tool/enc.dart' as enc_tool;
import '../tool/tran.dart' as tran_tool;

// ============================================================
// Native tool discovery
// ============================================================

bool _haveTool(String name) {
  try {
    Process.runSync(name, ['-version'], stdoutEncoding: null,
        stderrEncoding: null);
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
  ];
  for (final n in [1, 3, 8, 11, 16]) {
    cases.add(('scale${n}b', 'base420.jpg', 's$n', ['-scale', '$n/8']));
    cases.add(('scale${n}p', 'prog.jpg', 's$n', ['-scale', '$n/8']));
  }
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
];

void main() {
  if (!_haveTools) {
    test('native cross-validation batteries', () {},
        skip: 'djpeg/cjpeg/jpegtran not found on PATH');
    return;
  }

  // Probe once whether the installed jpegtran supports -roll (3.2+).
  late final bool haveRoll;

  setUpAll(() {
    _tmp = Directory.systemTemp.createTempSync('ljt_battery_');

    // Source images (deterministic).
    File(_p('img.ppm')).writeAsBytesSync(_makePnm(96, 112, 3, 255, 7));
    File(_p('odd.ppm')).writeAsBytesSync(_makePnm(61, 45, 3, 255, 11));
    File(_p('tiny.ppm')).writeAsBytesSync(_makePnm(3, 2, 3, 255, 13));
    File(_p('gray.pgm')).writeAsBytesSync(_makePnm(80, 64, 1, 255, 17));
    File(_p('img12.ppm')).writeAsBytesSync(_makePnm(32, 24, 3, 4095, 19));
    File(_p('img16.ppm')).writeAsBytesSync(_makePnm(24, 16, 3, 65535, 23));

    // Corpus JPEGs via cjpeg.
    for (final (name, input, flags) in _corpus) {
      _run('cjpeg', [...flags, '-outfile', _p('$name.jpg'), _p(input)]);
    }

    // Truncated and corrupt variants (deterministic).
    final base = File(_p('base420.jpg')).readAsBytesSync();
    final prog = File(_p('prog.jpg')).readAsBytesSync();
    File(_p('trunc_base.jpg')).writeAsBytesSync(base.sublist(0, base.length ~/ 2));
    File(_p('trunc_prog30.jpg'))
        .writeAsBytesSync(prog.sublist(0, (prog.length * 3) ~/ 10));
    File(_p('trunc_prog70.jpg'))
        .writeAsBytesSync(prog.sublist(0, (prog.length * 7) ~/ 10));
    final corrupt = Uint8List.fromList(prog);
    corrupt[(corrupt.length * 6) ~/ 10] ^= 0x55;
    File(_p('corrupt.jpg')).writeAsBytesSync(corrupt);

    // djpeg references + one batched run of the library decoder.
    final manifest = StringBuffer();
    for (final (name, jpg, mode, flags) in _decodeCases()) {
      _run('djpeg', [...flags, '-outfile', _p('ref_$name.pnm'), _p(jpg)],
          allowFail: true); // truncated/corrupt exit nonzero, output is kept
      manifest.writeln('${_p('out_$name.pnm')} $mode ${_p(jpg)}');
    }
    File(_p('manifest.txt')).writeAsStringSync(manifest.toString());
    dec_all.main([_p('manifest.txt')]);

    final probe = Process.runSync('jpegtran',
        ['-roll', '+1+1', '-outfile', _p('rollprobe.jpg'), _p('base420.jpg')]);
    haveRoll = probe.exitCode == 0;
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
      ('quant16_nodither', ['-colors', '16', '-dither', 'none'],
          ['16', 'none']),
    ]) {
      test(name, () {
        _run('djpeg', [...flags, '-outfile', _p('ref_$name.ppm'), _p('base420.jpg')]);
        dec_quant.main([_p('base420.jpg'), _p('out_$name.ppm'), ...quantArgs]);
        _expectFilesEqual(_p('ref_$name.ppm'), _p('out_$name.ppm'));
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
        '-drop', '+16+16', _p('odd.jpg'),
        '-outfile', _p('jt_drop.jpg'), _p('base420.jpg'),
      ]);
      tran_tool.main(
          [_p('base420.jpg'), _p('dt_drop.jpg'), '-drop', '+16+16', _p('odd.jpg')]);
      _expectFilesEqual(_p('jt_drop.jpg'), _p('dt_drop.jpg'));
    });

    test('roll', () {
      if (!haveRoll) {
        markTestSkipped('installed jpegtran predates -roll (needs 3.2+)');
        return;
      }
      _run('jpegtran', [
        '-roll', '+24+9',
        '-outfile', _p('jt_roll.jpg'), _p('base420.jpg'),
      ]);
      tran_tool.main(
          [_p('base420.jpg'), _p('dt_roll.jpg'), '-roll', '+24+9']);
      _expectFilesEqual(_p('jt_roll.jpg'), _p('dt_roll.jpg'));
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
          expect(File(_p('buf_${name}_p$pp.pnm')).existsSync(), isTrue,
              reason: 'missing output pass $p');
          expect(File(_p('bufinc_${name}_p$pp.pnm')).existsSync(), isTrue,
              reason: 'missing incremental output pass $p');
        }
        expect(File(_p('buf_${name}_p${(scans + 1).toString().padLeft(2, '0')}.pnm')).existsSync(),
            isFalse, reason: 'unexpected extra output pass');
        final last = scans.toString().padLeft(2, '0');
        _expectFilesEqual(_p('ref_$name.pnm'), _p('buf_${name}_p$last.pnm'));
        _expectFilesEqual(_p('ref_$name.pnm'), _p('bufinc_${name}_p$last.pnm'));
      });
    }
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
    ]) {
      test('${name}_chunk$chunk', () {
        final rc = dec_stream.runMain([
          _p('$name.jpg'), _p('st_${name}_c$chunk.pnm'), '-chunk', '$chunk',
        ]);
        expect(rc, 0);
        _expectFilesEqual(
            _p('ref_$name.pnm'), _p('st_${name}_c$chunk.pnm'));
      });
    }

    test('truncated stream (best-effort parity)', () {
      // Feeding a prefix and signalling end-of-stream must decode exactly
      // like a mem-src decode of a truncated file of the same prefix.
      final half = File(_p('base420.jpg')).lengthSync() ~/ 2;
      final rc = dec_stream.runMain([
        _p('base420.jpg'), _p('st_trunc.pnm'),
        '-chunk', '11', '-limit', '$half',
      ]);
      expect(rc, 0);
      _expectFilesEqual(_p('ref_trunc_base.pnm'), _p('st_trunc.pnm'));
    });

    test('buffered-image over streaming source', () {
      // Compare each schedule against its mem-src counterpart from the
      // buffered-image battery (absorb-all and incremental render
      // intermediate passes differently, so they are separate references).
      final rc = dec_stream.runMain(
          [_p('prog.jpg'), _p('st_buf'), '-bufimage', '-chunk', '17']);
      expect(rc, 0);
      final rc2 = dec_stream.runMain(
          [_p('prog.jpg'), _p('st_bufinc'), '-bufinc', '-chunk', '17']);
      expect(rc2, 0);
      for (int p = 1; p <= 10; p++) {
        final pp = p.toString().padLeft(2, '0');
        _expectFilesEqual(_p('buf_prog_p$pp.pnm'), _p('st_buf_p$pp.pnm'));
        _expectFilesEqual(
            _p('bufinc_prog_p$pp.pnm'), _p('st_bufinc_p$pp.pnm'));
      }
    });

    test('arithmetic cannot suspend (C parity)', () {
      // jdarith.c has no suspension support: ERREXIT(JERR_CANT_SUSPEND).
      final rc = dec_stream.runMain(
          [_p('arith.jpg'), _p('st_arith.pnm'), '-chunk', '64']);
      expect(rc, 3);
    });
  });
}