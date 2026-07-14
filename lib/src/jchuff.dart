// jchuff.dart
//
// Dart port of jchuff.c (baseline sequential Huffman encoder).
//
// This file was part of the Independent JPEG Group's software:
// Copyright (C) 1991-1997, Thomas G. Lane.
// Lossless JPEG Modifications:
// Copyright (C) 1999, Ken Murchison.
// libjpeg-turbo Modifications:
// Copyright (C) 2009-2011, 2014-2016, 2018-2026, D. R. Commander.
// Copyright (C) 2015, Matthieu Darbois.
// Copyright (C) 2018, Matthias Räncker.
// Copyright (C) 2020, Arm Limited.
// Copyright (C) 2022, Felix Hanau.
// Dart port:
// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// file.
//
// This file contains Huffman entropy encoding routines.
//
// Much of the complexity here has to do with supporting output suspension.
// If the data destination module demands suspension, we want to be able to
// back up to the start of the current MCU.  To do this, we copy state
// variables into local working storage, and update them back to the
// permanent JPEG objects only upon successful completion of an MCU.
//
// NOTE: All referenced figures are from
// Recommendation ITU-T T.81 (1992) | ISO/IEC 10918-1:1994.

import 'dart:typed_data';

import 'jpeglib.dart';
import 'jutils.dart';
import 'jhuff_common.dart';
import 'jmemmgr.dart' show jpegAllocHuffTable;

// ============================================================
// c_derived_tbl — derived encoding table
// ============================================================

/// Derived data constructed for each Huffman table (encoder side).
///
/// `ehufco[symbol]` gives the Huffman code for [symbol], and `ehufsi[symbol]`
/// gives the code length in bits.  If no code has been allocated for a
/// symbol, `ehufsi[symbol]` is 0.
class CDerivedTbl {
  /// Huffman code for each symbol (0..255).
  final Int32List ehufco;

  /// Length of code for each symbol (0..255), or 0 if no code.
  final Int32List ehufsi;

  CDerivedTbl() : ehufco = Int32List(256), ehufsi = Int32List(256);
}

// ============================================================
// savable_state — bit buffer & DC state at start of MCU
// ============================================================

/// State that changes within an MCU but must not be updated permanently
/// until we complete the MCU.
class SavableState {
  /// Current bit accumulation buffer.
  int putBuffer = 0;

  /// Number of bits available in [putBuffer] (i.e. free for new bits).
  int freeBits = bitBufSize;

  /// Last DC coefficient for each component.
  final List<int> lastDcVal;

  SavableState() : lastDcVal = List<int>.filled(maxCompsInScan, 0);

  /// Create a copy of this state.
  SavableState copy() {
    final s = SavableState();
    s.putBuffer = putBuffer;
    s.freeBits = freeBits;
    for (var i = 0; i < maxCompsInScan; i++) {
      s.lastDcVal[i] = lastDcVal[i];
    }
    return s;
  }

  /// Copy values from [other].
  void setFrom(SavableState other) {
    putBuffer = other.putBuffer;
    freeBits = other.freeBits;
    for (var i = 0; i < maxCompsInScan; i++) {
      lastDcVal[i] = other.lastDcVal[i];
    }
  }
}

// ============================================================
// working_state — working state while writing an MCU
// ============================================================

/// Output buffer callback type.  Called when the output buffer is full.
/// Should return `true` on success, `false` if suspension is requested.
/// The callback is responsible for providing a fresh buffer and updating
/// [output], [outputOffset], [freeInBuffer].
typedef DumpBufferCallback = bool Function();

/// Working state while writing an MCU.  Contains all the fields needed by
/// the encoding subroutines.
class WorkingState {
  /// Output byte buffer.
  List<int> output;

  /// Current write position in [output].
  int outputOffset;

  /// Number of byte spaces remaining in [output].
  int freeInBuffer;

  /// Current bit buffer & DC state.
  final SavableState cur = SavableState();

  /// Called when the output buffer is full.  Returns `false` to suspend.
  DumpBufferCallback? dumpBuffer;

  /// Additional data precision (typically 8).
  int dataPrecision = 8;

  /// Whether lossless mode is active (affects DC symbol range).
  bool lossless = false;

  WorkingState(this.output, this.outputOffset, this.freeInBuffer);
}

// ============================================================
// jpeg_make_c_derived_tbl — compute derived encoding values
// ============================================================

/// Compute the derived values for a Huffman table (encoder side).
///
/// This routine also performs some validation checks on the table.
///
/// [isDC] — true for a DC table, false for an AC table.
/// [htbl] — the input Huffman table definition.
/// [dtbl] — (optional) existing derived table to fill in; a new one is
/// allocated if null.
///
/// Throws [ArgumentError] on invalid tables.
CDerivedTbl jpegMakeCDerivedTbl(bool isDC, JHuffTbl htbl, {CDerivedTbl? dtbl}) {
  final d = dtbl ?? CDerivedTbl();

  // Figure C.1: make table of Huffman code length for each symbol.
  final huffsize = List<int>.filled(257, 0);
  var p = 0;
  for (var l = 1; l <= 16; l++) {
    final i = htbl.bits[l];
    if (i < 0 || p + i > 256) {
      throw ArgumentError('Invalid Huffman table (bits overrun)');
    }
    for (var j = 0; j < i; j++) {
      huffsize[p++] = l;
    }
  }
  huffsize[p] = 0;
  final lastp = p;

  // Figure C.2: generate the codes themselves.
  // We also validate that the counts represent a legal Huffman code tree.
  final huffcode = List<int>.filled(257, 0);
  var code = 0;
  var si = huffsize[0];
  p = 0;
  while (huffsize[p] != 0) {
    while (huffsize[p] == si) {
      huffcode[p++] = code;
      code++;
    }
    // code is now 1 more than the last code used for codelength si; but
    // it must still fit in si bits, since no code is allowed to be all ones.
    if (code >= (1 << si)) {
      throw ArgumentError('Invalid Huffman table (code overflow)');
    }
    code <<= 1;
    si++;
  }

  // Figure C.3: generate encoding tables.
  // These are code and size indexed by symbol value.
  // Set all codeless symbols to have code length 0; this lets us detect
  // duplicate VAL entries here, and later allows emitBits to detect any
  // attempt to emit such symbols.
  for (var i = 0; i < 256; i++) {
    d.ehufco[i] = 0;
    d.ehufsi[i] = 0;
  }

  // Check for out-of-range and duplicated VAL entries.
  // We allow 0..255 for AC symbols but only 0..15 for DC in lossy mode
  // and 0..16 for DC in lossless mode.
  final maxSymbol = isDC ? 15 : 255;

  for (p = 0; p < lastp; p++) {
    final i = htbl.huffval[p];
    if (i < 0 || i > maxSymbol || d.ehufsi[i] != 0) {
      throw ArgumentError('Invalid Huffman table (bad/duplicate symbol)');
    }
    d.ehufco[i] = huffcode[p];
    d.ehufsi[i] = huffsize[p];
  }

  return d;
}

// ============================================================
// emit_byte / emit_byte_stuffed — emit bytes to the output
// ============================================================

/// Emit a single byte to the output buffer **without** byte stuffing.
///
/// This corresponds to the C `emit_byte()` macro, used for marker bytes
/// (e.g. restart markers) where 0xFF should NOT be followed by 0x00.
///
/// Returns `true` on success, `false` if the buffer callback requests
/// suspension.
bool emitByte(WorkingState state, int val) {
  state.output[state.outputOffset++] = val & 0xFF;
  state.freeInBuffer--;
  if (state.freeInBuffer == 0) {
    if (state.dumpBuffer == null || !state.dumpBuffer!()) {
      return false;
    }
  }
  return true;
}

/// Emit a single byte to the output buffer **with** byte stuffing.
///
/// This corresponds to the C `EMIT_BYTE()` macro, used for compressed
/// data bytes where 0xFF must be followed by a 0x00 stuffing byte.
///
/// Returns `true` on success, `false` if the buffer callback requests
/// suspension.
bool emitByteStuffed(WorkingState state, int val) {
  final b = val & 0xFF;
  state.output[state.outputOffset++] = b;
  state.freeInBuffer--;
  if (state.freeInBuffer == 0) {
    if (state.dumpBuffer == null || !state.dumpBuffer!()) {
      return false;
    }
  }
  // 0xFF must be followed by 0x00 (byte stuffing).
  if (b == 0xFF) {
    state.output[state.outputOffset++] = 0x00;
    state.freeInBuffer--;
    if (state.freeInBuffer == 0) {
      if (state.dumpBuffer == null || !state.dumpBuffer!()) {
        return false;
      }
    }
  }
  return true;
}

// ============================================================
// flush_bits — flush remaining bits in the buffer
// ============================================================

/// Flush remaining bits in the bit buffer to the output, padding the
/// final partial byte with 1-bits.
///
/// Returns `true` on success, `false` on suspension.
bool flushBits(WorkingState state) {
  var putBits = bitBufSize - state.cur.freeBits;
  final putBuffer = state.cur.putBuffer;

  while (putBits >= 8) {
    putBits -= 8;
    final b = (putBuffer >> putBits) & 0xFF;
    if (!emitByteStuffed(state, b)) return false;
  }
  if (putBits > 0) {
    // Fill partial byte with ones.
    final b = ((putBuffer << (8 - putBits)) | (0xFF >> putBits)) & 0xFF;
    if (!emitByteStuffed(state, b)) return false;
  }

  // Reset bit buffer to empty.
  state.cur.putBuffer = 0;
  state.cur.freeBits = bitBufSize;

  return true;
}

// ============================================================
// emit_bits — insert code into the bit buffer
// ============================================================

/// Insert [code] of [size] bits into the bit buffer, flushing as needed.
///
/// This is a port of the PUT_BITS / PUT_AND_FLUSH macro logic.  When the
/// buffer overflows, its entire contents are emitted (with 0xFF byte
/// stuffing) and the remaining bits of [code] are placed in the empty
/// buffer.
///
/// Returns `true` on success, `false` on suspension.
bool emitBits(WorkingState state, int code, int size) {
  // We work with local copies for speed.
  var putBuffer = state.cur.putBuffer;
  var freeBits = state.cur.freeBits;

  freeBits -= size;
  if (freeBits < 0) {
    // PUT_AND_FLUSH: fill buffer to capacity, flush, put remaining bits in.
    // put_buffer = (put_buffer << (size + free_bits)) | (code >> -free_bits)
    // Note: free_bits is negative, so -free_bits is positive and gives
    // the number of bits from `code` that remain after filling the buffer.
    final shift = size + freeBits; // size - |freeBits|
    putBuffer = ((putBuffer << shift) | (code >> -freeBits)) & bitBufMask;

    // Flush the full 64-bit (8-byte) buffer.
    for (var i = 0; i < 8; i++) {
      final shift2 = bitBufSize - 8 - i * 8;
      final b = (putBuffer >> shift2) & 0xFF;
      if (!emitByteStuffed(state, b)) {
        state.cur.putBuffer = putBuffer;
        state.cur.freeBits = freeBits + bitBufSize;
        return false;
      }
    }

    freeBits += bitBufSize;
    // The leftover bits of code go at the bottom of the empty buffer
    // (matching the else branch convention: used bits at low-order positions,
    // freeBits counts free high-order positions).
    final leftover = bitBufSize - freeBits; // == -old_freeBits
    putBuffer = code & ((1 << leftover) - 1);
  } else {
    putBuffer = ((putBuffer << size) | code) & bitBufMask;
  }

  state.cur.putBuffer = putBuffer;
  state.cur.freeBits = freeBits;
  return true;
}

// ============================================================
// encode_one_block — encode a single 8x8 DCT block
// ============================================================

/// Encode a single block's worth of Huffman-coded coefficients.
///
/// [block] — 64 DCT coefficients in natural order.
/// [lastDcVal] — previous DC value for this component (for differencing).
/// [dctbl] — derived DC Huffman table.
/// [actbl] — derived AC Huffman table.
/// [state] — working state (updated in place).
///
/// Returns `true` on success, `false` on suspension.
/// Flush the full 64-bit put buffer to the output with 0xFF byte stuffing.
/// Fast path writes through the Uint8List destination buffer directly;
/// the generic path defers to [emitByteStuffed].
bool _flushPutBuffer(WorkingState state, int putBuffer) {
  final o = state.output;
  if (o is Uint8List && state.freeInBuffer >= 16) {
    var off = state.outputOffset;
    final start = off;
    for (int shift = 56; shift >= 0; shift -= 8) {
      final b = (putBuffer >> shift) & 0xFF;
      o[off++] = b;
      if (b == 0xFF) o[off++] = 0;
    }
    state.freeInBuffer -= off - start;
    state.outputOffset = off;
    if (state.freeInBuffer == 0) {
      if (state.dumpBuffer == null || !state.dumpBuffer!()) return false;
    }
    return true;
  }
  for (var i = 0; i < 8; i++) {
    if (!emitByteStuffed(state, (putBuffer >> (56 - i * 8)) & 0xFF)) {
      return false;
    }
  }
  return true;
}

bool encodeOneBlock(
  WorkingState state,
  List<int> block,
  int lastDcVal,
  CDerivedTbl dctbl,
  CDerivedTbl actbl,
) {
  final Int16List blk = block as Int16List;
  final maxCoefBits = state.dataPrecision + 2;
  final Int32List dcCo = dctbl.ehufco, dcSi = dctbl.ehufsi;
  final Int32List acCo = actbl.ehufco, acSi = actbl.ehufsi;
  // Hoist the lazily-initialized global: a top-level `final` pays an
  // initialization check on every read inside the coefficient loop.
  final Int32List naturalOrder = jpegNaturalOrder;

  // Bit-accumulator registers live in locals for the whole block, as
  // jchuff.c does via the PUT_BITS/PUT_CODE macros.  Dart ints wrap at 64
  // bits, which matches the C uint64_t put_buffer (bitBufMask is a no-op
  // 64-bit mask); shifted-out bits are discarded by the explicit masks at
  // extraction time.
  var putBuffer = state.cur.putBuffer;
  var freeBits = state.cur.freeBits;

  // --- DC coefficient difference (section F.1.2.1) ---
  var temp = blk[0] - lastDcVal;

  // Branch-less absolute value (two's complement trick).
  var nbits = temp >> 31; // sign mask: -1 if negative, 0 if non-negative
  temp += nbits; // add -1 if negative => effectively negate
  nbits ^= temp; // XOR gives |temp|
  nbits = nbits.bitLength; // JPEG_NBITS

  if (nbits > maxCoefBits + 1) {
    throw ArgumentError('Invalid DCT coefficient (DC)');
  }

  // PUT_CODE(dctbl->ehufco[nbits], dctbl->ehufsi[nbits]) + PUT_BITS inline.
  {
    var t = temp & ((1 << nbits) - 1);
    t |= dcCo[nbits] << nbits;
    final size = nbits + dcSi[nbits];
    freeBits -= size;
    if (freeBits < 0) {
      putBuffer = (putBuffer << (size + freeBits)) | (t >> -freeBits);
      if (!_flushPutBuffer(state, putBuffer)) {
        state.cur.putBuffer = putBuffer & bitBufMask;
        state.cur.freeBits = freeBits + bitBufSize;
        return false;
      }
      freeBits += bitBufSize;
      putBuffer = t & ((1 << (bitBufSize - freeBits)) - 1);
    } else {
      putBuffer = (putBuffer << size) | t;
    }
  }

  // --- AC coefficients (section F.1.2.2) ---
  var r = 0; // run length of zeros

  // Iterate through zigzag scan order (k = 1..63).
  for (var k = 1; k < dctSize2; k++) {
    var temp2 = blk[naturalOrder[k]];

    if (temp2 == 0) {
      r += 16;
    } else {
      // Branch-less absolute value.
      var nb = temp2 >> 31;
      temp2 += nb;
      nb ^= temp2;
      final nbits2 = nb.bitLength; // JPEG_NBITS_NONZERO

      if (nbits2 > maxCoefBits) {
        throw ArgumentError('Invalid DCT coefficient (AC)');
      }

      // Emit run-length-16 codes (0xF0) for runs > 255.
      while (r >= 16 * 16) {
        r -= 16 * 16;
        final size = acSi[0xf0];
        final t = acCo[0xf0];
        freeBits -= size;
        if (freeBits < 0) {
          putBuffer = (putBuffer << (size + freeBits)) | (t >> -freeBits);
          if (!_flushPutBuffer(state, putBuffer)) {
            state.cur.putBuffer = putBuffer & bitBufMask;
            state.cur.freeBits = freeBits + bitBufSize;
            return false;
          }
          freeBits += bitBufSize;
          putBuffer = t & ((1 << (bitBufSize - freeBits)) - 1);
        } else {
          putBuffer = (putBuffer << size) | t;
        }
      }

      // Emit Huffman symbol for run length / number of bits.
      r += nbits2;
      // PUT_CODE(actbl->ehufco[r], actbl->ehufsi[r]) + PUT_BITS inline.
      {
        var t = temp2 & ((1 << nbits2) - 1);
        t |= acCo[r] << nbits2;
        final size = nbits2 + acSi[r];
        freeBits -= size;
        if (freeBits < 0) {
          putBuffer = (putBuffer << (size + freeBits)) | (t >> -freeBits);
          if (!_flushPutBuffer(state, putBuffer)) {
            state.cur.putBuffer = putBuffer & bitBufMask;
            state.cur.freeBits = freeBits + bitBufSize;
            return false;
          }
          freeBits += bitBufSize;
          putBuffer = t & ((1 << (bitBufSize - freeBits)) - 1);
        } else {
          putBuffer = (putBuffer << size) | t;
        }
      }
      r = 0;
    }
  }

  // If the last coef(s) were zero, emit an end-of-block code.
  if (r > 0) {
    final size = acSi[0];
    final t = acCo[0];
    freeBits -= size;
    if (freeBits < 0) {
      putBuffer = (putBuffer << (size + freeBits)) | (t >> -freeBits);
      if (!_flushPutBuffer(state, putBuffer)) {
        state.cur.putBuffer = putBuffer & bitBufMask;
        state.cur.freeBits = freeBits + bitBufSize;
        return false;
      }
      freeBits += bitBufSize;
      putBuffer = t & ((1 << (bitBufSize - freeBits)) - 1);
    } else {
      putBuffer = (putBuffer << size) | t;
    }
  }

  state.cur.putBuffer = putBuffer & bitBufMask;
  state.cur.freeBits = freeBits;
  return true;
}

// ============================================================
// huff_encode_one_block — convenience wrapper
// ============================================================

/// Encode one block and update the DC prediction.
///
/// This is the top-level function corresponding to the inner loop body of
/// `encode_mcu_huff`.  It calls [encodeOneBlock] and then stores the new
/// DC value into `state.cur.lastDcVal[componentIndex]`.
///
/// Returns `true` on success, `false` on suspension.
bool huffEncodeOneBlock(
  WorkingState state,
  List<int> block,
  int componentIndex,
  CDerivedTbl dctbl,
  CDerivedTbl actbl,
) {
  final lastDc = state.cur.lastDcVal[componentIndex];
  if (!encodeOneBlock(state, block, lastDc, dctbl, actbl)) {
    return false;
  }
  state.cur.lastDcVal[componentIndex] = block[0];
  return true;
}

// ============================================================
// emit_restart — emit restart marker & resynchronize
// ============================================================

/// Emit a restart marker and resynchronize DC predictions to 0.
///
/// Returns `true` on success, `false` on suspension.
bool emitRestart(WorkingState state, int restartNum) {
  if (!flushBits(state)) return false;

  // Emit 0xFF marker byte.
  state.output[state.outputOffset++] = 0xFF;
  state.freeInBuffer--;
  if (state.freeInBuffer == 0) {
    if (state.dumpBuffer == null || !state.dumpBuffer!()) return false;
  }

  // Emit RSTn marker code.
  state.output[state.outputOffset++] = jpegRst0 + restartNum;
  state.freeInBuffer--;
  if (state.freeInBuffer == 0) {
    if (state.dumpBuffer == null || !state.dumpBuffer!()) return false;
  }

  // Re-initialize DC predictions to 0.
  for (var ci = 0; ci < maxCompsInScan; ci++) {
    state.cur.lastDcVal[ci] = 0;
  }

  return true;
}

// ============================================================
// jpeg_gen_optimal_table — generate optimal Huffman table from counts
// ============================================================

/// Generate the best Huffman code table for the given counts, fill [htbl].
///
/// [freq] is a 257-element array of symbol frequencies (index 256 is a
/// pseudo-symbol).  The array is consumed (modified) by this function.
///
/// Ported from `jpeg_gen_optimal_table` in jchuff.c.
void jpegGenOptimalTable(JHuffTbl htbl, List<int> freq) {
  const maxClen = 32; // assumed maximum initial code length

  final bits = List<int>.filled(maxClen + 2, 0);
  final bitPos = List<int>.filled(maxClen + 1, 0);
  final codesize = List<int>.filled(257, 0);
  final nzIndex = List<int>.filled(257, 0);
  final others = List<int>.filled(257, -1);

  freq[256] = 1; // make sure 256 has a nonzero count

  // Group nonzero frequencies together so we can more easily find the smallest.
  var numNzSymbols = 0;
  for (var i = 0; i < 257; i++) {
    if (freq[i] != 0) {
      nzIndex[numNzSymbols] = i;
      freq[numNzSymbols] = freq[i];
      numNzSymbols++;
    }
  }

  // Huffman's basic algorithm to assign optimal code lengths to symbols.
  for (;;) {
    // Find the two smallest nonzero frequencies; c1, c2 = their symbols.
    var c1 = -1;
    var c2 = -1;
    var v = 1000000000;
    var v2 = 1000000000;
    for (var i = 0; i < numNzSymbols; i++) {
      if (freq[i] <= v2) {
        if (freq[i] <= v) {
          c2 = c1;
          v2 = v;
          v = freq[i];
          c1 = i;
        } else {
          v2 = freq[i];
          c2 = i;
        }
      }
    }

    // Done if we've merged everything into one frequency.
    if (c2 < 0) break;

    // Else merge the two counts/trees.
    freq[c1] += freq[c2];
    freq[c2] = 1000000001;

    // Increment the codesize of everything in c1's tree branch.
    codesize[c1]++;
    var chain = c1;
    while (others[chain] >= 0) {
      chain = others[chain];
      codesize[chain]++;
    }
    others[chain] = c2; // chain c2 onto c1's tree branch

    // Increment the codesize of everything in c2's tree branch.
    codesize[c2]++;
    chain = c2;
    while (others[chain] >= 0) {
      chain = others[chain];
      codesize[chain]++;
    }
  }

  // Now count the number of symbols of each code length.
  for (var i = 0; i < numNzSymbols; i++) {
    if (codesize[i] > maxClen) {
      throw StateError('Huffman code length overflow');
    }
    bits[codesize[i]]++;
  }

  // Count the number of symbols with a length smaller than i bits.
  var p = 0;
  for (var i = 1; i <= maxClen; i++) {
    bitPos[i] = p;
    p += bits[i];
  }

  // Adjust code lengths to be <= 16 bits (JPEG requirement).
  for (var i = maxClen; i > 16; i--) {
    while (bits[i] > 0) {
      var j = i - 2; // find length of new prefix to be used
      while (bits[j] == 0) {
        j--;
      }
      bits[i] -= 2; // remove two symbols
      bits[i - 1]++; // one goes in this length
      bits[j + 1] += 2; // two new symbols in this length
      bits[j]--; // symbol of this length is now a prefix
    }
  }

  // Remove the count for the pseudo-symbol 256 from the largest codelength.
  var i = 16;
  while (bits[i] == 0) {
    i--;
  }
  bits[i]--;

  // Return final symbol counts (only for lengths 0..16).
  for (var j = 0; j < 17; j++) {
    htbl.bits[j] = bits[j];
  }

  // Return a list of the symbols sorted by code length.
  for (var k = 0; k < numNzSymbols - 1; k++) {
    htbl.huffval[bitPos[codesize[k]]] = nzIndex[k];
    bitPos[codesize[k]]++;
  }

  // Set sent_table false so updated table will be written to JPEG file.
  htbl.sentTable = false;
}

// ============================================================
// HuffEntropyEncoder — expanded entropy encoder object
// ============================================================

/// Expanded entropy encoder object for Huffman encoding.
class HuffEntropyEncoder {
  /// Bit buffer & DC state at start of MCU.
  final SavableState saved = SavableState();

  /// MCUs left in this restart interval.
  int restartsToGo = 0;

  /// Next restart number to write (0-7).
  int nextRestartNum = 0;

  /// Derived DC tables (image lifespan).
  final List<CDerivedTbl?> dcDerivedTbls = List<CDerivedTbl?>.filled(
    numHuffTbls,
    null,
  );

  /// Derived AC tables (image lifespan).
  final List<CDerivedTbl?> acDerivedTbls = List<CDerivedTbl?>.filled(
    numHuffTbls,
    null,
  );

  /// Statistics tables for optimization (257 entries each, or null).
  final List<List<int>?> dcCountPtrs = List<List<int>?>.filled(
    numHuffTbls,
    null,
  );
  final List<List<int>?> acCountPtrs = List<List<int>?>.filled(
    numHuffTbls,
    null,
  );
}

// ============================================================
// htest_one_block — trial-encode one block (statistics gathering)
// ============================================================

/// Process a single block's worth of coefficients for statistics gathering.
///
/// Updates [dcCounts] and [acCounts] (257-entry arrays).
void htestOneBlock(
  List<int> block,
  int lastDcVal,
  List<int> dcCounts,
  List<int> acCounts,
  int dataPrecision,
) {
  final Int32List naturalOrder = jpegNaturalOrder;
  final maxCoefBits = dataPrecision + 2;

  // DC coefficient difference.
  var temp = block[0] - lastDcVal;
  if (temp < 0) temp = -temp;

  var nbits = 0;
  while (temp != 0) {
    nbits++;
    temp >>= 1;
  }
  if (nbits > maxCoefBits + 1) {
    throw ArgumentError('Invalid DCT coefficient (DC)');
  }

  dcCounts[nbits]++;

  // AC coefficients.
  var r = 0;
  for (var k = 1; k < dctSize2; k++) {
    temp = block[naturalOrder[k]];
    if (temp == 0) {
      r++;
    } else {
      while (r > 15) {
        acCounts[0xF0]++;
        r -= 16;
      }
      if (temp < 0) temp = -temp;
      nbits = 1;
      while ((temp >>= 1) != 0) {
        nbits++;
      }
      if (nbits > maxCoefBits) {
        throw ArgumentError('Invalid DCT coefficient (AC)');
      }
      acCounts[(r << 4) + nbits]++;
      r = 0;
    }
  }
  if (r > 0) {
    acCounts[0]++;
  }
}

// ============================================================
// jinitHuffEncoder — Initialize Huffman entropy encoder
// ============================================================

/// Initialize the Huffman entropy encoder for a compression run.
/// This sets up the entropy encoder subobject on the compress struct.
void jinitHuffEncoder(JpegCompress cinfo) {
  cinfo.entropy = JpegEntropyEncoder();

  // Set up method pointers
  cinfo.entropy!.startPass = _startPassHuff;
  cinfo.entropy!.encodeMcu = _encodeMcuHuff;
  cinfo.entropy!.finishPass = _finishPassHuff;

  // Store persistent encoder state.
  cinfo.entropy!.impl = _HuffEncState();
}

// ============================================================
// start_pass / encode_mcu / finish_pass — method dispatch wrappers
// ============================================================

/// The persistent encoder state stored on cinfo.entropy.impl.
class _HuffEncState {
  final HuffEntropyEncoder enc = HuffEntropyEncoder();
  WorkingState? state;
}

_HuffEncState _getEncState(JpegCompress cinfo) =>
    cinfo.entropy!.impl as _HuffEncState;

void _startPassHuff(JpegCompress cinfo, bool gatherStatistics) {
  final st = _getEncState(cinfo);
  final enc = st.enc;

  // Drop the cached working state so the first encodeMcu of this scan
  // re-captures the destination position.  C reloads the working state
  // from cinfo->dest on every encode_mcu call; the port caches it across
  // MCUs for speed, but a cache carried into a NEW scan points before
  // that scan's just-written DHT/SOS markers, so a multi-scan sequential
  // file (custom scan script) would overwrite its own scan headers with
  // entropy data.
  st.state = null;

  if (gatherStatistics) {
    // Statistics-gathering pass for optimize_coding.
    cinfo.entropy!.encodeMcu = _encodeMcuGather;
    cinfo.entropy!.finishPass = _finishPassGather;
    for (int i = 0; i < numHuffTbls; i++) {
      enc.dcCountPtrs[i] = List<int>.filled(257, 0);
      enc.acCountPtrs[i] = List<int>.filled(257, 0);
    }
  } else {
    cinfo.entropy!.encodeMcu = _encodeMcuHuff;
    cinfo.entropy!.finishPass = _finishPassHuff;
    // Build derived encoding tables from the Huffman tables in cinfo.
    for (int i = 0; i < numHuffTbls; i++) {
      if (cinfo.dcHuffTblPtrs[i] != null) {
        enc.dcDerivedTbls[i] = jpegMakeCDerivedTbl(
          true,
          cinfo.dcHuffTblPtrs[i]!,
        );
      }
      if (cinfo.acHuffTblPtrs[i] != null) {
        enc.acDerivedTbls[i] = jpegMakeCDerivedTbl(
          false,
          cinfo.acHuffTblPtrs[i]!,
        );
      }
    }
  }

  // Initialize DC prediction values.
  for (int i = 0; i < maxCompsInScan; i++) {
    enc.saved.lastDcVal[i] = 0;
  }
  enc.restartsToGo = cinfo.restartInterval;
  enc.nextRestartNum = 0;
}

bool _encodeMcuHuff(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final st = _getEncState(cinfo);
  final enc = st.enc;
  final dest = cinfo.dest!;

  // Set up working state on first call.
  if (st.state == null) {
    st.state = WorkingState(
      dest.buffer,
      dest.nextOutputByte,
      dest.freeInBuffer,
    );
    // C reads state->cinfo->data_precision live (jchuff.c:553); bind it
    // here so encodeOneBlock computes max_coef_bits = data_precision + 2.
    st.state!.dataPrecision = cinfo.dataPrecision;
    st.state!.dumpBuffer = () {
      // Flush the output buffer via the destination manager.
      if (dest.emptyOutputBuffer!(cinfo)) {
        st.state!.output = dest.buffer;
        st.state!.outputOffset = dest.nextOutputByte;
        st.state!.freeInBuffer = dest.freeInBuffer;
        return true;
      }
      return false;
    };
  }
  final state = st.state!;

  // Handle restart intervals.
  if (cinfo.restartInterval > 0 && enc.restartsToGo == 0) {
    if (!emitRestart(state, enc.nextRestartNum)) return false;
    enc.nextRestartNum = (enc.nextRestartNum + 1) & 7;
    enc.restartsToGo = cinfo.restartInterval;
  }

  // Encode each block in the MCU.
  int blkn = 0;
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    final dctbl = enc.dcDerivedTbls[compptr.dcTblNo]!;
    final actbl = enc.acDerivedTbls[compptr.acTblNo]!;

    for (int yindex = 0; yindex < compptr.mcuHeight; yindex++) {
      for (int xindex = 0; xindex < compptr.mcuWidth; xindex++) {
        final block = mcuData[blkn][0];
        if (!huffEncodeOneBlock(
          state,
          block,
          compptr.componentIndex,
          dctbl,
          actbl,
        )) {
          return false;
        }
        blkn++;
      }
    }
  }

  enc.restartsToGo--;
  return true;
}

void _finishPassHuff(JpegCompress cinfo) {
  final st = _getEncState(cinfo);
  if (st.state == null) return;
  // Flush any remaining bits in the bit buffer.
  flushBits(st.state!);
  // Update the destination manager's state.
  final dest = cinfo.dest!;
  dest.nextOutputByte = st.state!.outputOffset;
  dest.freeInBuffer = st.state!.freeInBuffer;
}

// ============================================================
// encode_mcu_gather / finish_pass_gather — optimize_coding support
// ============================================================

/// Trial-encode one MCU's worth of coefficients (statistics gathering).
/// No data is actually output, so suspension is never needed.
bool _encodeMcuGather(JpegCompress cinfo, List<JBlockRow> mcuData) {
  final st = _getEncState(cinfo);
  final enc = st.enc;

  // Take care of restart intervals if needed.
  if (cinfo.restartInterval != 0) {
    if (enc.restartsToGo == 0) {
      // Re-initialize DC predictions to 0.
      for (int ci = 0; ci < cinfo.compsInScan; ci++) {
        enc.saved.lastDcVal[ci] = 0;
      }
      // Update restart state.
      enc.restartsToGo = cinfo.restartInterval;
    }
    enc.restartsToGo--;
  }

  for (int blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    final ci = cinfo.mcuMembership[blkn];
    final compptr = cinfo.curCompInfo[ci];
    final block = mcuData[blkn][0];
    htestOneBlock(
      block,
      enc.saved.lastDcVal[ci],
      enc.dcCountPtrs[compptr.dcTblNo]!,
      enc.acCountPtrs[compptr.acTblNo]!,
      cinfo.dataPrecision,
    );
    enc.saved.lastDcVal[ci] = block[0];
  }

  return true;
}

/// Finish up a statistics-gathering pass and create the new Huffman tables.
void _finishPassGather(JpegCompress cinfo) {
  final st = _getEncState(cinfo);
  final enc = st.enc;

  // It's important not to apply jpegGenOptimalTable more than once per
  // table, because it clobbers the input frequency counts!
  final didDc = List<bool>.filled(numHuffTbls, false);
  final didAc = List<bool>.filled(numHuffTbls, false);

  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    final dctbl = compptr.dcTblNo;
    final actbl = compptr.acTblNo;
    if (!didDc[dctbl]) {
      cinfo.dcHuffTblPtrs[dctbl] ??= jpegAllocHuffTable(cinfo);
      jpegGenOptimalTable(cinfo.dcHuffTblPtrs[dctbl]!, enc.dcCountPtrs[dctbl]!);
      didDc[dctbl] = true;
    }
    if (!didAc[actbl]) {
      cinfo.acHuffTblPtrs[actbl] ??= jpegAllocHuffTable(cinfo);
      jpegGenOptimalTable(cinfo.acHuffTblPtrs[actbl]!, enc.acCountPtrs[actbl]!);
      didAc[actbl] = true;
    }
  }
}
