/*
 * jerror_sink_io.dart
 *
 * Native implementation of the diagnostic sink used by jerror.dart.
 *
 * Selected by conditional import when `dart:io` is available, so trace,
 * warning, and error messages keep going to stderr exactly as `output_message`
 * does in jerror.c.
 *
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 */

import 'dart:io';

/// Write a JPEG diagnostic message to stderr (jerror.c parity).
void writeDiagnostic(String message) => stderr.writeln(message);
