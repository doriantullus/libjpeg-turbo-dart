/*
 * jmemmgr.dart
 *
 * Dart port of jmemmgr.c + jmemnbs.c
 * Memory manager for the JPEG library.
 *
 * In Dart, we don't need the complex memory management of the C version
 * (with its pool-based allocation and backing store). Dart's garbage collector
 * handles memory reclamation. We provide a simplified memory manager that
 * maintains the same API surface for compatibility.
 *
 * Copyright (C) 1991-1997 Thomas G. Lane
 * libjpeg-turbo Modifications: Copyright (C) 2024-2026 D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

import 'dart:typed_data';

import 'jpeglib.dart';

// Sample rows are allocated as Uint16List (2..16-bit precisions all fit) and
// coefficient blocks as Int16List, matching the C JSAMPLE/JCOEF element
// types.  Both implement List<int>, so the JSampRow/JBlock typedefs are
// unchanged; the typed backing stores are much faster and more compact.
// Int16List stores wrap to 16 bits exactly like C's (JCOEF) casts.

JSampRow _newSampRow(int samplesPerRow) => Uint16List(samplesPerRow);

JBlock _newBlock() => Int16List(dctSize2);

/// Initialize the memory manager.
void jinitMemoryMgr(JpegCommon cinfo) {
  final mem = JpegMemoryMgr();

  mem.allocSmall = (JpegCommon cinfo, int poolId, int size) {
    // In Dart, we just return a growable list of the requested size.
    // For structured data, callers will create specific types.
    return List<dynamic>.filled(size ~/ 8, 0); // simplified
  };

  mem.allocLarge = (JpegCommon cinfo, int poolId, int size) {
    return List<dynamic>.filled(size ~/ 8, 0);
  };

  mem.allocSarray =
      (JpegCommon cinfo, int poolId, int samplesPerRow, int numRows) {
        return List<JSampRow>.generate(
          numRows,
          (_) => _newSampRow(samplesPerRow),
        );
      };

  mem.allocBarray =
      (JpegCommon cinfo, int poolId, int blocksPerRow, int numRows) {
        return List<JBlockRow>.generate(
          numRows,
          (_) => List<JBlock>.generate(blocksPerRow, (_) => _newBlock()),
        );
      };

  mem.requestVirtSarray =
      (
        JpegCommon cinfo,
        int poolId,
        bool preZero,
        int samplesPerRow,
        int numRows,
        int maxAccess,
      ) {
        final ptr = JvirtSarrayPtr();
        ptr.preZero = preZero;
        ptr.samplesPerRow = samplesPerRow;
        ptr.numRows = numRows;
        ptr.maxAccess = maxAccess;
        return ptr;
      };

  mem.requestVirtBarray =
      (
        JpegCommon cinfo,
        int poolId,
        bool preZero,
        int blocksPerRow,
        int numRows,
        int maxAccess,
      ) {
        final ptr = JvirtBarrayPtr();
        ptr.preZero = preZero;
        ptr.blocksPerRow = blocksPerRow;
        ptr.numRows = numRows;
        ptr.maxAccess = maxAccess;
        return ptr;
      };

  mem.realizeVirtArrays = (JpegCommon cinfo) {
    // In Dart, we allocate the full array immediately.
    // No backing store needed.
    for (int pool = 0; pool < cinfo.mem!.pools.length; pool++) {
      for (var obj in cinfo.mem!.pools[pool]) {
        if (obj is JvirtSarrayPtr) {
          obj.data = List<JSampRow>.generate(
            obj.numRows,
            (_) => _newSampRow(obj.samplesPerRow),
          );
          obj.realized = true;
        } else if (obj is JvirtBarrayPtr) {
          obj.data = List<JBlockRow>.generate(
            obj.numRows,
            (_) => List<JBlock>.generate(obj.blocksPerRow, (_) => _newBlock()),
          );
          obj.realized = true;
        }
      }
    }
  };

  mem.accessVirtSarray =
      (
        JpegCommon cinfo,
        JvirtSarrayPtr ptr,
        int startRow,
        int numRows,
        bool writable,
      ) {
        if (!ptr.realized) {
          ptr.data = List<JSampRow>.generate(
            ptr.numRows,
            (_) => _newSampRow(ptr.samplesPerRow),
          );
          ptr.realized = true;
        }
        ptr.startRow = startRow;
        ptr.dirty = writable;
        // Return a view of the requested rows
        if (startRow + numRows > ptr.data!.length) {
          // Grow if needed
          while (ptr.data!.length < startRow + numRows) {
            ptr.data!.add(_newSampRow(ptr.samplesPerRow));
          }
        }
        return ptr.data!.sublist(startRow, startRow + numRows);
      };

  mem.accessVirtBarray =
      (
        JpegCommon cinfo,
        JvirtBarrayPtr ptr,
        int startRow,
        int numRows,
        bool writable,
      ) {
        if (!ptr.realized) {
          ptr.data = List<JBlockRow>.generate(
            ptr.numRows,
            (_) => List<JBlock>.generate(ptr.blocksPerRow, (_) => _newBlock()),
          );
          ptr.realized = true;
        }
        ptr.startRow = startRow;
        ptr.dirty = writable;
        if (startRow + numRows > ptr.data!.length) {
          while (ptr.data!.length < startRow + numRows) {
            ptr.data!.add(
              List<JBlock>.generate(ptr.blocksPerRow, (_) => _newBlock()),
            );
          }
        }
        return ptr.data!.sublist(startRow, startRow + numRows);
      };

  mem.freePool = (JpegCommon cinfo, int poolId) {
    // In Dart, just clear the pool list. GC will reclaim memory.
    if (poolId >= 0 && poolId < cinfo.mem!.pools.length) {
      cinfo.mem!.pools[poolId].clear();
    }
  };

  mem.selfDestruct = (JpegCommon cinfo) {
    // In Dart, just clear all pools. GC handles the rest.
    for (var pool in cinfo.mem!.pools) {
      pool.clear();
    }
  };

  cinfo.mem = mem;
}

/// Allocate a quantization table.
JQuantTbl jpegAllocQuantTable(JpegCommon cinfo) {
  final tbl = JQuantTbl();
  tbl.sentTable = false;
  return tbl;
}

/// Allocate a Huffman table.
JHuffTbl jpegAllocHuffTable(JpegCommon cinfo) {
  final tbl = JHuffTbl();
  tbl.sentTable = false;
  return tbl;
}
