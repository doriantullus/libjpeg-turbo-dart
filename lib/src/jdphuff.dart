// jdphuff.dart
//
// Dart port of jdphuff.c.
//
// This file was part of the Independent JPEG Group's software:
// Copyright (C) 1995-1997, Thomas G. Lane.
// Lossless JPEG Modifications:
// Copyright (C) 1999, Ken Murchison.
// libjpeg-turbo Modifications:
// Copyright (C) 2015-2016, 2018-2022, D. R. Commander.
// Dart port:
// Copyright (C) 2026, Fredrik Smedberg.
// For conditions of distribution and use, see the accompanying README.ijg
// file.
//
// This file contains Huffman entropy decoding routines for progressive JPEG.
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

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jutils.dart';
import 'jdhuff.dart';
import 'jhuff_common.dart';
import 'jerror.dart';

// ============================================================
// PhuffSavableState — state that changes within an MCU
// ============================================================

/// State that changes within an MCU but must not be updated permanently
/// until we complete the MCU.
class PhuffSavableState {
  /// Remaining EOBs in EOBRUN.
  int eobRun = 0;

  /// Last DC coefficient for each component.
  final List<int> lastDcVal = List<int>.filled(maxCompsInScan, 0);

  PhuffSavableState copy() {
    final s = PhuffSavableState();
    s.eobRun = eobRun;
    for (var i = 0; i < maxCompsInScan; i++) {
      s.lastDcVal[i] = lastDcVal[i];
    }
    return s;
  }

  void setFrom(PhuffSavableState other) {
    eobRun = other.eobRun;
    for (var i = 0; i < maxCompsInScan; i++) {
      lastDcVal[i] = other.lastDcVal[i];
    }
  }
}

// ============================================================
// PhuffEntropyDecoder — expanded entropy decoder for progressive Huffman
// ============================================================

/// Expanded entropy decoder object for progressive Huffman decoding.
///
/// Mirrors the C `phuff_entropy_decoder` struct.
class PhuffEntropyDecoder {
  /// Bit buffer at start of MCU.
  final BitreadPermState bitstate = BitreadPermState();

  /// Other state at start of MCU.
  final PhuffSavableState saved = PhuffSavableState();

  /// MCUs left in this restart interval.
  int restartsToGo = 0;

  /// Derived tables (image lifespan).
  final List<DDerivedTbl?> derivedTbls = List<DDerivedTbl?>.filled(
    numHuffTbls,
    null,
  );

  /// Active table during an AC scan.
  DDerivedTbl? acDerivedTbl;

  /// Whether insufficient data has been reported.
  bool insufficientData = false;

  /// Cached working state and bit buffer, reused across MCUs to avoid
  /// per-MCU allocations (C keeps these on the stack).
  final BitreadWorkingState workState = BitreadWorkingState();
  final BitBufState workBuf = BitBufState();
  bool workStateInit = false;

  /// Cached per-MCU working copy of [saved] (C keeps this on the stack).
  final PhuffSavableState workSaved = PhuffSavableState();

  /// Cached suspension-undo position list for AC refinement (stack in C).
  final List<int> newnzPos = List<int>.filled(dctSize2, 0);
}

// ============================================================
// process_restart — check for restart marker & resynchronize
// ============================================================

/// Check for a restart marker & resynchronize decoder.
/// Returns `false` if must suspend.
bool processRestart(JpegDecompress cinfo) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyDecoder;

  // Throw away any unused bits remaining in bit buffer.
  final discardedBytes = entropy.bitstate.bitsLeft ~/ 8;
  cinfo.marker!.discardedBytes += discardedBytes;
  entropy.bitstate.bitsLeft = 0;

  // Advance past the RSTn marker.
  if (cinfo.marker!.readRestartMarker == null ||
      !(cinfo.marker!.readRestartMarker as bool Function(JpegDecompress))(
        cinfo,
      )) {
    return false;
  }

  // Re-initialize DC predictions to 0.
  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    entropy.saved.lastDcVal[ci] = 0;
  }

  // Re-init EOB run count.
  entropy.saved.eobRun = 0;

  // Reset restart counter.
  entropy.restartsToGo = cinfo.restartInterval;

  // Reset out-of-data flag, unless read_restart_marker left us smack up
  // against a marker.
  if (cinfo.unreadMarker == 0) {
    entropy.insufficientData = false;
    cinfo.entropy!.insufficientData = false;
  }

  return true;
}

// ============================================================
// start_pass_phuff_decoder — initialize for a progressive scan
// ============================================================

/// Initialize for a Huffman-compressed scan.
void startPassPhuffDecoder(JpegDecompress cinfo) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyDecoder;
  final isDcBand = cinfo.ss == 0;
  var bad = false;

  // Validate scan parameters.
  if (isDcBand) {
    if (cinfo.se != 0) bad = true;
  } else {
    // Need not check Ss/Se < 0 since they came from unsigned bytes.
    if (cinfo.ss > cinfo.se || cinfo.se >= dctSize2) bad = true;
    // AC scans may have only one component.
    if (cinfo.compsInScan != 1) bad = true;
  }
  if (cinfo.ah != 0) {
    // Successive approximation refinement scan: must have Al = Ah-1.
    if (cinfo.al != cinfo.ah - 1) bad = true;
  }
  if (cinfo.al > 13) bad = true;

  if (bad) {
    throw JpegError(
      'Invalid progressive scan parameters: Ss=${cinfo.ss}, Se=${cinfo.se}, Ah=${cinfo.ah}, Al=${cinfo.al}',
      JMessageCode.jerrBadProgression,
    );
  }

  // Update progression status, and verify that scan order is legal.
  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final cindex = cinfo.curCompInfo[ci].componentIndex;
    final coefBitPtr = cinfo.coefBits![cindex];
    final prevCoefBitPtr = cinfo.coefBits![cindex + cinfo.numComponents];
    if (!isDcBand && coefBitPtr[0] < 0) {
      // AC without prior DC scan — warning
    }
    final minSs = cinfo.ss < 1 ? cinfo.ss : 1;
    final maxSe = cinfo.se > 9 ? cinfo.se : 9;
    for (var coefi = minSs; coefi <= maxSe; coefi++) {
      if (cinfo.inputScanNumber > 1) {
        prevCoefBitPtr[coefi] = coefBitPtr[coefi];
      } else {
        prevCoefBitPtr[coefi] = 0;
      }
    }
    for (var coefi = cinfo.ss; coefi <= cinfo.se; coefi++) {
      final expected = coefBitPtr[coefi] < 0 ? 0 : coefBitPtr[coefi];
      if (cinfo.ah != expected) {
        // Bogus progression — warning
      }
      coefBitPtr[coefi] = cinfo.al;
    }
  }

  // Select MCU decoding routine.
  if (cinfo.ah == 0) {
    if (isDcBand) {
      cinfo.entropy!.decodeMcu = decodeMcuDcFirst;
    } else {
      cinfo.entropy!.decodeMcu = decodeMcuAcFirst;
    }
  } else {
    if (isDcBand) {
      cinfo.entropy!.decodeMcu = decodeMcuDcRefine;
    } else {
      cinfo.entropy!.decodeMcu = decodeMcuAcRefine;
    }
  }

  for (var ci = 0; ci < cinfo.compsInScan; ci++) {
    final compptr = cinfo.curCompInfo[ci];
    // Make sure requested tables are present, and compute derived tables.
    if (isDcBand) {
      if (cinfo.ah == 0) {
        // DC refinement needs no table.
        final tbl = compptr.dcTblNo;
        final htbl = cinfo.dcHuffTblPtrs[tbl]!;
        entropy.derivedTbls[tbl] = jpegMakeDDerivedTbl(
          true,
          htbl,
          dtbl: entropy.derivedTbls[tbl],
        );
      }
    } else {
      final tbl = compptr.acTblNo;
      final htbl = cinfo.acHuffTblPtrs[tbl]!;
      entropy.derivedTbls[tbl] = jpegMakeDDerivedTbl(
        false,
        htbl,
        dtbl: entropy.derivedTbls[tbl],
      );
      // Remember the single active table.
      entropy.acDerivedTbl = entropy.derivedTbls[tbl];
    }
    // Initialize DC predictions to 0.
    entropy.saved.lastDcVal[ci] = 0;
  }

  // Initialize bitread state variables.
  entropy.bitstate.bitsLeft = 0;
  entropy.bitstate.getBuffer = 0;
  entropy.insufficientData = false;
  cinfo.entropy!.insufficientData = false;

  // Initialize private state variables.
  entropy.saved.eobRun = 0;

  // Initialize restart counter.
  entropy.restartsToGo = cinfo.restartInterval;
}

// ============================================================
// _loadBitState — load bit reading state from cinfo
// ============================================================

/// Set up a [BitreadWorkingState] from the entropy decoder's permanent state.
/// The state object and fill callback are cached on the decoder and reused
/// across MCUs (C keeps this state on the stack).
BitreadWorkingState _loadBitState(
  JpegDecompress cinfo,
  PhuffEntropyDecoder entropy,
) {
  final state = entropy.workState;
  state.getBuffer = entropy.bitstate.getBuffer;
  state.bitsLeft = entropy.bitstate.bitsLeft;
  state.insufficientData = entropy.insufficientData;
  state.unreadMarker = cinfo.unreadMarker;
  // The source buffer info — these are set up by the caller or from cinfo.src.
  final src = cinfo.src!;
  state.inputBytes = src.buffer;
  state.inputOffset = src.nextInputByte;
  state.bytesInBuffer = src.bytesInBuffer;
  if (!entropy.workStateInit) {
    entropy.workStateInit = true;
    state.fillInputBuffer = () {
      if (src.fillInputBuffer == null || !src.fillInputBuffer!(cinfo)) {
        return false;
      }
      state.inputBytes = src.buffer;
      state.inputOffset = src.nextInputByte;
      state.bytesInBuffer = src.bytesInBuffer;
      return true;
    };
  }
  return state;
}

/// Save bit reading state back to the entropy decoder and cinfo.
/// [getBuffer]/[bitsLeft] are the local register values, which have the
/// latest bit positions (the state object is only updated by
/// jpegFillBitBuffer).
void _saveBitState(
  JpegDecompress cinfo,
  PhuffEntropyDecoder entropy,
  BitreadWorkingState state,
  int getBuffer,
  int bitsLeft,
) {
  entropy.bitstate.getBuffer = getBuffer;
  entropy.bitstate.bitsLeft = bitsLeft;
  entropy.insufficientData = state.insufficientData;
  // C has a single public insufficient_data flag; keep the public copy in
  // sync so the coefficient controller's last_good_iMCU_row tracking works.
  cinfo.entropy!.insufficientData = state.insufficientData;
  cinfo.unreadMarker = state.unreadMarker;
  final src = cinfo.src!;
  src.nextInputByte = state.inputOffset;
  src.bytesInBuffer = state.bytesInBuffer;
}

// ============================================================
// decode_mcu_DC_first — DC initial scan decoding
// ============================================================

/// MCU decoding for DC initial scan (either spectral selection, or first
/// pass of successive approximation).
bool decodeMcuDcFirst(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyDecoder;
  final al = cinfo.al;

  // Process restart marker if needed; may have to suspend.
  if (cinfo.restartInterval != 0 && entropy.restartsToGo == 0) {
    if (!processRestart(cinfo)) return false;
  }

  if (!entropy.insufficientData) {
    // Load up working state (bit-reader registers live in locals for the
    // whole MCU, as jdphuff.c does with register variables).
    final brState = _loadBitState(cinfo, entropy);
    int getBuffer = brState.getBuffer;
    int bitsLeft = brState.bitsLeft;
    final state = entropy.workSaved..setFrom(entropy.saved);
    final lastDcVal = state.lastDcVal;
    const int lookMask = (1 << huffLookahead) - 1;

    // Outer loop handles each block in the MCU.
    for (var blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
      final block = mcuData[blkn][0] as Int16List;
      final ci = cinfo.mcuMembership[blkn];
      final compptr = cinfo.curCompInfo[ci];
      final tbl = entropy.derivedTbls[compptr.dcTblNo]!;

      // Section F.2.2.1: decode the DC coefficient difference.
      // HUFF_DECODE with the lookahead fast path inlined.
      int s = 0;
      {
        int nb = 0;
        bool slow = false;
        if (bitsLeft < huffLookahead) {
          if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, 0)) {
            return false;
          }
          getBuffer = brState.getBuffer;
          bitsLeft = brState.bitsLeft;
          if (bitsLeft < huffLookahead) {
            nb = 1;
            slow = true;
          }
        }
        if (!slow) {
          final e =
              tbl.lookup[(getBuffer >> (bitsLeft - huffLookahead)) & lookMask];
          nb = e >> huffLookahead;
          if (nb <= huffLookahead) {
            bitsLeft -= nb;
            s = e & lookMask;
          } else {
            slow = true;
          }
        }
        if (slow) {
          s = jpegHuffDecode(brState, getBuffer, bitsLeft, tbl, nb);
          if (s < 0) return false;
          getBuffer = brState.getBuffer;
          bitsLeft = brState.bitsLeft;
        }
      }

      if (s != 0) {
        if (bitsLeft < s) {
          if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, s)) {
            return false;
          }
          getBuffer = brState.getBuffer;
          bitsLeft = brState.bitsLeft;
        }
        final r = (getBuffer >> (bitsLeft -= s)) & ((1 << s) - 1);
        s = r + (((r - (1 << (s - 1))) >> 63) & ((-1 << s) + 1));
      }

      // Convert DC difference to actual value, update last_dc_val.
      s += lastDcVal[ci];
      lastDcVal[ci] = s;
      // Scale and output the coefficient (jpeg_natural_order[0] = 0).
      block[0] = s << al;
    }

    // Completed MCU, so update state.
    _saveBitState(cinfo, entropy, brState, getBuffer, bitsLeft);
    entropy.saved.setFrom(state);
  }

  // Account for restart interval.
  if (cinfo.restartInterval != 0) entropy.restartsToGo--;

  return true;
}

// ============================================================
// decode_mcu_AC_first — AC initial scan decoding
// ============================================================

/// MCU decoding for AC initial scan (either spectral selection, or first
/// pass of successive approximation).
bool decodeMcuAcFirst(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyDecoder;
  final se = cinfo.se;
  final al = cinfo.al;

  // Process restart marker if needed; may have to suspend.
  if (cinfo.restartInterval != 0 && entropy.restartsToGo == 0) {
    if (!processRestart(cinfo)) return false;
  }

  if (!entropy.insufficientData) {
    // Load up working state.
    // We can avoid loading/saving bitread state if in an EOB run.
    var eobRun = entropy.saved.eobRun; // only part of saved state we need

    // There is always only one block per MCU.
    if (eobRun > 0) {
      eobRun--; // process it now (we do nothing)
    } else {
      final brState = _loadBitState(cinfo, entropy);
      int getBuffer = brState.getBuffer;
      int bitsLeft = brState.bitsLeft;
      final block = mcuData[0][0] as Int16List;
      final tbl = entropy.acDerivedTbl!;
      // Hoist the lazily-initialized global: a top-level `final` pays an
      // initialization check on every read inside the coefficient loop.
      final Int32List naturalOrder = jpegNaturalOrder;
      final lookup = tbl.lookup;
      const int lookMask = (1 << huffLookahead) - 1;

      var k = cinfo.ss;
      while (k <= se) {
        // HUFF_DECODE with the lookahead fast path inlined.
        int s = 0;
        {
          int nb = 0;
          bool slow = false;
          if (bitsLeft < huffLookahead) {
            if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, 0)) {
              return false;
            }
            getBuffer = brState.getBuffer;
            bitsLeft = brState.bitsLeft;
            if (bitsLeft < huffLookahead) {
              nb = 1;
              slow = true;
            }
          }
          if (!slow) {
            final e =
                lookup[(getBuffer >> (bitsLeft - huffLookahead)) & lookMask];
            nb = e >> huffLookahead;
            if (nb <= huffLookahead) {
              bitsLeft -= nb;
              s = e & lookMask;
            } else {
              slow = true;
            }
          }
          if (slow) {
            s = jpegHuffDecode(brState, getBuffer, bitsLeft, tbl, nb);
            if (s < 0) return false;
            getBuffer = brState.getBuffer;
            bitsLeft = brState.bitsLeft;
          }
        }

        final r = s >> 4;
        final sv = s & 15;
        if (sv != 0) {
          k += r;
          if (bitsLeft < sv) {
            if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, sv)) {
              return false;
            }
            getBuffer = brState.getBuffer;
            bitsLeft = brState.bitsLeft;
          }
          final v = (getBuffer >> (bitsLeft -= sv)) & ((1 << sv) - 1);
          final extended =
              v + (((v - (1 << (sv - 1))) >> 63) & ((-1 << sv) + 1));
          // Scale and output coefficient in natural (dezigzagged) order.
          block[naturalOrder[k]] = extended << al;
        } else {
          if (r == 15) {
            k += 15; // ZRL: skip 15 zeroes in band
          } else {
            // EOBr, run length is 2^r + appended bits.
            eobRun = 1 << r;
            if (r != 0) {
              if (bitsLeft < r) {
                if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, r)) {
                  return false;
                }
                getBuffer = brState.getBuffer;
                bitsLeft = brState.bitsLeft;
              }
              final extra = (getBuffer >> (bitsLeft -= r)) & ((1 << r) - 1);
              eobRun += extra;
            }
            eobRun--; // this band is processed at this moment
            break; // force end-of-band
          }
        }
        k++;
      }

      _saveBitState(cinfo, entropy, brState, getBuffer, bitsLeft);
    }

    // Completed MCU, so update state.
    entropy.saved.eobRun = eobRun;
  }

  // Account for restart interval.
  if (cinfo.restartInterval != 0) entropy.restartsToGo--;

  return true;
}

// ============================================================
// decode_mcu_DC_refine — DC successive approximation refinement
// ============================================================

/// MCU decoding for DC successive approximation refinement scan.
bool decodeMcuDcRefine(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyDecoder;
  final p1 = 1 << cinfo.al; // 1 in the bit position being coded

  // Process restart marker if needed; may have to suspend.
  if (cinfo.restartInterval != 0 && entropy.restartsToGo == 0) {
    if (!processRestart(cinfo)) return false;
  }

  // Not worth the cycles to check insufficient_data here,
  // since we will not change the data anyway if we read zeroes.

  // Load up working state.
  final brState = _loadBitState(cinfo, entropy);
  int getBuffer = brState.getBuffer;
  int bitsLeft = brState.bitsLeft;

  // Outer loop handles each block in the MCU.
  for (var blkn = 0; blkn < cinfo.blocksInMcu; blkn++) {
    final block = mcuData[blkn][0] as Int16List;

    // Encoded data is simply the next bit of the two's-complement DC value.
    if (bitsLeft < 1) {
      if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, 1)) {
        return false;
      }
      getBuffer = brState.getBuffer;
      bitsLeft = brState.bitsLeft;
    }
    if (((getBuffer >> (bitsLeft -= 1)) & 1) != 0) {
      block[0] |= p1;
    }
    // Note: since we use |=, repeating the assignment later is safe.
  }

  // Completed MCU, so update state.
  _saveBitState(cinfo, entropy, brState, getBuffer, bitsLeft);

  // Account for restart interval.
  if (cinfo.restartInterval != 0) entropy.restartsToGo--;

  return true;
}

// ============================================================
// decode_mcu_AC_refine — AC successive approximation refinement
// ============================================================

/// MCU decoding for AC successive approximation refinement scan.
bool decodeMcuAcRefine(JpegDecompress cinfo, List<JBlockRow> mcuData) {
  final entropy = cinfo.entropy!.impl as PhuffEntropyDecoder;
  final se = cinfo.se;
  final p1 = 1 << cinfo.al; // 1 in the bit position being coded
  final m1 = (-1) << cinfo.al; // -1 in the bit position being coded

  // Process restart marker if needed; may have to suspend.
  if (cinfo.restartInterval != 0 && entropy.restartsToGo == 0) {
    if (!processRestart(cinfo)) return false;
  }

  if (!entropy.insufficientData) {
    // Load up working state.
    final brState = _loadBitState(cinfo, entropy);
    int getBuffer = brState.getBuffer;
    int bitsLeft = brState.bitsLeft;
    var eobRun = entropy.saved.eobRun;

    // There is always only one block per MCU.
    final block = mcuData[0][0] as Int16List;
    final tbl = entropy.acDerivedTbl!;
    final lookup = tbl.lookup;
    const int lookMask = (1 << huffLookahead) - 1;
    // Hoist the lazily-initialized global: a top-level `final` pays an
    // initialization check on every read inside the coefficient loops.
    final Int32List naturalOrder = jpegNaturalOrder;

    // If we are forced to suspend, we must undo the assignments to any newly
    // nonzero coefficients in the block.
    var numNewnz = 0;
    final newnzPos = entropy.newnzPos;

    // Initialize coefficient loop counter to start of band.
    var k = cinfo.ss;

    if (eobRun == 0) {
      for (; k <= se; k++) {
        // HUFF_DECODE with the lookahead fast path inlined.
        int s = 0;
        {
          int nb = 0;
          bool slow = false;
          if (bitsLeft < huffLookahead) {
            if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, 0)) {
              while (numNewnz > 0) {
                block[newnzPos[--numNewnz]] = 0;
              }
              return false;
            }
            getBuffer = brState.getBuffer;
            bitsLeft = brState.bitsLeft;
            if (bitsLeft < huffLookahead) {
              nb = 1;
              slow = true;
            }
          }
          if (!slow) {
            final e =
                lookup[(getBuffer >> (bitsLeft - huffLookahead)) & lookMask];
            nb = e >> huffLookahead;
            if (nb <= huffLookahead) {
              bitsLeft -= nb;
              s = e & lookMask;
            } else {
              slow = true;
            }
          }
          if (slow) {
            s = jpegHuffDecode(brState, getBuffer, bitsLeft, tbl, nb);
            if (s < 0) {
              while (numNewnz > 0) {
                block[newnzPos[--numNewnz]] = 0;
              }
              return false;
            }
            getBuffer = brState.getBuffer;
            bitsLeft = brState.bitsLeft;
          }
        }

        int r = s >> 4;
        s &= 15;
        if (s != 0) {
          if (s != 1) {
            // Size of new coef should always be 1 — warning
          }
          if (bitsLeft < 1) {
            if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, 1)) {
              // undo
              while (numNewnz > 0) {
                block[newnzPos[--numNewnz]] = 0;
              }
              return false;
            }
            getBuffer = brState.getBuffer;
            bitsLeft = brState.bitsLeft;
          }
          if (((getBuffer >> (bitsLeft -= 1)) & 1) != 0) {
            s = p1; // newly nonzero coef is positive
          } else {
            s = m1; // newly nonzero coef is negative
          }
        } else {
          if (r != 15) {
            // EOBr, run length is 2^r + appended bits.
            eobRun = 1 << r;
            if (r != 0) {
              if (bitsLeft < r) {
                if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, r)) {
                  while (numNewnz > 0) {
                    block[newnzPos[--numNewnz]] = 0;
                  }
                  return false;
                }
                getBuffer = brState.getBuffer;
                bitsLeft = brState.bitsLeft;
              }
              final extra = (getBuffer >> (bitsLeft -= r)) & ((1 << r) - 1);
              eobRun += extra;
            }
            break; // rest of block is handled by EOB logic
          }
          // note s = 0 for processing ZRL
        }

        // Advance over already-nonzero coefs and r still-zero coefs,
        // appending correction bits to the nonzeroes.
        do {
          final pos = naturalOrder[k];
          final coef = block[pos];
          if (coef != 0) {
            if (bitsLeft < 1) {
              if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, 1)) {
                while (numNewnz > 0) {
                  block[newnzPos[--numNewnz]] = 0;
                }
                return false;
              }
              getBuffer = brState.getBuffer;
              bitsLeft = brState.bitsLeft;
            }
            if (((getBuffer >> (bitsLeft -= 1)) & 1) != 0) {
              if ((coef & p1) == 0) {
                // do nothing if already set it
                if (coef >= 0) {
                  block[pos] = coef + p1;
                } else {
                  block[pos] = coef + m1;
                }
              }
            }
          } else {
            if (--r < 0) break; // reached target zero coefficient
          }
          k++;
        } while (k <= se);

        if (s != 0) {
          final pos = naturalOrder[k];
          // Output newly nonzero coefficient.
          block[pos] = s;
          // Remember its position in case we have to suspend.
          newnzPos[numNewnz++] = pos;
        }
      }
    }

    if (eobRun > 0) {
      // Scan any remaining coefficient positions after the end-of-band.
      // Append a correction bit to each already-nonzero coefficient.
      for (; k <= se; k++) {
        final pos = naturalOrder[k];
        final coef = block[pos];
        if (coef != 0) {
          if (bitsLeft < 1) {
            if (!jpegFillBitBuffer(brState, getBuffer, bitsLeft, 1)) {
              while (numNewnz > 0) {
                block[newnzPos[--numNewnz]] = 0;
              }
              return false;
            }
            getBuffer = brState.getBuffer;
            bitsLeft = brState.bitsLeft;
          }
          if (((getBuffer >> (bitsLeft -= 1)) & 1) != 0) {
            if ((coef & p1) == 0) {
              if (coef >= 0) {
                block[pos] = coef + p1;
              } else {
                block[pos] = coef + m1;
              }
            }
          }
        }
      }
      // Count one block completed in EOB run.
      eobRun--;
    }

    // Completed MCU, so update state.
    _saveBitState(cinfo, entropy, brState, getBuffer, bitsLeft);
    entropy.saved.eobRun = eobRun;
  }

  // Account for restart interval.
  if (cinfo.restartInterval != 0) entropy.restartsToGo--;

  return true;
}

// ============================================================
// jinit_phuff_decoder — module initialization
// ============================================================

/// Module initialization routine for progressive Huffman entropy decoding.
void jinitPhuffDecoder(JpegDecompress cinfo) {
  final entropy = PhuffEntropyDecoder();
  cinfo.entropy = JpegEntropyDecoder();
  cinfo.entropy!.impl = entropy;
  cinfo.entropy!.startPass = startPassPhuffDecoderWrapper;
  cinfo.entropy!.decodeMcu = null; // set by start_pass
  cinfo.entropy!.processRestart = processRestartWrapper;

  // Store the entropy decoder instance.
  // Create progression status table.
  cinfo.coefBits = List<List<int>>.generate(
    cinfo.numComponents * 2,
    (_) => List<int>.filled(dctSize2, -1),
  );
}

/// Wrapper for start_pass.
void startPassPhuffDecoderWrapper(JpegDecompress cinfo) {
  startPassPhuffDecoder(cinfo);
}

/// Wrapper for process_restart.
bool processRestartWrapper(JpegDecompress cinfo) {
  return processRestart(cinfo);
}
