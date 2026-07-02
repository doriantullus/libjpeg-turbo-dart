/*
 * jstream_src.dart
 *
 * Suspending (streaming) source manager for JPEG decompression.
 *
 * The C library has no equivalent module: C applications that stream data
 * write their own source manager whose fill_input_buffer returns FALSE to
 * suspend the decompressor (see libjpeg.txt, "I/O suspension").  This module
 * provides that pattern as a reusable Dart API: bytes are pushed in with
 * [JpegStreamSrc.addBytes] as they arrive (e.g. from a network socket), and
 * any decompression call that runs out of data suspends (jpegReadHeader
 * returns [jpegSuspended], jpegStartDecompress/jpegFinishDecompress return
 * false, jpegReadScanlines returns 0 rows).  Re-call the suspended API after
 * pushing more bytes.
 *
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 */

import 'dart:typed_data';
import 'jpeglib.dart' hide JpegErrorMgr;
import 'jerror.dart';
import 'jdmarker.dart' show jpegResyncToRestart;

/// A push-style suspending source manager.
///
/// Create with [jpegStreamSrc], then alternate between pushing data with
/// [addBytes] and calling the (suspendable) decompression APIs.  Call [end]
/// when no more data will arrive; further reads past the pushed bytes then
/// behave like [jpegMemSrc] on a truncated file (a warning is emitted and a
/// fake EOI marker is inserted so the decoder can produce a best-effort
/// image).
class JpegStreamSrc {
  JpegStreamSrc._(this._cinfo);

  final JpegDecompress _cinfo;
  final JpegSourceMgr src = JpegSourceMgr();

  /// Backing window.  Consumed bytes are compacted away on the next
  /// [addBytes], so memory use is bounded by the decoder's look-behind
  /// (at most the current entropy-coded segment position rewind, which
  /// never reaches behind src.nextInputByte) plus unread data.
  Uint8List _buf = Uint8List(64 * 1024);

  /// Number of valid bytes in [_buf].
  int _valid = 0;

  /// Bytes requested via skipInputData that have not arrived yet.
  int _pendingSkip = 0;

  bool _ended = false;

  /// Push newly arrived bytes to the decoder.  Must not be called after
  /// [end].
  void addBytes(List<int> bytes) {
    assert(!_ended, 'addBytes after end()');
    // Compact: everything before src.nextInputByte has been consumed and
    // can never be re-read (the decoder only rewinds to positions it has
    // published in src.nextInputByte).
    final int start = src.nextInputByte;
    if (start > 0) {
      _buf.setRange(0, _valid - start, _buf, start);
      _valid -= start;
      src.nextInputByte = 0;
    }
    if (_valid + bytes.length > _buf.length) {
      int newLen = _buf.length * 2;
      while (newLen < _valid + bytes.length) {
        newLen *= 2;
      }
      final nbuf = Uint8List(newLen);
      nbuf.setRange(0, _valid, _buf);
      _buf = nbuf;
      src.buffer = _buf;
    }
    _buf.setRange(_valid, _valid + bytes.length, bytes);
    _valid += bytes.length;

    // Satisfy any outstanding skip request first.
    if (_pendingSkip > 0) {
      final int avail = _valid - src.nextInputByte;
      final int n = _pendingSkip < avail ? _pendingSkip : avail;
      src.nextInputByte += n;
      _pendingSkip -= n;
    }
    src.bytesInBuffer = _valid - src.nextInputByte;
  }

  /// Signal that no more data will arrive.  If the decoder still needs
  /// data after this, it gets a fake EOI (truncated-file best-effort
  /// semantics, as with jpegMemSrc).
  void end() {
    _ended = true;
  }

  void _init() {
    src.initSource = (JpegDecompress c) {
      // Data may have been pushed before the decompressor started; keep it.
    };

    src.fillInputBuffer = (JpegDecompress c) {
      // A suspending source must never grow the window from within fill:
      // when fill is called, src.nextInputByte/bytesInBuffer describe the
      // decoder's BACKTRACK point, not its working position (the entropy
      // decoder reads ahead through local state).  Returning true here
      // would make the decoder reload from the backtrack point mid-MCU and
      // decode bytes twice.  New data is exposed only in [addBytes], which
      // runs between decompression calls.  (See libjpeg.txt, "I/O
      // suspension".)
      if (_ended) {
        // Truncated stream: emit warning and insert a fake EOI so the
        // decompressor can produce a best-effort image (as jpegMemSrc).
        warnms(c, JMessageCode.jwrnJpegEof);
        _pendingSkip = 0;
        src.buffer = Uint8List.fromList([0xFF, 0xD9]);
        src.nextInputByte = 0;
        src.bytesInBuffer = 2;
        return true;
      }
      return false; // suspend
    };

    src.skipInputData = (JpegDecompress c, int numBytes) {
      if (numBytes <= 0) return;
      if (numBytes <= src.bytesInBuffer) {
        src.nextInputByte += numBytes;
        src.bytesInBuffer -= numBytes;
      } else {
        // Not all here yet: consume what we have and remember the rest;
        // the deficit is satisfied as new bytes arrive (skip_input_data
        // has no suspension return, per the C API contract).
        _pendingSkip = numBytes - src.bytesInBuffer;
        src.nextInputByte += src.bytesInBuffer;
        src.bytesInBuffer = 0;
      }
    };

    src.resyncToRestart = jpegResyncToRestart; // use default method

    src.termSource = (JpegDecompress c) {
      // Nothing to do.
    };

    src.buffer = _buf;
    src.nextInputByte = 0;
    src.bytesInBuffer = 0;
    _cinfo.src = src;
  }
}

/// Install a suspending streaming source on [cinfo] and return its
/// controller.  Push data with [JpegStreamSrc.addBytes]; signal end of
/// stream with [JpegStreamSrc.end].
JpegStreamSrc jpegStreamSrc(JpegDecompress cinfo) {
  final s = JpegStreamSrc._(cinfo);
  s._init();
  return s;
}
