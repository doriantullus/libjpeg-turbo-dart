/*
 * jerror_sink_web.dart
 *
 * Web implementation of the diagnostic sink used by jerror.dart.
 *
 * Selected by conditional import when `dart:io` is unavailable (dart2js and
 * dart2wasm). There is no stderr on the web, so messages go to the console
 * instead; `stderr.writeln` would throw `UnsupportedError` and mask the
 * [JpegError] that `error_exit` is in the middle of raising.
 *
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 */

/// Write a JPEG diagnostic message to the browser console.
void writeDiagnostic(String message) => print(message);
