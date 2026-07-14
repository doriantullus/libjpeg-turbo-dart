// jdhuff.dart
//
// Dart port of jdhuff.h + jdhuff.c (decoder portions).
// Huffman entropy decoding routines.
//
// This file was part of the Independent JPEG Group's software:
// Copyright (C) 1991-1997, Thomas G. Lane.
// Lossless JPEG Modifications:
// Copyright (C) 1999, Ken Murchison.
// libjpeg-turbo Modifications:
// Copyright (C) 2009-2011, 2016, 2018-2019, 2022, D. R. Commander.
// Copyright (C) 2018, Matthias Räncker.
// Dart port:
// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// file.
//
// This file contains Huffman entropy decoding routines.
//
// Much of the complexity here has to do with supporting input suspension.
// If the data source module demands suspension, we want to be able to back
// up to the start of the current MCU.  To do this, we copy state variables
// into local working storage, and update them back to the permanent
// storage only upon successful completion of an MCU.
//
// NOTE: All referenced figures are from
// Recommendation ITU-T T.81 (1992) | ISO/IEC 10918-1:1994.

import 'dart:typed_data';

import 'jpeglib.dart';
import 'jerror.dart' show errexit1, JMessageCode;
import 'jutils.dart';
import 'jhuff_common.dart';

// ============================================================
// Constants
// ============================================================

/// Minimum number of bits we try to keep in the buffer.
/// On a 64-bit buffer, this is 64 - 7 = 57.
const int minGetBits = bitBufSize - 7;

// ============================================================
// d_derived_tbl — derived decoding table
// ============================================================

/// Derived data constructed for each Huffman table (decoder side).
///
/// `maxcode[k]` is the largest code of length k (-1 if none).
/// `maxcode[17]` is a sentinel to ensure jpeg_huff_decode terminates.
/// `valoffset[k]` = `huffval[]` index of 1st symbol of code length k,
/// minus the smallest code of length k.  So given a code of length k,
/// the corresponding symbol is `huffval[code + valoffset[k]]`.
///
/// The lookahead table `lookup[]` is indexed by the next [huffLookahead]
/// bits of the input stream.  The lower [huffLookahead] bits of each entry
/// contain the number of bits in the corresponding Huffman code, or
/// `huffLookahead + 1` if too long.  The next [huffLookahead] bits contain
/// the symbol.
class DDerivedTbl {
  /// Largest code of length k (-1 if none).  [0] unused, [17] is sentinel.
  final Int32List maxcode;

  /// huffval[] offset for codes of length k.  [0] unused, [17] is 0.
  final Int32List valoffset;

  /// Link to public Huffman table (needed only in jpeg_huff_decode).
  late JHuffTbl pub;

  /// Lookahead table (1 << huffLookahead entries).
  final Int32List lookup;

  DDerivedTbl()
    : maxcode = Int32List(18),
      valoffset = Int32List(18),
      lookup = Int32List(1 << huffLookahead);
}

// ============================================================
// bitread_perm_state — bitreading state saved across MCUs
// ============================================================

/// Bitreading state saved across MCUs.
class BitreadPermState {
  /// Current bit-extraction buffer.
  int getBuffer = 0;

  /// Number of unused bits in [getBuffer].
  int bitsLeft = 0;
}

// ============================================================
// bitread_working_state — bitreading working state within an MCU
// ============================================================

/// Bitreading working state within an MCU.
///
/// In the C code this holds a pointer to the source bytes and a back-link
/// to the decompressor master record.  In the Dart port we use a callback
/// for source filling.
class BitreadWorkingState {
  /// Source byte buffer.
  List<int>? inputBytes;

  /// Index of the next byte to read in [inputBytes].
  int inputOffset = 0;

  /// Number of bytes remaining in the source buffer.
  int bytesInBuffer = 0;

  /// Current bit-extraction buffer.
  int getBuffer = 0;

  /// Number of unused bits in [getBuffer].
  int bitsLeft = 0;

  /// Callback to fill the input buffer.  Returns `true` on success,
  /// `false` if suspension is requested.  When called, should update
  /// [inputBytes], [inputOffset], and [bytesInBuffer].
  bool Function()? fillInputBuffer;

  /// Whether there is an unread marker (0 = none).
  int unreadMarker = 0;

  /// Whether we've reported insufficient data.
  bool insufficientData = false;
}

// ============================================================
// HUFF_EXTEND — sign-extend a decoded value
// ============================================================

/// Extend the sign bit of a decoded coefficient value.
///
/// [x] is the unsigned value, [s] is the number of bits.
/// From Figure F.12 in the JPEG standard.
///
/// Equivalent to the C macro:
/// ```c
/// HUFF_EXTEND(x, s) = ((x) < (1 << (s-1))) ? (x) + ((-1 << s) + 1) : (x))
/// ```
int huffExtend(int x, int s) {
  if (s == 0) return x;
  final half = 1 << (s - 1);
  if (x < half) {
    return x + ((-1 << s) + 1);
  }
  return x;
}

// ============================================================
// jpeg_make_d_derived_tbl — compute derived decoding values
// ============================================================

/// Compute the derived values for a Huffman table (decoder side).
///
/// This routine also performs some validation checks on the table.
///
/// [isDC] — true for a DC table, false for an AC table.
/// [htbl] — the input Huffman table definition.
/// [lossless] — whether lossless mode is active (affects DC symbol range).
/// [dtbl] — (optional) existing derived table to fill in; a new one is
/// allocated if null.
///
/// Throws [ArgumentError] on invalid tables.
DDerivedTbl jpegMakeDDerivedTbl(
  bool isDC,
  JHuffTbl htbl, {
  bool lossless = false,
  DDerivedTbl? dtbl,
}) {
  final d = dtbl ?? DDerivedTbl();
  d.pub = htbl;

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
  final numsymbols = p;

  // Figure C.2: generate the codes themselves.
  final huffcode = List<int>.filled(257, 0);
  var code = 0;
  var si = huffsize[0];
  p = 0;
  while (huffsize[p] != 0) {
    while (huffsize[p] == si) {
      huffcode[p++] = code;
      code++;
    }
    if (code >= (1 << si)) {
      throw ArgumentError('Invalid Huffman table (code overflow)');
    }
    code <<= 1;
    si++;
  }

  // Figure F.15: generate decoding tables for bit-sequential decoding.
  p = 0;
  for (var l = 1; l <= 16; l++) {
    if (htbl.bits[l] != 0) {
      d.valoffset[l] = p - huffcode[p];
      p += htbl.bits[l];
      d.maxcode[l] = huffcode[p - 1]; // maximum code of length l
    } else {
      d.maxcode[l] = -1; // -1 if no codes of this length
    }
  }
  d.valoffset[17] = 0;
  d.maxcode[17] = 0xFFFFF; // ensures jpeg_huff_decode terminates

  // Compute lookahead tables to speed up decoding.
  // First set all entries to "too long".
  final tooLong = (huffLookahead + 1) << huffLookahead;
  for (var i = 0; i < (1 << huffLookahead); i++) {
    d.lookup[i] = tooLong;
  }

  p = 0;
  for (var l = 1; l <= huffLookahead; l++) {
    for (var i = 1; i <= htbl.bits[l]; i++, p++) {
      // l = current code's length, p = its index in huffcode[] & huffval[].
      // Generate left-justified code followed by all possible bit sequences.
      var lookbits = huffcode[p] << (huffLookahead - l);
      for (var ctr = 1 << (huffLookahead - l); ctr > 0; ctr--) {
        d.lookup[lookbits] = (l << huffLookahead) | htbl.huffval[p];
        lookbits++;
      }
    }
  }

  // Validate symbols as being reasonable.
  if (isDC) {
    final maxSym = lossless ? 16 : 15;
    for (var i = 0; i < numsymbols; i++) {
      final sym = htbl.huffval[i];
      if (sym < 0 || sym > maxSym) {
        throw ArgumentError('Invalid Huffman table (DC symbol out of range)');
      }
    }
  }

  return d;
}

// ============================================================
// jpeg_fill_bit_buffer — load up the bit buffer
// ============================================================

/// Load up the bit buffer to a depth of at least [nbits] bits.
///
/// [state] is the working bit-reading state.  [getBuffer] and [bitsLeft]
/// are the current register values (which may differ from what's in [state]
/// during inner-loop processing).  The result is written back to [state].
///
/// Returns `true` on success, `false` if suspension is requested.
bool jpegFillBitBuffer(
  BitreadWorkingState state,
  int getBuffer,
  int bitsLeft,
  int nbits,
) {
  var getBuf = getBuffer;
  var bitsLt = bitsLeft;

  var nextInputOffset = state.inputOffset;
  var bytesInBuffer = state.bytesInBuffer;
  var inputBytes = state.inputBytes;
  final fillCb = state.fillInputBuffer;
  var unreadMarker = state.unreadMarker;
  var insufficientData = state.insufficientData;

  // Attempt to load at least MIN_GET_BITS bits into get_buffer.
  if (unreadMarker == 0) {
    while (bitsLt < minGetBits) {
      // Attempt to read a byte.
      if (bytesInBuffer == 0) {
        if (fillCb == null || !fillCb()) return false;
        // Reload locals that may have been updated by the callback.
        // fillInputBuffer may have changed src.buffer to a new list.
        inputBytes = state.inputBytes;
        nextInputOffset = state.inputOffset;
        bytesInBuffer = state.bytesInBuffer;
      }
      // Hot path: consume plain (non-FF) bytes through a typed view,
      // avoiding per-byte List<int> interface dispatch.  Anything special
      // (FF stuffing, markers, refills) falls through to the generic step.
      final ib = inputBytes;
      if (ib is Uint8List) {
        while (bitsLt < minGetBits && bytesInBuffer > 0) {
          final b = ib[nextInputOffset];
          if (b == 0xFF) break;
          nextInputOffset++;
          bytesInBuffer--;
          getBuf = ((getBuf << 8) | b) & bitBufMask;
          bitsLt += 8;
        }
        if (bitsLt >= minGetBits) break;
        if (bytesInBuffer == 0) continue; // refill at top of loop
      }
      bytesInBuffer--;
      var c = inputBytes![nextInputOffset++];

      // If it's 0xFF, check and discard stuffed zero byte.
      if (c == 0xFF) {
        // Loop here to discard any padding FF's on terminating marker.
        do {
          if (bytesInBuffer == 0) {
            if (fillCb == null || !fillCb()) return false;
            inputBytes = state.inputBytes;
            nextInputOffset = state.inputOffset;
            bytesInBuffer = state.bytesInBuffer;
          }
          bytesInBuffer--;
          c = inputBytes![nextInputOffset++];
        } while (c == 0xFF);

        if (c == 0) {
          // Found FF/00, which represents an FF data byte.
          c = 0xFF;
        } else {
          // Oops, it's actually a marker indicating end of compressed data.
          // Save the marker code for later use.
          unreadMarker = c;
          // goto no_more_bytes
          break;
        }
      }

      // OK, load c into get_buffer.
      getBuf = ((getBuf << 8) | c) & bitBufMask;
      bitsLt += 8;
    }
  }

  if (unreadMarker != 0) {
    // no_more_bytes:
    // We get here if we've read the marker that terminates the compressed
    // data segment.  There should be enough bits in the buffer register
    // to satisfy the request; if so, no problem.
    if (nbits > bitsLt) {
      // Uh-oh.  Report corrupted data and stuff zeroes into the data stream.
      if (!insufficientData) {
        insufficientData = true;
      }
      // Fill the buffer with zero bits.
      getBuf <<= (minGetBits - bitsLt);
      bitsLt = minGetBits;
    }
  }

  // Unload the local registers.
  state.inputOffset = nextInputOffset;
  state.bytesInBuffer = bytesInBuffer;
  state.getBuffer = getBuf;
  state.bitsLeft = bitsLt;
  state.unreadMarker = unreadMarker;
  state.insufficientData = insufficientData;

  return true;
}

// ============================================================
// GET_BITS / PEEK_BITS / DROP_BITS — bit extraction primitives
// ============================================================

/// Holder for bit buffer state used by the inline bit extraction helpers.
class BitBufState {
  int getBuffer = 0;
  int bitsLeft = 0;
}

/// Fetch next [nbits] bits from the buffer, removing them.
/// `bitsLeft` is decremented by [nbits].
int getBits(BitBufState buf, int nbits) {
  return ((buf.getBuffer >> (buf.bitsLeft -= nbits)) & ((1 << nbits) - 1));
}

/// Fetch next [nbits] bits from the buffer without removing them.
int peekBits(BitBufState buf, int nbits) {
  return ((buf.getBuffer >> (buf.bitsLeft - nbits)) & ((1 << nbits) - 1));
}

/// Discard next [nbits] bits from the buffer.
void dropBits(BitBufState buf, int nbits) {
  buf.bitsLeft -= nbits;
}

// ============================================================
// jpeg_huff_decode — out-of-line Huffman code decoding
// ============================================================

/// Out-of-line code for Huffman code decoding.
///
/// [state] is the working bit-reading state.  [getBuffer] and [bitsLeft]
/// are the current buffer values.  [htbl] is the derived Huffman table.
/// [minBits] is the minimum code length (from the lookahead table miss).
///
/// Returns the decoded symbol value, or -1 if forced to suspend.
int jpegHuffDecode(
  BitreadWorkingState state,
  int getBuffer,
  int bitsLeft,
  DDerivedTbl htbl,
  int minBits,
) {
  var l = minBits;
  var code = 0;

  // HUFF_DECODE has determined that the code is at least minBits bits long,
  // so fetch that many bits in one swoop.

  // CHECK_BIT_BUFFER(state, l, return -1)
  if (bitsLeft < l) {
    if (!jpegFillBitBuffer(state, getBuffer, bitsLeft, l)) {
      return -1;
    }
    getBuffer = state.getBuffer;
    bitsLeft = state.bitsLeft;
  }
  // code = GET_BITS(l)
  code = ((getBuffer >> (bitsLeft -= l)) & ((1 << l) - 1));

  // Collect the rest of the Huffman code one bit at a time (Figure F.16).
  while (code > htbl.maxcode[l]) {
    code <<= 1;
    // CHECK_BIT_BUFFER(state, 1, return -1)
    if (bitsLeft < 1) {
      if (!jpegFillBitBuffer(state, getBuffer, bitsLeft, 1)) {
        return -1;
      }
      getBuffer = state.getBuffer;
      bitsLeft = state.bitsLeft;
    }
    // code |= GET_BITS(1)
    code |= ((getBuffer >> (bitsLeft -= 1)) & 1);
    l++;
  }

  // Unload the local registers.
  state.getBuffer = getBuffer;
  state.bitsLeft = bitsLeft;

  // With garbage input we may reach the sentinel value l = 17.
  if (l > 16) {
    // WARNMS: bad Huffman code
    return 0; // fake a zero as the safest result
  }

  return htbl.pub.huffval[(code + htbl.valoffset[l]) & 0xFF];
}

// ============================================================
// huffDecode — the HUFF_DECODE macro ported to a method
// ============================================================

/// Decode one Huffman symbol from the input stream.
///
/// This is the Dart port of the HUFF_DECODE macro.  It first tries the
/// fast lookahead path; if that misses, it falls back to [jpegHuffDecode].
///
/// [state] is the working bit-reading state.  [buf] holds the current
/// `getBuffer`/`bitsLeft` values (updated on return).  [htbl] is the
/// derived Huffman table.
///
/// Returns the decoded symbol, or -1 if suspended.
int huffDecode(BitreadWorkingState state, BitBufState buf, DDerivedTbl htbl) {
  var nb = 0;
  var look = 0;

  // Ensure we have at least HUFF_LOOKAHEAD bits.
  if (buf.bitsLeft < huffLookahead) {
    if (!jpegFillBitBuffer(state, buf.getBuffer, buf.bitsLeft, 0)) {
      return -1;
    }
    buf.getBuffer = state.getBuffer;
    buf.bitsLeft = state.bitsLeft;
    if (buf.bitsLeft < huffLookahead) {
      nb = 1;
      // goto slowlabel — fall through to slow path
      return _huffDecodeSlow(state, buf, htbl, nb);
    }
  }

  // look = PEEK_BITS(HUFF_LOOKAHEAD)
  look =
      ((buf.getBuffer >> (buf.bitsLeft - huffLookahead)) &
      ((1 << huffLookahead) - 1));

  // nb = htbl->lookup[look] >> HUFF_LOOKAHEAD
  nb = htbl.lookup[look] >> huffLookahead;

  if (nb <= huffLookahead) {
    // Fast path: code is nb bits long.
    // DROP_BITS(nb)
    buf.bitsLeft -= nb;
    // result = htbl->lookup[look] & ((1 << HUFF_LOOKAHEAD) - 1)
    return htbl.lookup[look] & ((1 << huffLookahead) - 1);
  }

  // Slow path.
  return _huffDecodeSlow(state, buf, htbl, nb);
}

int _huffDecodeSlow(
  BitreadWorkingState state,
  BitBufState buf,
  DDerivedTbl htbl,
  int nb,
) {
  final result = jpegHuffDecode(state, buf.getBuffer, buf.bitsLeft, htbl, nb);
  if (result < 0) return -1;
  buf.getBuffer = state.getBuffer;
  buf.bitsLeft = state.bitsLeft;
  return result;
}

// ============================================================
// SavableState — decoder saved state across MCUs
// ============================================================

/// Decoder savable state: last DC coefficient for each component.
class DecoderSavableState {
  final List<int> lastDcVal;

  DecoderSavableState() : lastDcVal = List<int>.filled(maxCompsInScan, 0);

  DecoderSavableState copy() {
    final s = DecoderSavableState();
    for (var i = 0; i < maxCompsInScan; i++) {
      s.lastDcVal[i] = lastDcVal[i];
    }
    return s;
  }

  void setFrom(DecoderSavableState other) {
    for (var i = 0; i < maxCompsInScan; i++) {
      lastDcVal[i] = other.lastDcVal[i];
    }
  }
}

// ============================================================
// HuffEntropyDecoder — expanded entropy decoder object
// ============================================================

/// Expanded entropy decoder object for Huffman decoding.
class HuffEntropyDecoder {
  /// Bit buffer at start of MCU.
  final BitreadPermState bitstate = BitreadPermState();

  /// Other state at start of MCU.
  final DecoderSavableState saved = DecoderSavableState();

  /// Working copy of [saved] used while decoding an MCU (C keeps this on
  /// the stack via ASSIGN_STATE); written back only when the MCU completes
  /// so a suspended MCU re-decodes with unmodified DC predictors.
  final DecoderSavableState workSaved = DecoderSavableState();

  /// MCUs left in this restart interval.
  int restartsToGo = 0;

  /// Derived DC tables (image lifespan).
  final List<DDerivedTbl?> dcDerivedTbls = List<DDerivedTbl?>.filled(
    numHuffTbls,
    null,
  );

  /// Derived AC tables (image lifespan).
  final List<DDerivedTbl?> acDerivedTbls = List<DDerivedTbl?>.filled(
    numHuffTbls,
    null,
  );

  /// Derived DC tables to be used for each block within an MCU.
  final List<DDerivedTbl?> dcCurTbls = List<DDerivedTbl?>.filled(
    dMaxBlocksInMcu,
    null,
  );

  /// Derived AC tables to be used for each block within an MCU.
  final List<DDerivedTbl?> acCurTbls = List<DDerivedTbl?>.filled(
    dMaxBlocksInMcu,
    null,
  );

  /// Whether we care about DC values for each block.
  final List<bool> dcNeeded = List<bool>.filled(dMaxBlocksInMcu, false);

  /// Whether we care about AC values for each block.
  final List<bool> acNeeded = List<bool>.filled(dMaxBlocksInMcu, false);

  /// Whether insufficient data has been reported.
  bool insufficientData = false;

  /// Cached working state and bit buffer, reused across MCUs to avoid
  /// per-MCU allocations (C keeps these on the stack).
  final BitreadWorkingState workState = BitreadWorkingState();
  final BitBufState workBuf = BitBufState();
  bool workStateInit = false;
}

// ============================================================
// decode_one_block — decode a single 8x8 DCT block
// ============================================================

/// Decode a single block's worth of coefficients.
///
/// [state] — working bit-reading state (updated in place).
/// [buf] — bit buffer state (updated in place).
/// [dctbl] — derived DC Huffman table.
/// [actbl] — derived AC Huffman table.
/// [lastDcVal] — previous DC value for this component.
/// [block] — 64-element output array (must be pre-zeroed for AC).
///
/// Returns the new DC value, or -1 if suspended (in which case block is
/// left in an indeterminate state and the caller should bail out).
int? decodeOneBlock(
  BitreadWorkingState state,
  BitBufState buf,
  DDerivedTbl dctbl,
  DDerivedTbl actbl,
  int lastDcVal,
  List<int> block,
) {
  // Hoist the lazily-initialized global (init check per read otherwise).
  final Int32List naturalOrder = jpegNaturalOrder;
  // --- Section F.2.2.1: decode the DC coefficient difference ---
  var s = huffDecode(state, buf, dctbl);
  if (s < 0) return null; // suspended

  if (s != 0) {
    // CHECK_BIT_BUFFER(state, s, return null)
    if (buf.bitsLeft < s) {
      if (!jpegFillBitBuffer(state, buf.getBuffer, buf.bitsLeft, s)) {
        return null;
      }
      buf.getBuffer = state.getBuffer;
      buf.bitsLeft = state.bitsLeft;
    }
    // r = GET_BITS(s)
    final r = ((buf.getBuffer >> (buf.bitsLeft -= s)) & ((1 << s) - 1));
    s = huffExtend(r, s);
  }

  // Convert DC difference to actual value, update last_dc_val.
  s += lastDcVal;
  // Output DC coefficient (jpeg_natural_order[0] = 0).
  block[0] = s;

  // --- Section F.2.2.2: decode the AC coefficients ---
  for (var k = 1; k < dctSize2; k++) {
    s = huffDecode(state, buf, actbl);
    if (s < 0) return null; // suspended

    final r = s >> 4;
    s &= 15;

    if (s != 0) {
      k += r;
      // CHECK_BIT_BUFFER(state, s, return -1)
      if (buf.bitsLeft < s) {
        if (!jpegFillBitBuffer(state, buf.getBuffer, buf.bitsLeft, s)) {
          return null;
        }
        buf.getBuffer = state.getBuffer;
        buf.bitsLeft = state.bitsLeft;
      }
      // r = GET_BITS(s)
      final v = ((buf.getBuffer >> (buf.bitsLeft -= s)) & ((1 << s) - 1));
      s = huffExtend(v, s);
      // Output coefficient in natural (dezigzagged) order.
      // Note: jpeg_natural_order has extra entries for safety if k >= 64.
      block[naturalOrder[k]] = s;
    } else {
      if (r != 15) {
        break; // end of block
      }
      k += 15;
    }
  }

  return block[0]; // return new DC value
}

// ============================================================
// jinit_huff_decoder — initialization for baseline Huffman decoding
// ============================================================

/// Initialize the baseline Huffman entropy decoder.
///
/// This mirrors `jinit_huff_decoder` from `jdhuff.c`.  It creates the
/// entropy decoder object, builds derived Huffman tables from the tables
/// already loaded in `cinfo`, and wires up `decodeMcu` / `startPass`.
void jinitHuffDecoder(JpegDecompress cinfo) {
  final entropy = HuffEntropyDecoder();
  cinfo.entropy = JpegEntropyDecoder();
  cinfo.entropy!.impl = entropy;

  cinfo.entropy!.startPass = _startPassHuffDecoder;
  cinfo.entropy!.decodeMcu = _decodeMcu;
  cinfo.entropy!.processRestart = _processRestart;
  cinfo.entropy!.insufficientData = false;
}

/// Start-of-pass initialization for baseline Huffman decoding.
void _startPassHuffDecoder(JpegDecompress cinfo) {
  final entropy = cinfo.entropy!.impl as HuffEntropyDecoder;
  final ciLimit = cinfo.compsInScan;

  // Set up per-block table pointers for each component in the scan.
  int blkn = 0;
  for (int ci = 0; ci < ciLimit; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    // Compute derived values for the Huffman tables this scan uses.  As
    // in C (jdhuff.c start_pass_huff_decoder), this happens once per
    // SCAN, not once per image: in a multi-scan sequential file the DHT
    // segments for later scans arrive between scans, and a stream may
    // legally redefine a table mid-file.  We may rebuild a table more
    // than once, but it's not expensive.
    if (cinfo.dcHuffTblPtrs[compptr.dcTblNo] == null) {
      errexit1(cinfo, JMessageCode.jerrNoHuffTable, compptr.dcTblNo);
    }
    if (cinfo.acHuffTblPtrs[compptr.acTblNo] == null) {
      errexit1(cinfo, JMessageCode.jerrNoHuffTable, compptr.acTblNo);
    }
    entropy.dcDerivedTbls[compptr.dcTblNo] = jpegMakeDDerivedTbl(
      true,
      cinfo.dcHuffTblPtrs[compptr.dcTblNo]!,
      dtbl: entropy.dcDerivedTbls[compptr.dcTblNo],
    );
    entropy.acDerivedTbls[compptr.acTblNo] = jpegMakeDDerivedTbl(
      false,
      cinfo.acHuffTblPtrs[compptr.acTblNo]!,
      dtbl: entropy.acDerivedTbls[compptr.acTblNo],
    );
    final dctbl = entropy.dcDerivedTbls[compptr.dcTblNo]!;
    final actbl = entropy.acDerivedTbls[compptr.acTblNo]!;

    for (int yindex = 0; yindex < compptr.mcuHeight; yindex++) {
      for (int xindex = 0; xindex < compptr.mcuWidth; xindex++) {
        entropy.dcCurTbls[blkn] = dctbl;
        entropy.acCurTbls[blkn] = actbl;
        // DC is always needed; AC is needed unless component is uninteresting.
        entropy.dcNeeded[blkn] = compptr.componentNeeded;
        entropy.acNeeded[blkn] = compptr.componentNeeded;
        blkn++;
      }
    }
  }

  // Initialize bit reading state.
  entropy.bitstate.getBuffer = 0;
  entropy.bitstate.bitsLeft = 0;

  // Initialize restart counter.
  entropy.restartsToGo = cinfo.restartInterval;

  // Reset saved DC values.
  for (int i = 0; i < maxCompsInScan; i++) {
    entropy.saved.lastDcVal[i] = 0;
  }

  entropy.insufficientData = false;
  cinfo.entropy!.insufficientData = false;
}

/// Decode one MCU's worth of DCT coefficients.
///
/// [mcuData] is a list of JBlockRow (List<JBlock>), one per block in the MCU.
/// Each JBlockRow contains one JBlock (List<int> of 64 elements).
/// Returns true on success, false if suspended.
bool _decodeMcu(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy!.impl as HuffEntropyDecoder;
  final src = cinfo.src!;
  // Hoist the lazily-initialized global: a top-level `final` pays an
  // initialization check on every read inside the coefficient loop.
  final Int32List naturalOrder = jpegNaturalOrder;

  // Process restart marker if needed; may have to suspend.
  // (This must happen before the insufficient-data check and before any
  // bit-reader state is loaded, as in jdhuff.c.)
  if (cinfo.restartInterval != 0) {
    if (entropy.restartsToGo == 0) {
      if (!_processRestart(cinfo)) return false;
    }
  }

  // Set up working bit-reading state from the permanent state.
  // The state object and fill callback are cached on the decoder and
  // reused across MCUs (C keeps this state on the stack).
  final state = entropy.workState
    ..inputBytes = src.buffer
    ..inputOffset = src.nextInputByte
    ..bytesInBuffer = src.bytesInBuffer
    ..getBuffer = entropy.bitstate.getBuffer
    ..bitsLeft = entropy.bitstate.bitsLeft
    ..unreadMarker = cinfo.unreadMarker
    ..insufficientData = entropy.insufficientData;

  if (!entropy.workStateInit) {
    entropy.workStateInit = true;
    // fillInputBuffer callback that delegates to the source manager.
    state.fillInputBuffer = () {
      if (src.fillInputBuffer == null) return false;
      final ok = src.fillInputBuffer!(cinfo);
      state.inputBytes = src.buffer;
      state.inputOffset = src.nextInputByte;
      state.bytesInBuffer = src.bytesInBuffer;
      return ok;
    };
  }

  // If insufficient data, just zero out the blocks.
  if (entropy.insufficientData) {
    for (int blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
      final block = mcuData[blkn][0];
      for (int i = 0; i < dctSize2; i++) {
        block[i] = 0;
      }
    }
    // Account for restart interval (no-op if not using restarts)
    if (cinfo.restartInterval != 0) entropy.restartsToGo--;
    return true;
  }

  // BITREAD_LOAD_STATE: keep the bit-reader registers in locals for the
  // whole MCU, as jdhuff.c does with register variables.  The permanent
  // state is only written back after the MCU completes; on suspension we
  // return false without saving, so the MCU is re-decoded from the start
  // (jpegMemSrc never suspends, so that path is theoretical).
  int getBuffer = state.getBuffer;
  int bitsLeft = state.bitsLeft;

  final blocksInMcu = cinfo.blocksInMcu;
  final dcCurTbls = entropy.dcCurTbls;
  final acCurTbls = entropy.acCurTbls;
  final dcNeeded = entropy.dcNeeded;
  final acNeeded = entropy.acNeeded;
  final mcuMembership = cinfo.mcuMembership;
  // ASSIGN_STATE(state, entropy->saved): decode against a working copy of
  // the DC predictors; copied back only after the MCU completes.
  entropy.workSaved.setFrom(entropy.saved);
  final lastDcVals = entropy.workSaved.lastDcVal;
  const int lookMask = (1 << huffLookahead) - 1;

  // Outer loop handles each block in the MCU.
  for (int blkn = 0; blkn < blocksInMcu; blkn++) {
    final block = mcuData[blkn][0] as Int16List;

    // NOTE: the entropy decoder expects pre-zeroed blocks and stores only
    // nonzero coefficients, exactly as C's decode_mcu: decompress_onepass
    // zeroes the reused MCU buffer per MCU (jdcoefct.c jzero_far), and the
    // whole-image path decodes each virgin (zero-born) block once.

    final dctbl = dcCurTbls[blkn]!;
    final actbl = acCurTbls[blkn]!;

    // --- Section F.2.2.1: decode the DC coefficient difference ---
    // HUFF_DECODE(s, br_state, dctbl, ...) with the lookahead fast path
    // inlined; misses go through jpegHuffDecode.
    int s = 0;
    {
      int nb = 0;
      bool slow = false;
      if (bitsLeft < huffLookahead) {
        if (!jpegFillBitBuffer(state, getBuffer, bitsLeft, 0)) return false;
        getBuffer = state.getBuffer;
        bitsLeft = state.bitsLeft;
        if (bitsLeft < huffLookahead) {
          nb = 1;
          slow = true;
        }
      }
      if (!slow) {
        final e =
            dctbl.lookup[(getBuffer >> (bitsLeft - huffLookahead)) & lookMask];
        nb = e >> huffLookahead;
        if (nb <= huffLookahead) {
          bitsLeft -= nb;
          s = e & lookMask;
        } else {
          slow = true;
        }
      } else {
        s = 0;
      }
      if (slow) {
        s = jpegHuffDecode(state, getBuffer, bitsLeft, dctbl, nb);
        if (s < 0) return false;
        getBuffer = state.getBuffer;
        bitsLeft = state.bitsLeft;
      }
    }

    if (s != 0) {
      // CHECK_BIT_BUFFER(br_state, s, ...)
      if (bitsLeft < s) {
        if (!jpegFillBitBuffer(state, getBuffer, bitsLeft, s)) return false;
        getBuffer = state.getBuffer;
        bitsLeft = state.bitsLeft;
      }
      // r = GET_BITS(s); s = HUFF_EXTEND(r, s)  (branchless form)
      final r = (getBuffer >> (bitsLeft -= s)) & ((1 << s) - 1);
      s = r + (((r - (1 << (s - 1))) >> 63) & ((-1 << s) + 1));
    }

    if (dcNeeded[blkn]) {
      // Convert DC difference to actual value, update last_dc_val.
      final ci = mcuMembership[blkn];
      s += lastDcVals[ci];
      lastDcVals[ci] = s;
      block[0] = s; // Int16List store == (JCOEF) cast
    }

    // --- Section F.2.2.2: decode the AC coefficients ---
    if (acNeeded[blkn]) {
      for (int k = 1; k < dctSize2; k++) {
        // HUFF_DECODE(s, br_state, actbl, ...)
        {
          int nb = 0;
          bool slow = false;
          if (bitsLeft < huffLookahead) {
            if (!jpegFillBitBuffer(state, getBuffer, bitsLeft, 0)) {
              return false;
            }
            getBuffer = state.getBuffer;
            bitsLeft = state.bitsLeft;
            if (bitsLeft < huffLookahead) {
              nb = 1;
              slow = true;
            }
          }
          if (!slow) {
            final e = actbl
                .lookup[(getBuffer >> (bitsLeft - huffLookahead)) & lookMask];
            nb = e >> huffLookahead;
            if (nb <= huffLookahead) {
              bitsLeft -= nb;
              s = e & lookMask;
            } else {
              slow = true;
            }
          } else {
            s = 0;
          }
          if (slow) {
            s = jpegHuffDecode(state, getBuffer, bitsLeft, actbl, nb);
            if (s < 0) return false;
            getBuffer = state.getBuffer;
            bitsLeft = state.bitsLeft;
          }
        }

        final r = s >> 4;
        s &= 15;

        if (s != 0) {
          k += r;
          if (bitsLeft < s) {
            if (!jpegFillBitBuffer(state, getBuffer, bitsLeft, s)) {
              return false;
            }
            getBuffer = state.getBuffer;
            bitsLeft = state.bitsLeft;
          }
          final v = (getBuffer >> (bitsLeft -= s)) & ((1 << s) - 1);
          // Output coefficient in natural (dezigzagged) order.
          block[naturalOrder[k]] =
              v + (((v - (1 << (s - 1))) >> 63) & ((-1 << s) + 1));
        } else {
          if (r != 15) break; // end of block
          k += 15;
        }
      }
    } else {
      // Decode and discard the AC coefficients (keeps bitstream position;
      // mirrors the !ac_needed loop in jdhuff.c).
      for (int k = 1; k < dctSize2; k++) {
        {
          int nb = 0;
          bool slow = false;
          if (bitsLeft < huffLookahead) {
            if (!jpegFillBitBuffer(state, getBuffer, bitsLeft, 0)) {
              return false;
            }
            getBuffer = state.getBuffer;
            bitsLeft = state.bitsLeft;
            if (bitsLeft < huffLookahead) {
              nb = 1;
              slow = true;
            }
          }
          if (!slow) {
            final e = actbl
                .lookup[(getBuffer >> (bitsLeft - huffLookahead)) & lookMask];
            nb = e >> huffLookahead;
            if (nb <= huffLookahead) {
              bitsLeft -= nb;
              s = e & lookMask;
            } else {
              slow = true;
            }
          } else {
            s = 0;
          }
          if (slow) {
            s = jpegHuffDecode(state, getBuffer, bitsLeft, actbl, nb);
            if (s < 0) return false;
            getBuffer = state.getBuffer;
            bitsLeft = state.bitsLeft;
          }
        }

        final r = s >> 4;
        s &= 15;

        if (s != 0) {
          k += r;
          if (bitsLeft < s) {
            if (!jpegFillBitBuffer(state, getBuffer, bitsLeft, s)) {
              return false;
            }
            getBuffer = state.getBuffer;
            bitsLeft = state.bitsLeft;
          }
          bitsLeft -= s; // DROP_BITS(s)
        } else {
          if (r != 15) break;
          k += 15;
        }
      }
    }
  }

  // Save state back to permanent storage (BITREAD_SAVE_STATE +
  // ASSIGN_STATE(entropy->saved, state)).
  entropy.bitstate.getBuffer = getBuffer;
  entropy.bitstate.bitsLeft = bitsLeft;
  src.nextInputByte = state.inputOffset;
  src.bytesInBuffer = state.bytesInBuffer;
  cinfo.unreadMarker = state.unreadMarker;
  entropy.insufficientData = state.insufficientData;
  cinfo.entropy!.insufficientData = state.insufficientData;
  entropy.saved.setFrom(entropy.workSaved);

  // Account for restart interval (no-op if not using restarts)
  if (cinfo.restartInterval != 0) entropy.restartsToGo--;

  return true;
}

/// Check for a restart marker & resynchronize decoder.
/// Returns `false` if must suspend.
bool _processRestart(JpegDecompress cinfo) {
  final entropy = cinfo.entropy!.impl as HuffEntropyDecoder;

  // Throw away any unused bits remaining in bit buffer;
  // include any full bytes in next_marker's count of discarded bytes.
  cinfo.marker!.discardedBytes += entropy.bitstate.bitsLeft ~/ 8;
  entropy.bitstate.bitsLeft = 0;

  // Advance past the RSTn marker.
  if (cinfo.marker!.readRestartMarker == null ||
      !(cinfo.marker!.readRestartMarker as bool Function(JpegDecompress))(
        cinfo,
      )) {
    return false;
  }

  // Re-initialize DC predictions to 0.
  for (int ci = 0; ci < cinfo.compsInScan; ci++) {
    entropy.saved.lastDcVal[ci] = 0;
  }

  // Reset restart counter.
  entropy.restartsToGo = cinfo.restartInterval;

  // Reset out-of-data flag, unless read_restart_marker left us smack up
  // against a marker.  In that case we will end up treating the next data
  // segment as empty, and we can avoid producing bogus output pixels by
  // leaving the flag set.
  if (cinfo.unreadMarker == 0) {
    entropy.insufficientData = false;
    cinfo.entropy!.insufficientData = false;
  }

  return true;
}
