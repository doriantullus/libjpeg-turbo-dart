/*
 * tjutil.dart
 *
 * Dart port of tjutil.h and tjutil.c
 * TurboJPEG utility helpers used by the TurboJPEG API wrapper.
 *
 * Copyright (C) 2011, 2019, 2022 D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions are met:
 *
 * - Redistributions of source code must retain the above copyright notice,
 *   this list of conditions and the following disclaimer.
 * - Redistributions in binary form must reproduce the above copyright notice,
 *   this list of conditions and the following disclaimer in the documentation
 *   and/or other materials provided with the distribution.
 * - Neither the name of the libjpeg-turbo Project nor the names of its
 *   contributors may be used to endorse or promote products derived from this
 *   software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS",
 * AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
 * IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE
 * ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT HOLDERS OR CONTRIBUTORS BE
 * LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR
 * CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF
 * SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN
 * CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
 * ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
 * POSSIBILITY OF SUCH DAMAGE.
 */

/// Return the smaller of [a] and [b].
int tjMin(int a, int b) => a < b ? a : b;

/// Return the larger of [a] and [b].
int tjMax(int a, int b) => a > b ? a : b;

/// Pad [v] up to the nearest multiple of [p].
///
/// [p] must be a power of two.
int tjPad(int v, int p) => (v + p - 1) & ~(p - 1);

/// Returns `true` if [x] is a power of two.
bool tjIsPow2(int x) => (x & (x - 1)) == 0;

/// Current wall-clock time in seconds.
///
/// This is a Dart-native reimplementation of the C `getTime()` helper.
double tjGetTime() {
  return DateTime.now().millisecondsSinceEpoch / 1000.0;
}
