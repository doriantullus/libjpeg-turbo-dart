/*
 * transupp.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1997-2019, Thomas G. Lane, Guido Vollbeding.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2010, 2017, 2021-2022, 2024, 2026, D. R. Commander.
 * Copyright (C) 2026, Ricardo M. Ferreira.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains image transformation routines and other utility code
 * used by the jpegtran sample application.  These are NOT part of the core
 * JPEG library.  But we keep these routines separate from jpegtran.c to
 * ease the task of maintaining jpegtran-like programs that have other user
 * interfaces.
 */

import 'dart:typed_data';

import 'jpeglib.dart';
import 'jerror.dart';
import 'jutils.dart';
import 'jcparam.dart' show jpegSetColorspace;
import 'jdapimin.dart' show jpegSaveMarkers;

// ============================================================
// Enable/disable transforms
// ============================================================

const bool transformsSupported = true;

// ============================================================
// Transform codes
// ============================================================

/// Codes for supported types of image transformations.
enum JXformCode {
  none, // no transformation
  flipH, // horizontal flip
  flipV, // vertical flip
  transpose, // transpose across UL-to-LR axis
  transverse, // transpose across UR-to-LL axis
  rot90, // 90-degree clockwise rotation
  rot180, // 180-degree rotation
  rot270, // 270-degree clockwise (or 90 ccw)
  wipe, // wipe
  drop, // drop
  roll, // roll (shift with wraparound)
}

// ============================================================
// Crop parameter codes
// ============================================================

/// Codes for crop parameters, which can individually be unspecified,
/// positive or negative for xoffset or yoffset,
/// positive or force or reflect for width or height.
enum JCropCode { unset, pos, neg, force, reflect }

// ============================================================
// Copy option codes
// ============================================================

enum JCopyOption {
  none, // copy no optional markers
  comments, // copy only comment (COM) markers
  all, // copy all optional markers
  allExceptIcc, // copy all optional markers except APP2
  icc, // copy only ICC profile (APP2) markers
}

const JCopyOption jcopyoptDefault = JCopyOption.comments;

// ============================================================
// Transform parameters struct
// ============================================================

/// Transform parameters struct.
/// NB: application must not change any elements of this struct after
/// calling jtransformRequestWorkspace.
class JpegTransformInfo {
  // Options: set by caller
  JXformCode transform = JXformCode.none; // image transform operator
  bool perfect = false; // if TRUE, fail if partial MCUs are requested
  bool trim = false; // if TRUE, trim partial MCUs as needed
  bool forceGrayscale = false; // if TRUE, convert color image to grayscale
  bool crop = false; // if TRUE, crop or wipe source image, or drop
  bool slowHflip = false; // if TRUE, use slower double-buffered flip_h

  // Crop parameters: application need not set these unless crop is TRUE.
  int cropWidth = 0; // Width of selected region
  JCropCode cropWidthSet = JCropCode.unset; // (force-disables adjustment)
  int cropHeight = 0; // Height of selected region
  JCropCode cropHeightSet = JCropCode.unset;
  int cropXoffset = 0; // X offset of selected region
  JCropCode cropXoffsetSet =
      JCropCode.unset; // (negative measures from right edge)
  int cropYoffset = 0; // Y offset of selected region
  JCropCode cropYoffsetSet = JCropCode.unset;

  // Drop parameters: set by caller for drop request
  JpegDecompress? dropPtr;
  List<JvirtBarrayPtr>? dropCoefArrays;

  // Internal workspace: caller should not touch these
  int numComponents = 0; // # of components in workspace
  List<JvirtBarrayPtr>? workspaceCoefArrays; // workspace for transformations
  int outputWidth = 0; // cropped destination dimensions
  int outputHeight = 0;
  int xCropOffset = 0; // destination crop offsets measured in iMCUs
  int yCropOffset = 0;
  int dropWidth = 0; // drop/wipe dimensions measured in iMCUs
  int dropHeight = 0;
  int iMCUSampleWidth = 0; // destination iMCU size
  int iMCUSampleHeight = 0;
}

// ============================================================
// Helper: dstinfo min DCT scaled size accessors
// ============================================================

int _dstInfoMinDctHScaledSize(JpegCompress dstinfo) =>
    dstinfo.minDctHScaledSize;
int _dstInfoMinDctVScaledSize(JpegCompress dstinfo) =>
    dstinfo.minDctVScaledSize;

int _srcInfoMinDctHScaledSize(JpegDecompress srcinfo) =>
    srcinfo.minDctHScaledSize;
int _srcInfoMinDctVScaledSize(JpegDecompress srcinfo) =>
    srcinfo.minDctVScaledSize;

// ============================================================
// Quantization adjustment helpers
// ============================================================

/// Dequantize a component: multiply by source quant table, divide by dest.
void _dequantComp(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JvirtBarrayPtr coefArray,
  JQuantTbl qtblptr1,
) {
  final qtblptr = compptr.quantTable!;
  for (
    int blkY = 0;
    blkY < compptr.heightInBlocks;
    blkY += compptr.vSampFactor
  ) {
    final buffer = cinfo.mem!.accessVirtBarray!(
      cinfo,
      coefArray,
      blkY,
      compptr.vSampFactor,
      true,
    );
    for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
      for (int blkX = 0; blkX < compptr.widthInBlocks; blkX++) {
        final ptr = buffer[offsetY][blkX];
        for (int k = 0; k < dctSize2; k++) {
          if (qtblptr.quantval[k] != qtblptr1.quantval[k]) {
            ptr[k] = ptr[k] * qtblptr.quantval[k];
            if (qtblptr1.quantval[k] != 0) {
              ptr[k] = ptr[k] ~/ qtblptr1.quantval[k];
            }
          }
        }
      }
    }
  }
}

/// Requantize a component: multiply by source quant, divide by dest with rounding.
void _requantComp(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JvirtBarrayPtr coefArray,
  JQuantTbl qtblptr1,
) {
  final qtblptr = compptr.quantTable!;
  for (
    int blkY = 0;
    blkY < compptr.heightInBlocks;
    blkY += compptr.vSampFactor
  ) {
    final buffer = cinfo.mem!.accessVirtBarray!(
      cinfo,
      coefArray,
      blkY,
      compptr.vSampFactor,
      true,
    );
    for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
      for (int blkX = 0; blkX < compptr.widthInBlocks; blkX++) {
        final ptr = buffer[offsetY][blkX];
        for (int k = 0; k < dctSize2; k++) {
          int temp = qtblptr.quantval[k];
          int qval = qtblptr1.quantval[k];
          if (temp != qval && qval != 0) {
            temp *= ptr[k];
            // The following quantization code is copied from jcdctmgr.c
            if (temp < 0) {
              temp = -temp;
              temp += qval >> 1; // for rounding
              if (temp >= qval)
                temp = temp ~/ qval;
              else
                temp = 0;
              temp = -temp;
            } else {
              temp += qval >> 1; // for rounding
              if (temp >= qval)
                temp = temp ~/ qval;
              else
                temp = 0;
            }
            ptr[k] = temp;
          }
        }
      }
    }
  }
}

/// Calculate largest common denominator using Euclid's algorithm.
int _largestCommonDenominator(int a, int b) {
  if (a == 0) return b;
  if (b == 0) return a;
  int c;
  do {
    c = a % b;
    a = b;
    b = c;
  } while (c != 0);
  return a;
}

/// Adjust quantization tables for drop operation.
void _adjustQuant(
  JpegDecompress srcinfo,
  List<JvirtBarrayPtr> srcCoefArrays,
  JpegDecompress dropinfo,
  List<JvirtBarrayPtr> dropCoefArrays,
  bool trim,
  JpegCompress dstinfo,
) {
  for (
    int ci = 0;
    ci < dstinfo.numComponents && ci < dropinfo.numComponents;
    ci++
  ) {
    final compptr1 = srcinfo.compInfo[ci];
    final compptr2 = dropinfo.compInfo[ci];
    final qtblptr1 = compptr1.quantTable;
    if (qtblptr1 == null) {
      errexit1(srcinfo, JMessageCode.jerrNoQuantTable, compptr1.quantTblNo);
    }
    final qtblptr2 = compptr2.quantTable;
    if (qtblptr2 == null) {
      errexit1(dropinfo, JMessageCode.jerrNoQuantTable, compptr2.quantTblNo);
    }
    for (int k = 0; k < dctSize2; k++) {
      if (qtblptr1.quantval[k] != qtblptr2.quantval[k]) {
        if (trim) {
          _requantComp(dropinfo, compptr2, dropCoefArrays[ci], qtblptr1);
        } else {
          final qtblptr3 = dstinfo.quantTblPtrs[compptr1.quantTblNo]!;
          for (int k2 = 0; k2 < dctSize2; k2++) {
            if (qtblptr1.quantval[k2] != qtblptr2.quantval[k2]) {
              qtblptr3.quantval[k2] = _largestCommonDenominator(
                qtblptr1.quantval[k2],
                qtblptr2.quantval[k2],
              );
            }
          }
          _dequantComp(srcinfo, compptr1, srcCoefArrays[ci], qtblptr3);
          _dequantComp(dropinfo, compptr2, dropCoefArrays[ci], qtblptr3);
        }
        break;
      }
    }
  }
}

// ============================================================
// Drop (insert) operation
// ============================================================

void _doDrop(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  JpegDecompress dropinfo,
  List<JvirtBarrayPtr> dropCoefArrays,
  int dropWidth,
  int dropHeight,
) {
  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = dropWidth * compptr.hSampFactor;
    int compHeight = dropHeight * compptr.vSampFactor;
    int xDropBlocks = xCropOffset * compptr.hSampFactor;
    int yDropBlocks = yCropOffset * compptr.vSampFactor;
    for (int blkY = 0; blkY < compHeight; blkY += compptr.vSampFactor) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        srcCoefArrays[ci],
        blkY + yDropBlocks,
        compptr.vSampFactor,
        true,
      );
      if (ci < dropinfo.numComponents) {
        final srcBuffer = dropinfo.mem!.accessVirtBarray!(
          dropinfo,
          dropCoefArrays[ci],
          blkY,
          compptr.vSampFactor,
          false,
        );
        for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
          // C: jcopy_block_row(src_buffer[offset_y],
          //                    dst_buffer[offset_y] + x_drop_blocks,
          //                    comp_width);
          // Copy coefficient values in place; the destination blocks must
          // not be replaced by new objects, since the virtual array rows
          // share block references.
          final srcRow = srcBuffer[offsetY];
          final dstRow = dstBuffer[offsetY];
          for (int blkX = 0; blkX < compWidth; blkX++) {
            final srcBlk = srcRow[blkX];
            final dstBlk = dstRow[blkX + xDropBlocks];
            for (int k = 0; k < dctSize2; k++) {
              dstBlk[k] = srcBlk[k];
            }
          }
        }
      } else {
        for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
          for (int blkX = 0; blkX < compWidth; blkX++) {
            for (int k = 0; k < dctSize2; k++) {
              dstBuffer[offsetY][blkX + xDropBlocks][k] = 0;
            }
          }
        }
      }
    }
  }
}

/// Copy one coefficient block's values into an existing destination block.
/// Mirrors the C jcopy_block_row semantics: block objects in the virtual
/// arrays are never replaced (they must remain Int16List for the typed
/// entropy encoders); only their contents change.
void _copyBlockInto(JBlock src, JBlock dst) {
  final Int16List s = src as Int16List;
  final Int16List d = dst as Int16List;
  for (int k = 0; k < dctSize2; k++) {
    d[k] = s[k];
  }
}

// ============================================================
// Crop operations
// ============================================================

void _doCrop(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int xCropBlocks = xCropOffset * compptr.hSampFactor;
    int yCropBlocks = yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      final srcBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        srcCoefArrays[ci],
        dstBlkY + yCropBlocks,
        compptr.vSampFactor,
        false,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        for (int blkX = 0; blkX < compptr.widthInBlocks; blkX++) {
          _copyBlockInto(
            srcBuffer[offsetY][blkX + xCropBlocks],
            dstBuffer[offsetY][blkX],
          );
        }
      }
    }
  }
}

void _doCropExtZero(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  JpegTransformInfo info,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuCols =
      srcinfo.outputWidth ~/
      (dstinfo.maxHSampFactor * _dstInfoMinDctHScaledSize(dstinfo));
  int mcuRows =
      srcinfo.outputHeight ~/
      (dstinfo.maxVSampFactor * _dstInfoMinDctVScaledSize(dstinfo));
  if (!info.trim) {
    int mcuWidth, mcuHeight;
    if (info.numComponents == 1) {
      mcuWidth = _srcInfoMinDctHScaledSize(srcinfo);
      mcuHeight = _srcInfoMinDctVScaledSize(srcinfo);
    } else {
      mcuWidth = srcinfo.maxHSampFactor * _srcInfoMinDctHScaledSize(srcinfo);
      mcuHeight = srcinfo.maxVSampFactor * _srcInfoMinDctVScaledSize(srcinfo);
    }
    if (srcinfo.outputWidth % mcuWidth != 0) mcuCols++;
    if (srcinfo.outputHeight % mcuHeight != 0) mcuRows++;
  }

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = mcuCols * compptr.hSampFactor;
    int compHeight = mcuRows * compptr.vSampFactor;
    int xCropBlocks = info.xCropOffset * compptr.hSampFactor;
    int yCropBlocks = info.yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      if (dstinfo.jpegHeight > srcinfo.outputHeight) {
        if (dstBlkY < yCropBlocks || dstBlkY >= yCropBlocks + compHeight) {
          for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
            for (int blkX = 0; blkX < compptr.widthInBlocks; blkX++) {
              for (int k = 0; k < dctSize2; k++) {
                dstBuffer[offsetY][blkX][k] = 0;
              }
            }
          }
          continue;
        }
        final srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          dstBlkY - yCropBlocks,
          compptr.vSampFactor,
          false,
        );
        for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
          if (dstinfo.jpegWidth > srcinfo.outputWidth) {
            if (xCropBlocks > 0) {
              for (int blkX = 0; blkX < xCropBlocks; blkX++) {
                for (int k = 0; k < dctSize2; k++) {
                  dstBuffer[offsetY][blkX][k] = 0;
                }
              }
            }
            for (int blkX = 0; blkX < compWidth; blkX++) {
              _copyBlockInto(
                srcBuffer[offsetY][blkX],
                dstBuffer[offsetY][blkX + xCropBlocks],
              );
            }
            if (compptr.widthInBlocks > xCropBlocks + compWidth) {
              for (
                int blkX = xCropBlocks + compWidth;
                blkX < compptr.widthInBlocks;
                blkX++
              ) {
                for (int k = 0; k < dctSize2; k++) {
                  dstBuffer[offsetY][blkX][k] = 0;
                }
              }
            }
          } else {
            for (int blkX = 0; blkX < compptr.widthInBlocks; blkX++) {
              _copyBlockInto(
                srcBuffer[offsetY][blkX + xCropBlocks],
                dstBuffer[offsetY][blkX],
              );
            }
          }
        }
      } else {
        final srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          dstBlkY + yCropBlocks,
          compptr.vSampFactor,
          false,
        );
        for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
          if (dstinfo.jpegWidth > srcinfo.outputWidth) {
            if (xCropBlocks > 0) {
              for (int blkX = 0; blkX < xCropBlocks; blkX++) {
                for (int k = 0; k < dctSize2; k++) {
                  dstBuffer[offsetY][blkX][k] = 0;
                }
              }
            }
            for (int blkX = 0; blkX < compWidth; blkX++) {
              _copyBlockInto(
                srcBuffer[offsetY][blkX],
                dstBuffer[offsetY][blkX + xCropBlocks],
              );
            }
            if (compptr.widthInBlocks > xCropBlocks + compWidth) {
              for (
                int blkX = xCropBlocks + compWidth;
                blkX < compptr.widthInBlocks;
                blkX++
              ) {
                for (int k = 0; k < dctSize2; k++) {
                  dstBuffer[offsetY][blkX][k] = 0;
                }
              }
            }
          } else {
            for (int blkX = 0; blkX < compptr.widthInBlocks; blkX++) {
              _copyBlockInto(
                srcBuffer[offsetY][blkX + xCropBlocks],
                dstBuffer[offsetY][blkX],
              );
            }
          }
        }
      }
    }
  }
}

void _doCropExtFlat(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  JpegTransformInfo info,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuCols =
      srcinfo.outputWidth ~/
      (dstinfo.maxHSampFactor * _dstInfoMinDctHScaledSize(dstinfo));
  int mcuRows =
      srcinfo.outputHeight ~/
      (dstinfo.maxVSampFactor * _dstInfoMinDctVScaledSize(dstinfo));
  if (!info.trim) {
    int mcuWidth, mcuHeight;
    if (info.numComponents == 1) {
      mcuWidth = _srcInfoMinDctHScaledSize(srcinfo);
      mcuHeight = _srcInfoMinDctVScaledSize(srcinfo);
    } else {
      mcuWidth = srcinfo.maxHSampFactor * _srcInfoMinDctHScaledSize(srcinfo);
      mcuHeight = srcinfo.maxVSampFactor * _srcInfoMinDctVScaledSize(srcinfo);
    }
    if (srcinfo.outputWidth % mcuWidth != 0) mcuCols++;
    if (srcinfo.outputHeight % mcuHeight != 0) mcuRows++;
  }

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = mcuCols * compptr.hSampFactor;
    if (compWidth == 0) {
      errexit(srcinfo, JMessageCode.jerrBadCropSpec);
    }
    int compHeight = mcuRows * compptr.vSampFactor;
    int xCropBlocks = info.xCropOffset * compptr.hSampFactor;
    int yCropBlocks = info.yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      // (Simplified version of do_crop_ext_flat - fill with DC of adjacent block)
      JBlockArray srcBuffer;
      if (dstinfo.jpegHeight > srcinfo.outputHeight) {
        if (dstBlkY < yCropBlocks || dstBlkY >= yCropBlocks + compHeight) {
          for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
            for (int blkX = 0; blkX < compptr.widthInBlocks; blkX++) {
              for (int k = 0; k < dctSize2; k++) {
                dstBuffer[offsetY][blkX][k] = 0;
              }
            }
          }
          continue;
        }
        srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          dstBlkY - yCropBlocks,
          compptr.vSampFactor,
          false,
        );
      } else {
        srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          dstBlkY + yCropBlocks,
          compptr.vSampFactor,
          false,
        );
      }
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        if (xCropBlocks > 0) {
          for (int blkX = 0; blkX < xCropBlocks; blkX++) {
            for (int k = 0; k < dctSize2; k++) {
              dstBuffer[offsetY][blkX][k] = 0;
            }
          }
          int dc = srcBuffer[offsetY][0][0];
          for (int blkX = 0; blkX < xCropBlocks; blkX++) {
            dstBuffer[offsetY][blkX][0] = dc;
          }
        }
        for (int blkX = 0; blkX < compWidth; blkX++) {
          _copyBlockInto(
            srcBuffer[offsetY][blkX],
            dstBuffer[offsetY][blkX + xCropBlocks],
          );
        }
        if (compptr.widthInBlocks > xCropBlocks + compWidth) {
          for (
            int blkX = xCropBlocks + compWidth;
            blkX < compptr.widthInBlocks;
            blkX++
          ) {
            for (int k = 0; k < dctSize2; k++) {
              dstBuffer[offsetY][blkX][k] = 0;
            }
          }
          int dc = srcBuffer[offsetY][compWidth - 1][0];
          for (
            int blkX = xCropBlocks + compWidth;
            blkX < compptr.widthInBlocks;
            blkX++
          ) {
            dstBuffer[offsetY][blkX][0] = dc;
          }
        }
      }
    }
  }
}

void _doCropExtReflect(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  JpegTransformInfo info,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuCols =
      srcinfo.outputWidth ~/
      (dstinfo.maxHSampFactor * _dstInfoMinDctHScaledSize(dstinfo));
  int mcuRows =
      srcinfo.outputHeight ~/
      (dstinfo.maxVSampFactor * _dstInfoMinDctVScaledSize(dstinfo));
  if (!info.trim) {
    int mcuWidth, mcuHeight;
    if (info.numComponents == 1) {
      mcuWidth = _srcInfoMinDctHScaledSize(srcinfo);
      mcuHeight = _srcInfoMinDctVScaledSize(srcinfo);
    } else {
      mcuWidth = srcinfo.maxHSampFactor * _srcInfoMinDctHScaledSize(srcinfo);
      mcuHeight = srcinfo.maxVSampFactor * _srcInfoMinDctVScaledSize(srcinfo);
    }
    if (srcinfo.outputWidth % mcuWidth != 0) mcuCols++;
    if (srcinfo.outputHeight % mcuHeight != 0) mcuRows++;
  }

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = mcuCols * compptr.hSampFactor;
    if (compWidth == 0) {
      errexit(srcinfo, JMessageCode.jerrBadCropSpec);
    }
    int compHeight = mcuRows * compptr.vSampFactor;
    int xCropBlocks = info.xCropOffset * compptr.hSampFactor;
    int yCropBlocks = info.yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      JBlockArray srcBuffer;
      if (dstinfo.jpegHeight > srcinfo.outputHeight) {
        if (dstBlkY < yCropBlocks || dstBlkY >= yCropBlocks + compHeight) {
          for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
            for (int blkX = 0; blkX < compptr.widthInBlocks; blkX++) {
              for (int k = 0; k < dctSize2; k++) {
                dstBuffer[offsetY][blkX][k] = 0;
              }
            }
          }
          continue;
        }
        srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          dstBlkY - yCropBlocks,
          compptr.vSampFactor,
          false,
        );
      } else {
        srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          dstBlkY + yCropBlocks,
          compptr.vSampFactor,
          false,
        );
      }
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        // Copy source region
        for (int blkX = 0; blkX < compWidth; blkX++) {
          _copyBlockInto(
            srcBuffer[offsetY][blkX],
            dstBuffer[offsetY][blkX + xCropBlocks],
          );
        }
        // Reflect to left
        if (xCropBlocks > 0) {
          int dstBlkX = xCropBlocks;
          while (dstBlkX > 0) {
            int srcBlkX = compWidth;
            while (srcBlkX > 0 && dstBlkX > 0) {
              srcBlkX--;
              dstBlkX--;
              final dstPtr = dstBuffer[offsetY][dstBlkX];
              final srcPtr = dstBuffer[offsetY][dstBlkX + 1];
              for (int k = 0; k < dctSize2; k += 2) {
                dstPtr[k] = srcPtr[k];
                dstPtr[k + 1] = -srcPtr[k + 1];
              }
            }
          }
        }
        // Reflect to right
        if (compptr.widthInBlocks > xCropBlocks + compWidth) {
          int dstBlkX = compptr.widthInBlocks - xCropBlocks - compWidth;
          while (dstBlkX > 0) {
            int srcBlkX = compWidth;
            while (srcBlkX > 0 && dstBlkX > 0) {
              srcBlkX--;
              dstBlkX--;
              final dstPtr =
                  dstBuffer[offsetY][xCropBlocks +
                      compWidth +
                      (compptr.widthInBlocks -
                          xCropBlocks -
                          compWidth -
                          1 -
                          dstBlkX)];
              final srcPtr =
                  dstBuffer[offsetY][xCropBlocks +
                      compWidth +
                      (compptr.widthInBlocks -
                          xCropBlocks -
                          compWidth -
                          1 -
                          dstBlkX) -
                      1];
              for (int k = 0; k < dctSize2; k += 2) {
                dstPtr[k] = srcPtr[k];
                dstPtr[k + 1] = -srcPtr[k + 1];
              }
            }
          }
        }
      }
    }
  }
}

// ============================================================
// Wipe / flatten / reflect operations
// ============================================================

void _doWipe(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  int dropWidth,
  int dropHeight,
) {
  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int xWipeBlocks = xCropOffset * compptr.hSampFactor;
    int wipeWidth = dropWidth * compptr.hSampFactor;
    int yWipeBlocks = yCropOffset * compptr.vSampFactor;
    int wipeBottom = dropHeight * compptr.vSampFactor + yWipeBlocks;
    while (yWipeBlocks < wipeBottom) {
      final buffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        srcCoefArrays[ci],
        yWipeBlocks,
        compptr.vSampFactor,
        true,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        for (int blkX = xWipeBlocks; blkX < xWipeBlocks + wipeWidth; blkX++) {
          for (int k = 0; k < dctSize2; k++) {
            buffer[offsetY][blkX][k] = 0;
          }
        }
      }
      yWipeBlocks += compptr.vSampFactor;
    }
  }
}

void _doFlatten(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  int dropWidth,
  int dropHeight,
) {
  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int xWipeBlocks = xCropOffset * compptr.hSampFactor;
    int wipeWidth = dropWidth * compptr.hSampFactor;
    int wipeRight = wipeWidth + xWipeBlocks;
    int yWipeBlocks = yCropOffset * compptr.vSampFactor;
    int wipeBottom = dropHeight * compptr.vSampFactor + yWipeBlocks;
    while (yWipeBlocks < wipeBottom) {
      final buffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        srcCoefArrays[ci],
        yWipeBlocks,
        compptr.vSampFactor,
        true,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        // Zero the wipe region
        for (int blkX = xWipeBlocks; blkX < wipeRight; blkX++) {
          for (int k = 0; k < dctSize2; k++) {
            buffer[offsetY][blkX][k] = 0;
          }
        }
        int average;
        if (xWipeBlocks > 0) {
          int dcLeftValue = buffer[offsetY][xWipeBlocks - 1][0];
          if (wipeRight < compptr.widthInBlocks) {
            int dcRightValue = buffer[offsetY][wipeRight][0];
            average = (dcLeftValue + dcRightValue) >> 1;
          } else {
            average = dcLeftValue;
          }
        } else if (wipeRight < compptr.widthInBlocks) {
          average = buffer[offsetY][wipeRight][0];
        } else {
          continue;
        }
        for (int blkX = xWipeBlocks; blkX < wipeRight; blkX++) {
          buffer[offsetY][blkX][0] = average;
        }
      }
      yWipeBlocks += compptr.vSampFactor;
    }
  }
}

void _doReflect(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  int dropWidth,
  int dropHeight,
) {
  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int xWipeBlocks = xCropOffset * compptr.hSampFactor;
    int wipeWidth = dropWidth * compptr.hSampFactor;
    int wipeBottom = dropHeight * compptr.vSampFactor;
    for (
      int yWipeBlocks = 0;
      yWipeBlocks < wipeBottom;
      yWipeBlocks += compptr.vSampFactor
    ) {
      final buffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        srcCoefArrays[ci],
        yWipeBlocks,
        compptr.vSampFactor,
        true,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        if (xWipeBlocks > 0) {
          // Reflect from left
          int dstBlkX = wipeWidth;
          while (dstBlkX > 0) {
            int srcBlkX = xWipeBlocks;
            while (srcBlkX > 0 && dstBlkX > 0) {
              srcBlkX--;
              dstBlkX--;
              final dstPtr = buffer[offsetY][xWipeBlocks - dstBlkX];
              final srcPtr = buffer[offsetY][xWipeBlocks - dstBlkX - 1];
              for (int k = 0; k < dctSize2; k += 2) {
                dstPtr[k] = srcPtr[k];
                dstPtr[k + 1] = -srcPtr[k + 1];
              }
            }
          }
        } else if (compptr.widthInBlocks > xWipeBlocks + wipeWidth) {
          // Reflect from right
          int dstBlkX = wipeWidth;
          while (dstBlkX > 0) {
            int srcBlkX = compptr.widthInBlocks - xWipeBlocks - wipeWidth;
            while (srcBlkX > 0 && dstBlkX > 0) {
              srcBlkX--;
              dstBlkX--;
              final dstPtr =
                  buffer[offsetY][xWipeBlocks + wipeWidth - dstBlkX - 1];
              final srcPtr = buffer[offsetY][xWipeBlocks + wipeWidth - dstBlkX];
              for (int k = 0; k < dctSize2; k += 2) {
                dstPtr[k] = srcPtr[k];
                dstPtr[k + 1] = -srcPtr[k + 1];
              }
            }
          }
        } else {
          for (int blkX = xWipeBlocks; blkX < xWipeBlocks + wipeWidth; blkX++) {
            for (int k = 0; k < dctSize2; k++) {
              buffer[offsetY][blkX][k] = 0;
            }
          }
        }
      }
    }
  }
}

// ============================================================
// Flip operations
// ============================================================

void _doFlipHNoCrop(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
) {
  int mcuCols =
      srcinfo.outputWidth ~/
      (dstinfo.maxHSampFactor * _dstInfoMinDctHScaledSize(dstinfo));

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = mcuCols * compptr.hSampFactor;
    int xCropBlocks = xCropOffset * compptr.hSampFactor;
    for (
      int blkY = 0;
      blkY < compptr.heightInBlocks;
      blkY += compptr.vSampFactor
    ) {
      final buffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        srcCoefArrays[ci],
        blkY,
        compptr.vSampFactor,
        true,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        // Do the mirroring
        for (int blkX = 0; blkX * 2 < compWidth; blkX++) {
          final ptr1 = buffer[offsetY][blkX];
          final ptr2 = buffer[offsetY][compWidth - blkX - 1];
          for (int k = 0; k < dctSize2; k += 2) {
            int temp1 = ptr1[k];
            int temp2 = ptr2[k];
            ptr1[k] = temp2;
            ptr2[k] = temp1;
            temp1 = ptr1[k + 1];
            temp2 = ptr2[k + 1];
            ptr1[k + 1] = -temp2;
            ptr2[k + 1] = -temp1;
          }
        }
        if (xCropBlocks > 0) {
          // Left-justify the portion of the data to be kept
          for (int blkX = 0; blkX < compptr.widthInBlocks; blkX++) {
            _copyBlockInto(
              buffer[offsetY][blkX + xCropBlocks],
              buffer[offsetY][blkX],
            );
          }
        }
      }
    }
  }
}

void _doFlipH(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuCols =
      srcinfo.outputWidth ~/
      (dstinfo.maxHSampFactor * _dstInfoMinDctHScaledSize(dstinfo));

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = mcuCols * compptr.hSampFactor;
    int xCropBlocks = xCropOffset * compptr.hSampFactor;
    int yCropBlocks = yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      final srcBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        srcCoefArrays[ci],
        dstBlkY + yCropBlocks,
        compptr.vSampFactor,
        false,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        for (int dstBlkX = 0; dstBlkX < compptr.widthInBlocks; dstBlkX++) {
          if (xCropBlocks + dstBlkX < compWidth) {
            // Do the mirrorable blocks
            final dstPtr = dstBuffer[offsetY][dstBlkX];
            final srcPtr =
                srcBuffer[offsetY][compWidth - xCropBlocks - dstBlkX - 1];
            for (int k = 0; k < dctSize2; k += 2) {
              dstPtr[k] = srcPtr[k];
              dstPtr[k + 1] = -srcPtr[k + 1];
            }
          } else {
            // Copy last partial block(s) verbatim
            _copyBlockInto(
              srcBuffer[offsetY][dstBlkX + xCropBlocks],
              dstBuffer[offsetY][dstBlkX],
            );
          }
        }
      }
    }
  }
}

void _doFlipV(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuRows =
      srcinfo.outputHeight ~/
      (dstinfo.maxVSampFactor * _dstInfoMinDctVScaledSize(dstinfo));

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compHeight = mcuRows * compptr.vSampFactor;
    int xCropBlocks = xCropOffset * compptr.hSampFactor;
    int yCropBlocks = yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      JBlockArray srcBuffer;
      if (yCropBlocks + dstBlkY < compHeight) {
        // Row is within the mirrorable area
        srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          compHeight - yCropBlocks - dstBlkY - compptr.vSampFactor,
          compptr.vSampFactor,
          false,
        );
      } else {
        // Bottom-edge blocks will be copied verbatim
        srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          dstBlkY + yCropBlocks,
          compptr.vSampFactor,
          false,
        );
      }
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        if (yCropBlocks + dstBlkY < compHeight) {
          // Row is within the mirrorable area
          final dstRow = dstBuffer[offsetY];
          final srcRow = srcBuffer[compptr.vSampFactor - offsetY - 1];
          for (int dstBlkX = 0; dstBlkX < compptr.widthInBlocks; dstBlkX++) {
            final dstPtr = dstRow[dstBlkX];
            final srcPtr = srcRow[dstBlkX + xCropBlocks];
            for (int i = 0; i < dctSize; i += 2) {
              // copy even row
              for (int j = 0; j < dctSize; j++) {
                dstPtr[i * dctSize + j] = srcPtr[i * dctSize + j];
              }
              // copy odd row with sign change
              for (int j = 0; j < dctSize; j++) {
                dstPtr[(i + 1) * dctSize + j] = -srcPtr[(i + 1) * dctSize + j];
              }
            }
          }
        } else {
          // Just copy row verbatim
          for (int dstBlkX = 0; dstBlkX < compptr.widthInBlocks; dstBlkX++) {
            _copyBlockInto(
              srcBuffer[offsetY][dstBlkX + xCropBlocks],
              dstBuffer[offsetY][dstBlkX],
            );
          }
        }
      }
    }
  }
}

// ============================================================
// Transpose operation
// ============================================================

void _doTranspose(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int xCropBlocks = xCropOffset * compptr.hSampFactor;
    int yCropBlocks = yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        for (
          int dstBlkX = 0;
          dstBlkX < compptr.widthInBlocks;
          dstBlkX += compptr.hSampFactor
        ) {
          final srcBuffer = srcinfo.mem!.accessVirtBarray!(
            srcinfo,
            srcCoefArrays[ci],
            dstBlkX + xCropBlocks,
            compptr.hSampFactor,
            false,
          );
          for (int offsetX = 0; offsetX < compptr.hSampFactor; offsetX++) {
            final dstPtr = dstBuffer[offsetY][dstBlkX + offsetX];
            final srcPtr = srcBuffer[offsetX][dstBlkY + offsetY + yCropBlocks];
            for (int i = 0; i < dctSize; i++) {
              for (int j = 0; j < dctSize; j++) {
                dstPtr[j * dctSize + i] = srcPtr[i * dctSize + j];
              }
            }
          }
        }
      }
    }
  }
}

// ============================================================
// Rotation operations
// ============================================================

void _doRot90(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuCols =
      srcinfo.outputHeight ~/
      (dstinfo.maxHSampFactor * _dstInfoMinDctHScaledSize(dstinfo));

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = mcuCols * compptr.hSampFactor;
    int xCropBlocks = xCropOffset * compptr.hSampFactor;
    int yCropBlocks = yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        for (
          int dstBlkX = 0;
          dstBlkX < compptr.widthInBlocks;
          dstBlkX += compptr.hSampFactor
        ) {
          JBlockArray srcBuffer;
          if (xCropBlocks + dstBlkX < compWidth) {
            // Block is within the mirrorable area
            srcBuffer = srcinfo.mem!.accessVirtBarray!(
              srcinfo,
              srcCoefArrays[ci],
              compWidth - xCropBlocks - dstBlkX - compptr.hSampFactor,
              compptr.hSampFactor,
              false,
            );
          } else {
            // Edge blocks are transposed but not mirrored
            srcBuffer = srcinfo.mem!.accessVirtBarray!(
              srcinfo,
              srcCoefArrays[ci],
              dstBlkX + xCropBlocks,
              compptr.hSampFactor,
              false,
            );
          }
          for (int offsetX = 0; offsetX < compptr.hSampFactor; offsetX++) {
            final dstPtr = dstBuffer[offsetY][dstBlkX + offsetX];
            if (xCropBlocks + dstBlkX < compWidth) {
              // Block is within the mirrorable area
              final srcPtr =
                  srcBuffer[compptr.hSampFactor - offsetX - 1][dstBlkY +
                      offsetY +
                      yCropBlocks];
              for (int i = 0; i < dctSize; i += 2) {
                for (int j = 0; j < dctSize; j++) {
                  dstPtr[j * dctSize + i] = srcPtr[i * dctSize + j];
                }
                for (int j = 0; j < dctSize; j++) {
                  dstPtr[j * dctSize + i + 1] = -srcPtr[(i + 1) * dctSize + j];
                }
              }
            } else {
              // Edge blocks are transposed but not mirrored
              final srcPtr =
                  srcBuffer[offsetX][dstBlkY + offsetY + yCropBlocks];
              for (int i = 0; i < dctSize; i++) {
                for (int j = 0; j < dctSize; j++) {
                  dstPtr[j * dctSize + i] = srcPtr[i * dctSize + j];
                }
              }
            }
          }
        }
      }
    }
  }
}

void _doRot270(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuRows =
      srcinfo.outputWidth ~/
      (dstinfo.maxVSampFactor * _dstInfoMinDctVScaledSize(dstinfo));

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compHeight = mcuRows * compptr.vSampFactor;
    int xCropBlocks = xCropOffset * compptr.hSampFactor;
    int yCropBlocks = yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        for (
          int dstBlkX = 0;
          dstBlkX < compptr.widthInBlocks;
          dstBlkX += compptr.hSampFactor
        ) {
          final srcBuffer = srcinfo.mem!.accessVirtBarray!(
            srcinfo,
            srcCoefArrays[ci],
            dstBlkX + xCropBlocks,
            compptr.hSampFactor,
            false,
          );
          for (int offsetX = 0; offsetX < compptr.hSampFactor; offsetX++) {
            final dstPtr = dstBuffer[offsetY][dstBlkX + offsetX];
            if (yCropBlocks + dstBlkY < compHeight) {
              // Block is within the mirrorable area
              final srcPtr =
                  srcBuffer[offsetX][compHeight -
                      yCropBlocks -
                      dstBlkY -
                      offsetY -
                      1];
              for (int i = 0; i < dctSize; i++) {
                for (int j = 0; j < dctSize; j += 2) {
                  dstPtr[j * dctSize + i] = srcPtr[i * dctSize + j];
                  dstPtr[(j + 1) * dctSize + i] = -srcPtr[i * dctSize + j + 1];
                }
              }
            } else {
              // Edge blocks are transposed but not mirrored
              final srcPtr =
                  srcBuffer[offsetX][dstBlkY + offsetY + yCropBlocks];
              for (int i = 0; i < dctSize; i++) {
                for (int j = 0; j < dctSize; j++) {
                  dstPtr[j * dctSize + i] = srcPtr[i * dctSize + j];
                }
              }
            }
          }
        }
      }
    }
  }
}

void _doRot180(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuCols =
      srcinfo.outputWidth ~/
      (dstinfo.maxHSampFactor * _dstInfoMinDctHScaledSize(dstinfo));
  int mcuRows =
      srcinfo.outputHeight ~/
      (dstinfo.maxVSampFactor * _dstInfoMinDctVScaledSize(dstinfo));

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = mcuCols * compptr.hSampFactor;
    int compHeight = mcuRows * compptr.vSampFactor;
    int xCropBlocks = xCropOffset * compptr.hSampFactor;
    int yCropBlocks = yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      JBlockArray srcBuffer;
      if (yCropBlocks + dstBlkY < compHeight) {
        // Row is within the vertically mirrorable area
        srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          compHeight - yCropBlocks - dstBlkY - compptr.vSampFactor,
          compptr.vSampFactor,
          false,
        );
      } else {
        // Bottom-edge rows are only mirrored horizontally
        srcBuffer = srcinfo.mem!.accessVirtBarray!(
          srcinfo,
          srcCoefArrays[ci],
          dstBlkY + yCropBlocks,
          compptr.vSampFactor,
          false,
        );
      }
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        if (yCropBlocks + dstBlkY < compHeight) {
          // Row is within the mirrorable area
          final srcRow = srcBuffer[compptr.vSampFactor - offsetY - 1];
          for (int dstBlkX = 0; dstBlkX < compptr.widthInBlocks; dstBlkX++) {
            final dstPtr = dstBuffer[offsetY][dstBlkX];
            if (xCropBlocks + dstBlkX < compWidth) {
              // Process the blocks that can be mirrored both ways
              final srcPtr = srcRow[compWidth - xCropBlocks - dstBlkX - 1];
              for (int i = 0; i < dctSize; i += 2) {
                // For even row, negate every odd column
                for (int j = 0; j < dctSize; j += 2) {
                  dstPtr[i * dctSize + j] = srcPtr[i * dctSize + j];
                  dstPtr[i * dctSize + j + 1] = -srcPtr[i * dctSize + j + 1];
                }
                // For odd row, negate every even column
                for (int j = 0; j < dctSize; j += 2) {
                  dstPtr[(i + 1) * dctSize + j] =
                      -srcPtr[(i + 1) * dctSize + j];
                  dstPtr[(i + 1) * dctSize + j + 1] =
                      srcPtr[(i + 1) * dctSize + j + 1];
                }
              }
            } else {
              // Any remaining right-edge blocks are only mirrored vertically
              final srcPtr = srcRow[xCropBlocks + dstBlkX];
              for (int i = 0; i < dctSize; i += 2) {
                for (int j = 0; j < dctSize; j++) {
                  dstPtr[i * dctSize + j] = srcPtr[i * dctSize + j];
                }
                for (int j = 0; j < dctSize; j++) {
                  dstPtr[(i + 1) * dctSize + j] =
                      -srcPtr[(i + 1) * dctSize + j];
                }
              }
            }
          }
        } else {
          // Remaining rows are just mirrored horizontally
          final srcRow = srcBuffer[offsetY];
          for (int dstBlkX = 0; dstBlkX < compptr.widthInBlocks; dstBlkX++) {
            if (xCropBlocks + dstBlkX < compWidth) {
              // Process the blocks that can be mirrored
              final dstPtr = dstBuffer[offsetY][dstBlkX];
              final srcPtr = srcRow[compWidth - xCropBlocks - dstBlkX - 1];
              for (int i = 0; i < dctSize2; i += 2) {
                dstPtr[i] = srcPtr[i];
                dstPtr[i + 1] = -srcPtr[i + 1];
              }
            } else {
              // Any remaining right-edge blocks are only copied
              _copyBlockInto(
                srcRow[dstBlkX + xCropBlocks],
                dstBuffer[offsetY][dstBlkX],
              );
            }
          }
        }
      }
    }
  }
}

void _doTransverse(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xCropOffset,
  int yCropOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuCols =
      srcinfo.outputHeight ~/
      (dstinfo.maxHSampFactor * _dstInfoMinDctHScaledSize(dstinfo));
  int mcuRows =
      srcinfo.outputWidth ~/
      (dstinfo.maxVSampFactor * _dstInfoMinDctVScaledSize(dstinfo));

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = mcuCols * compptr.hSampFactor;
    int compHeight = mcuRows * compptr.vSampFactor;
    int xCropBlocks = xCropOffset * compptr.hSampFactor;
    int yCropBlocks = yCropOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        for (
          int dstBlkX = 0;
          dstBlkX < compptr.widthInBlocks;
          dstBlkX += compptr.hSampFactor
        ) {
          JBlockArray srcBuffer;
          if (xCropBlocks + dstBlkX < compWidth) {
            srcBuffer = srcinfo.mem!.accessVirtBarray!(
              srcinfo,
              srcCoefArrays[ci],
              compWidth - xCropBlocks - dstBlkX - compptr.hSampFactor,
              compptr.hSampFactor,
              false,
            );
          } else {
            srcBuffer = srcinfo.mem!.accessVirtBarray!(
              srcinfo,
              srcCoefArrays[ci],
              dstBlkX + xCropBlocks,
              compptr.hSampFactor,
              false,
            );
          }
          for (int offsetX = 0; offsetX < compptr.hSampFactor; offsetX++) {
            final dstPtr = dstBuffer[offsetY][dstBlkX + offsetX];
            if (yCropBlocks + dstBlkY < compHeight) {
              if (xCropBlocks + dstBlkX < compWidth) {
                // Block is within the mirrorable area
                final srcPtr =
                    srcBuffer[compptr.hSampFactor - offsetX - 1][compHeight -
                        yCropBlocks -
                        dstBlkY -
                        offsetY -
                        1];
                for (int i = 0; i < dctSize; i++) {
                  for (int j = 0; j < dctSize; j += 2) {
                    dstPtr[j * dctSize + i] = srcPtr[i * dctSize + j];
                    dstPtr[(j + 1) * dctSize + i] =
                        -srcPtr[i * dctSize + j + 1];
                  }
                  i++;
                  for (int j = 0; j < dctSize; j += 2) {
                    dstPtr[j * dctSize + i] = -srcPtr[i * dctSize + j];
                    dstPtr[(j + 1) * dctSize + i] = srcPtr[i * dctSize + j + 1];
                  }
                }
              } else {
                // Right-edge blocks are mirrored in y only
                final srcPtr =
                    srcBuffer[offsetX][compHeight -
                        yCropBlocks -
                        dstBlkY -
                        offsetY -
                        1];
                for (int i = 0; i < dctSize; i++) {
                  for (int j = 0; j < dctSize; j += 2) {
                    dstPtr[j * dctSize + i] = srcPtr[i * dctSize + j];
                    dstPtr[(j + 1) * dctSize + i] =
                        -srcPtr[i * dctSize + j + 1];
                  }
                }
              }
            } else {
              if (xCropBlocks + dstBlkX < compWidth) {
                // Bottom-edge blocks are mirrored in x only
                final srcPtr =
                    srcBuffer[compptr.hSampFactor - offsetX - 1][dstBlkY +
                        offsetY +
                        yCropBlocks];
                for (int i = 0; i < dctSize; i++) {
                  for (int j = 0; j < dctSize; j++) {
                    dstPtr[j * dctSize + i] = srcPtr[i * dctSize + j];
                  }
                  i++;
                  for (int j = 0; j < dctSize; j++) {
                    dstPtr[j * dctSize + i] = -srcPtr[i * dctSize + j];
                  }
                }
              } else {
                // At lower right corner, just transpose, no mirroring
                final srcPtr =
                    srcBuffer[offsetX][dstBlkY + offsetY + yCropBlocks];
                for (int i = 0; i < dctSize; i++) {
                  for (int j = 0; j < dctSize; j++) {
                    dstPtr[j * dctSize + i] = srcPtr[i * dctSize + j];
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

// ============================================================
// Roll (shift with wraparound)
// ============================================================

void _doRoll(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  int xShiftOffset,
  int yShiftOffset,
  List<JvirtBarrayPtr> srcCoefArrays,
  List<JvirtBarrayPtr> dstCoefArrays,
) {
  int mcuCols =
      srcinfo.outputWidth ~/
      (dstinfo.maxHSampFactor * _dstInfoMinDctHScaledSize(dstinfo));
  int mcuRows =
      srcinfo.outputHeight ~/
      (dstinfo.maxVSampFactor * _dstInfoMinDctVScaledSize(dstinfo));

  for (int ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    int compWidth = mcuCols * compptr.hSampFactor;
    int compHeight = mcuRows * compptr.vSampFactor;
    int xShiftBlocks = xShiftOffset * compptr.hSampFactor;
    int yShiftBlocks = yShiftOffset * compptr.vSampFactor;
    for (
      int dstBlkY = 0;
      dstBlkY < compptr.heightInBlocks;
      dstBlkY += compptr.vSampFactor
    ) {
      final dstBuffer = srcinfo.mem!.accessVirtBarray!(
        srcinfo,
        dstCoefArrays[ci],
        dstBlkY,
        compptr.vSampFactor,
        true,
      );
      for (int offsetY = 0; offsetY < compptr.vSampFactor; offsetY++) {
        for (int dstBlkX = 0; dstBlkX < compptr.widthInBlocks; dstBlkX++) {
          // Calculate source block position with wraparound
          int srcBlkY;
          if (dstBlkY < yShiftBlocks) {
            srcBlkY = compHeight - yShiftBlocks + dstBlkY;
          } else {
            srcBlkY = dstBlkY - yShiftBlocks;
          }
          int srcBlkX;
          if (dstBlkX < xShiftBlocks) {
            srcBlkX = compWidth - xShiftBlocks + dstBlkX;
          } else {
            srcBlkX = dstBlkX - xShiftBlocks;
          }
          if (dstBlkY >= compHeight) srcBlkY = dstBlkY;
          if (dstBlkX >= compWidth) srcBlkX = dstBlkX;
          final srcBuffer = srcinfo.mem!.accessVirtBarray!(
            srcinfo,
            srcCoefArrays[ci],
            srcBlkY,
            compptr.vSampFactor,
            false,
          );
          _copyBlockInto(
            srcBuffer[offsetY][srcBlkX],
            dstBuffer[offsetY][dstBlkX],
          );
        }
      }
    }
  }
}

// ============================================================
// Edge trimming helpers
// ============================================================

void _trimRightEdge(JpegTransformInfo info, int fullWidth) {
  int xCropOffset = info.transform == JXformCode.roll ? 0 : info.xCropOffset;
  int mcuCols = info.outputWidth ~/ info.iMCUSampleWidth;
  if (mcuCols > 0 &&
      xCropOffset + mcuCols == fullWidth ~/ info.iMCUSampleWidth) {
    info.outputWidth = mcuCols * info.iMCUSampleWidth;
  }
}

void _trimBottomEdge(JpegTransformInfo info, int fullHeight) {
  int yCropOffset = info.transform == JXformCode.roll ? 0 : info.yCropOffset;
  int mcuRows = info.outputHeight ~/ info.iMCUSampleHeight;
  if (mcuRows > 0 &&
      yCropOffset + mcuRows == fullHeight ~/ info.iMCUSampleHeight) {
    info.outputHeight = mcuRows * info.iMCUSampleHeight;
  }
}

// ============================================================
// Parse crop specification
// ============================================================

/// Parse an unsigned integer: subroutine for jtransformParseCropSpec.
/// Returns true if valid integer found, false if not.
/// Advances [spec] list's [idx] over the digit string.
bool _jtReadInteger(List<int> spec, int idx, List<int> result) {
  int val = 0;
  int startIdx = idx;
  while (idx < spec.length && _isDigit(spec[idx])) {
    val = val * 10 + (spec[idx] - 0x30);
    idx++;
  }
  result[0] = val;
  if (idx == startIdx) {
    return false; // oops, no digits
  }
  result[1] = idx; // return new index
  return true;
}

bool _isDigit(int c) => c >= 0x30 && c <= 0x39; // '0'..'9'

/// Parse a crop specification (written in X11 geometry style).
/// Returns true if the spec string is valid, false if not.
bool jtransformParseCropSpec(JpegTransformInfo info, String specStr) {
  List<int> spec = specStr.codeUnits;
  int idx = 0;

  info.crop = false;
  info.cropWidthSet = JCropCode.unset;
  info.cropHeightSet = JCropCode.unset;
  info.cropXoffsetSet = JCropCode.unset;
  info.cropYoffsetSet = JCropCode.unset;

  if (idx < spec.length && _isDigit(spec[idx])) {
    // fetch width
    List<int> result = [0, 0];
    if (!_jtReadInteger(spec, idx, result)) return false;
    info.cropWidth = result[0];
    idx = result[1];
    if (idx < spec.length && (spec[idx] == 0x66 || spec[idx] == 0x46)) {
      // 'f' or 'F'
      idx++;
      info.cropWidthSet = JCropCode.force;
    } else if (idx < spec.length && (spec[idx] == 0x72 || spec[idx] == 0x52)) {
      // 'r' or 'R'
      idx++;
      info.cropWidthSet = JCropCode.reflect;
    } else {
      info.cropWidthSet = JCropCode.pos;
    }
  }
  if (idx < spec.length && (spec[idx] == 0x78 || spec[idx] == 0x58)) {
    // 'x' or 'X'
    // fetch height
    idx++;
    List<int> result = [0, 0];
    if (!_jtReadInteger(spec, idx, result)) return false;
    info.cropHeight = result[0];
    idx = result[1];
    if (idx < spec.length && (spec[idx] == 0x66 || spec[idx] == 0x46)) {
      // 'f' or 'F'
      idx++;
      info.cropHeightSet = JCropCode.force;
    } else if (idx < spec.length && (spec[idx] == 0x72 || spec[idx] == 0x52)) {
      // 'r' or 'R'
      idx++;
      info.cropHeightSet = JCropCode.reflect;
    } else {
      info.cropHeightSet = JCropCode.pos;
    }
  }
  if (idx < spec.length && (spec[idx] == 0x2B || spec[idx] == 0x2D)) {
    // '+' or '-'
    // fetch xoffset
    info.cropXoffsetSet = (spec[idx] == 0x2D) ? JCropCode.neg : JCropCode.pos;
    idx++;
    List<int> result = [0, 0];
    if (!_jtReadInteger(spec, idx, result)) return false;
    info.cropXoffset = result[0];
    idx = result[1];
  }
  if (idx < spec.length && (spec[idx] == 0x2B || spec[idx] == 0x2D)) {
    // '+' or '-'
    // fetch yoffset
    info.cropYoffsetSet = (spec[idx] == 0x2D) ? JCropCode.neg : JCropCode.pos;
    idx++;
    List<int> result = [0, 0];
    if (!_jtReadInteger(spec, idx, result)) return false;
    info.cropYoffset = result[0];
    idx = result[1];
  }
  // We had better have gotten to the end of the string
  if (idx != spec.length) return false;
  info.crop = true;
  return true;
}

// ============================================================
// Request workspace
// ============================================================

/// Request any required workspace.
/// Returns false right away if -perfect is given and transformation
/// is not perfect.  Otherwise returns true.
bool jtransformRequestWorkspace(
  JpegDecompress srcinfo,
  JpegTransformInfo info,
) {
  bool needWorkspace, transposeIt;
  int xoffset, yoffset, dtemp;
  int widthInImcus, heightInImcus;
  int widthInBlocks, heightInBlocks;
  int itemp, ci, hSampFactor, vSampFactor, mcuWidth, mcuHeight;

  // Determine number of components in output image
  if (info.forceGrayscale &&
      srcinfo.jpegColorSpace == JColorSpace.yCbCr &&
      srcinfo.numComponents == 3) {
    info.numComponents = 1;
  } else {
    info.numComponents = srcinfo.numComponents;
  }

  // Compute output image dimensions and related values.
  srcinfo.outputWidth = srcinfo.imageWidth;
  srcinfo.outputHeight = srcinfo.imageHeight;

  if (info.numComponents == 1) {
    mcuWidth = _srcInfoMinDctHScaledSize(srcinfo);
    mcuHeight = _srcInfoMinDctVScaledSize(srcinfo);
  } else {
    mcuWidth = srcinfo.maxHSampFactor * _srcInfoMinDctHScaledSize(srcinfo);
    mcuHeight = srcinfo.maxVSampFactor * _srcInfoMinDctVScaledSize(srcinfo);
  }

  // Return right away if -perfect is given and transformation is not perfect
  if (info.perfect &&
      !jtransformPerfectTransform(
        srcinfo.outputWidth,
        srcinfo.outputHeight,
        mcuWidth,
        mcuHeight,
        info,
      )) {
    return false;
  }

  // Set iMCU size based on transform type
  switch (info.transform) {
    case JXformCode.transpose:
    case JXformCode.transverse:
    case JXformCode.rot90:
    case JXformCode.rot270:
      info.outputWidth = srcinfo.outputHeight;
      info.outputHeight = srcinfo.outputWidth;
      if (info.numComponents == 1) {
        info.iMCUSampleWidth = _srcInfoMinDctVScaledSize(srcinfo);
        info.iMCUSampleHeight = _srcInfoMinDctHScaledSize(srcinfo);
      } else {
        info.iMCUSampleWidth =
            srcinfo.maxVSampFactor * _srcInfoMinDctVScaledSize(srcinfo);
        info.iMCUSampleHeight =
            srcinfo.maxHSampFactor * _srcInfoMinDctHScaledSize(srcinfo);
      }
      break;
    default:
      info.outputWidth = srcinfo.outputWidth;
      info.outputHeight = srcinfo.outputHeight;
      if (info.numComponents == 1) {
        info.iMCUSampleWidth = _srcInfoMinDctHScaledSize(srcinfo);
        info.iMCUSampleHeight = _srcInfoMinDctVScaledSize(srcinfo);
      } else {
        info.iMCUSampleWidth =
            srcinfo.maxHSampFactor * _srcInfoMinDctHScaledSize(srcinfo);
        info.iMCUSampleHeight =
            srcinfo.maxVSampFactor * _srcInfoMinDctVScaledSize(srcinfo);
      }
      break;
  }

  // If cropping has been requested, compute the crop area's position and dimensions
  if (info.crop) {
    // Insert default values for unset crop parameters
    if (info.cropXoffsetSet == JCropCode.unset) info.cropXoffset = 0;
    if (info.cropYoffsetSet == JCropCode.unset) info.cropYoffset = 0;
    if (info.cropWidthSet == JCropCode.unset) {
      if (info.cropXoffset >= info.outputWidth) {
        errexit(srcinfo, JMessageCode.jerrBadCropSpec);
      }
      if (info.transform == JXformCode.roll) {
        info.cropWidth = 0;
      } else {
        info.cropWidth = info.outputWidth - info.cropXoffset;
      }
    } else {
      if (info.cropWidth > info.outputWidth) {
        if (info.transform != JXformCode.none ||
            info.cropXoffset >= info.cropWidth ||
            info.cropXoffset > info.cropWidth - info.outputWidth) {
          errexit(srcinfo, JMessageCode.jerrBadCropSpec);
        }
        if (info.perfect && srcinfo.outputWidth % mcuWidth != 0) return false;
      } else {
        if (info.cropXoffset >= info.outputWidth ||
            info.cropWidth <= 0 ||
            info.cropXoffset > info.outputWidth - info.cropWidth) {
          errexit(srcinfo, JMessageCode.jerrBadCropSpec);
        }
      }
    }
    if (info.cropHeightSet == JCropCode.unset) {
      if (info.cropYoffset >= info.outputHeight) {
        errexit(srcinfo, JMessageCode.jerrBadCropSpec);
      }
      if (info.transform == JXformCode.roll) {
        info.cropHeight = 0;
      } else {
        info.cropHeight = info.outputHeight - info.cropYoffset;
      }
    } else {
      if (info.cropHeight > info.outputHeight) {
        if (info.transform != JXformCode.none ||
            info.cropYoffset >= info.cropHeight ||
            info.cropYoffset > info.cropHeight - info.outputHeight) {
          errexit(srcinfo, JMessageCode.jerrBadCropSpec);
        }
        if (info.perfect && srcinfo.outputHeight % mcuHeight != 0) return false;
      } else {
        if (info.cropYoffset >= info.outputHeight ||
            info.cropHeight <= 0 ||
            info.cropYoffset > info.outputHeight - info.cropHeight) {
          errexit(srcinfo, JMessageCode.jerrBadCropSpec);
        }
      }
    }
    // Convert negative crop/roll offsets into regular offsets
    if (info.cropXoffsetSet != JCropCode.neg) {
      xoffset = info.cropXoffset;
    } else if (info.cropWidth > info.outputWidth) {
      xoffset = info.cropWidth - info.outputWidth - info.cropXoffset;
    } else {
      xoffset = info.outputWidth - info.cropWidth - info.cropXoffset;
    }
    if (info.cropYoffsetSet != JCropCode.neg) {
      yoffset = info.cropYoffset;
    } else if (info.cropHeight > info.outputHeight) {
      yoffset = info.cropHeight - info.outputHeight - info.cropYoffset;
    } else {
      yoffset = info.outputHeight - info.cropHeight - info.cropYoffset;
    }
    // Adjust for iMCU boundary
    switch (info.transform) {
      case JXformCode.drop:
        itemp = info.iMCUSampleWidth;
        dtemp = itemp - 1 - ((xoffset + itemp - 1) % itemp);
        xoffset += dtemp;
        if (info.cropWidth <= dtemp) {
          info.dropWidth = 0;
        } else if (xoffset + info.cropWidth - dtemp == info.outputWidth) {
          info.dropWidth = (info.cropWidth - dtemp + itemp - 1) ~/ itemp;
        } else {
          info.dropWidth = (info.cropWidth - dtemp) ~/ itemp;
        }
        itemp = info.iMCUSampleHeight;
        dtemp = itemp - 1 - ((yoffset + itemp - 1) % itemp);
        yoffset += dtemp;
        if (info.cropHeight <= dtemp) {
          info.dropHeight = 0;
        } else if (yoffset + info.cropHeight - dtemp == info.outputHeight) {
          info.dropHeight = (info.cropHeight - dtemp + itemp - 1) ~/ itemp;
        } else {
          info.dropHeight = (info.cropHeight - dtemp) ~/ itemp;
        }
        break;
      case JXformCode.wipe:
        info.dropWidth = jdivRoundUp(
          info.cropWidth + (xoffset % info.iMCUSampleWidth),
          info.iMCUSampleWidth,
        );
        info.dropHeight = jdivRoundUp(
          info.cropHeight + (yoffset % info.iMCUSampleHeight),
          info.iMCUSampleHeight,
        );
        break;
      default:
        if (info.cropWidthSet == JCropCode.force ||
            info.cropWidth > info.outputWidth) {
          info.outputWidth = info.cropWidth;
        } else if (info.transform != JXformCode.roll) {
          info.outputWidth = info.cropWidth + (xoffset % info.iMCUSampleWidth);
        }
        if (info.cropHeightSet == JCropCode.force ||
            info.cropHeight > info.outputHeight) {
          info.outputHeight = info.cropHeight;
        } else if (info.transform != JXformCode.roll) {
          info.outputHeight =
              info.cropHeight + (yoffset % info.iMCUSampleHeight);
        }
    }
    info.xCropOffset = xoffset ~/ info.iMCUSampleWidth;
    info.yCropOffset = yoffset ~/ info.iMCUSampleHeight;
  } else {
    info.xCropOffset = 0;
    info.yCropOffset = 0;
  }

  // Figure out whether we need workspace arrays
  needWorkspace = false;
  transposeIt = false;
  switch (info.transform) {
    case JXformCode.none:
      if (info.xCropOffset != 0 ||
          info.yCropOffset != 0 ||
          info.outputWidth > srcinfo.outputWidth ||
          info.outputHeight > srcinfo.outputHeight) {
        needWorkspace = true;
      }
      break;
    case JXformCode.flipH:
      if (info.trim) _trimRightEdge(info, srcinfo.outputWidth);
      if (info.yCropOffset != 0 || info.slowHflip) needWorkspace = true;
      break;
    case JXformCode.flipV:
      if (info.trim) _trimBottomEdge(info, srcinfo.outputHeight);
      needWorkspace = true;
      break;
    case JXformCode.transpose:
      needWorkspace = true;
      transposeIt = true;
      break;
    case JXformCode.transverse:
      if (info.trim) {
        _trimRightEdge(info, srcinfo.outputHeight);
        _trimBottomEdge(info, srcinfo.outputWidth);
      }
      needWorkspace = true;
      transposeIt = true;
      break;
    case JXformCode.rot90:
      if (info.trim) _trimRightEdge(info, srcinfo.outputHeight);
      needWorkspace = true;
      transposeIt = true;
      break;
    case JXformCode.rot180:
      if (info.trim) {
        _trimRightEdge(info, srcinfo.outputWidth);
        _trimBottomEdge(info, srcinfo.outputHeight);
      }
      needWorkspace = true;
      break;
    case JXformCode.rot270:
      if (info.trim) _trimBottomEdge(info, srcinfo.outputWidth);
      needWorkspace = true;
      transposeIt = true;
      break;
    case JXformCode.wipe:
      break;
    case JXformCode.drop:
      break;
    case JXformCode.roll:
      if (info.trim) {
        if (info.cropXoffset != 0) _trimRightEdge(info, srcinfo.outputWidth);
        if (info.cropYoffset != 0) _trimBottomEdge(info, srcinfo.outputHeight);
      }
      needWorkspace = true;
      break;
  }

  // Allocate workspace if needed
  if (needWorkspace) {
    List<JvirtBarrayPtr> coefArrays = List<JvirtBarrayPtr>.generate(
      info.numComponents,
      (_) => JvirtBarrayPtr(),
    );
    widthInImcus = jdivRoundUp(info.outputWidth, info.iMCUSampleWidth);
    heightInImcus = jdivRoundUp(info.outputHeight, info.iMCUSampleHeight);
    for (ci = 0; ci < info.numComponents; ci++) {
      final compptr = srcinfo.compInfo[ci];
      if (info.numComponents == 1) {
        hSampFactor = 1;
        vSampFactor = 1;
      } else if (transposeIt) {
        hSampFactor = compptr.vSampFactor;
        vSampFactor = compptr.hSampFactor;
      } else {
        hSampFactor = compptr.hSampFactor;
        vSampFactor = compptr.vSampFactor;
      }
      widthInBlocks = widthInImcus * hSampFactor;
      heightInBlocks = heightInImcus * vSampFactor;
      coefArrays[ci] = srcinfo.mem!.requestVirtBarray!(
        srcinfo,
        jpoolImage,
        false,
        widthInBlocks,
        heightInBlocks,
        vSampFactor,
      );
    }
    info.workspaceCoefArrays = coefArrays;
  } else {
    info.workspaceCoefArrays = null;
  }

  return true;
}

// ============================================================
// Transpose critical parameters
// ============================================================

void _transposeCriticalParameters(JpegCompress dstinfo) {
  int tblno, i, j, ci, itemp;
  int jtemp;

  // Transpose image dimensions
  jtemp = dstinfo.imageWidth;
  dstinfo.imageWidth = dstinfo.imageHeight;
  dstinfo.imageHeight = jtemp;
  itemp = dstinfo.minDctHScaledSize;
  dstinfo.minDctHScaledSize = dstinfo.minDctVScaledSize;
  dstinfo.minDctVScaledSize = itemp;

  // Transpose sampling factors
  for (ci = 0; ci < dstinfo.numComponents; ci++) {
    final compptr = dstinfo.compInfo[ci];
    itemp = compptr.hSampFactor;
    compptr.hSampFactor = compptr.vSampFactor;
    compptr.vSampFactor = itemp;
  }

  // Transpose quantization tables
  for (tblno = 0; tblno < numQuantTbls; tblno++) {
    final qtblptr = dstinfo.quantTblPtrs[tblno];
    if (qtblptr != null) {
      for (i = 0; i < dctSize; i++) {
        for (j = 0; j < i; j++) {
          int qtemp = qtblptr.quantval[i * dctSize + j];
          qtblptr.quantval[i * dctSize + j] = qtblptr.quantval[j * dctSize + i];
          qtblptr.quantval[j * dctSize + i] = qtemp;
        }
      }
    }
  }
}

// ============================================================
// Adjust Exif parameters
// ============================================================

void _adjustExifParameters(
  List<int> data,
  int length,
  int newWidth,
  int newHeight,
) {
  bool isMotorola;
  int numberOfTags, tagnum;
  int firstoffset, offset;
  int newValue;

  if (length < 12) return;

  // Discover byte order
  if (data[0] == 0x49 && data[1] == 0x49) {
    isMotorola = false;
  } else if (data[0] == 0x4D && data[1] == 0x4D) {
    isMotorola = true;
  } else {
    return;
  }

  // Check Tag Mark
  if (isMotorola) {
    if (data[2] != 0) return;
    if (data[3] != 0x2A) return;
  } else {
    if (data[3] != 0) return;
    if (data[2] != 0x2A) return;
  }

  // Get first IFD offset
  if (isMotorola) {
    if (data[4] != 0) return;
    if (data[5] != 0) return;
    firstoffset = data[6];
    firstoffset <<= 8;
    firstoffset += data[7];
  } else {
    if (data[7] != 0) return;
    if (data[6] != 0) return;
    firstoffset = data[5];
    firstoffset <<= 8;
    firstoffset += data[4];
  }
  if (firstoffset > length - 2) return;

  // Get number of directory entries
  if (isMotorola) {
    numberOfTags = data[firstoffset];
    numberOfTags <<= 8;
    numberOfTags += data[firstoffset + 1];
  } else {
    numberOfTags = data[firstoffset + 1];
    numberOfTags <<= 8;
    numberOfTags += data[firstoffset];
  }
  if (numberOfTags == 0) return;
  firstoffset += 2;

  // Search for ExifSubIFD offset Tag in IFD0
  for (;;) {
    if (firstoffset > length - 12) return;
    if (isMotorola) {
      tagnum = data[firstoffset];
      tagnum <<= 8;
      tagnum += data[firstoffset + 1];
    } else {
      tagnum = data[firstoffset + 1];
      tagnum <<= 8;
      tagnum += data[firstoffset];
    }
    if (tagnum == 0x8769) break;
    if (--numberOfTags == 0) return;
    firstoffset += 12;
  }

  // Get the ExifSubIFD offset
  if (isMotorola) {
    if (data[firstoffset + 8] != 0) return;
    if (data[firstoffset + 9] != 0) return;
    offset = data[firstoffset + 10];
    offset <<= 8;
    offset += data[firstoffset + 11];
  } else {
    if (data[firstoffset + 11] != 0) return;
    if (data[firstoffset + 10] != 0) return;
    offset = data[firstoffset + 9];
    offset <<= 8;
    offset += data[firstoffset + 8];
  }
  if (offset > length - 2) return;

  // Get number of directory entries in SubIFD
  if (isMotorola) {
    numberOfTags = data[offset];
    numberOfTags <<= 8;
    numberOfTags += data[offset + 1];
  } else {
    numberOfTags = data[offset + 1];
    numberOfTags <<= 8;
    numberOfTags += data[offset];
  }
  if (numberOfTags < 2) return;
  offset += 2;

  // Search for ExifImageWidth and ExifImageHeight Tags
  do {
    if (offset > length - 12) return;
    if (isMotorola) {
      tagnum = data[offset];
      tagnum <<= 8;
      tagnum += data[offset + 1];
    } else {
      tagnum = data[offset + 1];
      tagnum <<= 8;
      tagnum += data[offset];
    }
    if (tagnum == 0xA002 || tagnum == 0xA003) {
      if (tagnum == 0xA002) {
        newValue = newWidth;
      } else {
        newValue = newHeight;
      }
      if (isMotorola) {
        data[offset + 2] = 0;
        data[offset + 3] = 4;
        data[offset + 4] = 0;
        data[offset + 5] = 0;
        data[offset + 6] = 0;
        data[offset + 7] = 1;
        data[offset + 8] = 0;
        data[offset + 9] = 0;
        data[offset + 10] = (newValue >> 8) & 0xFF;
        data[offset + 11] = newValue & 0xFF;
      } else {
        data[offset + 2] = 4;
        data[offset + 3] = 0;
        data[offset + 4] = 1;
        data[offset + 5] = 0;
        data[offset + 6] = 0;
        data[offset + 7] = 0;
        data[offset + 8] = newValue & 0xFF;
        data[offset + 9] = (newValue >> 8) & 0xFF;
        data[offset + 10] = 0;
        data[offset + 11] = 0;
      }
    }
    offset += 12;
  } while (--numberOfTags != 0);
}

// ============================================================
// Adjust output image parameters
// ============================================================

/// Adjust output image parameters as needed.
///
/// This must be called after jpegCopyCriticalParameters()
/// and before jpegWriteCoefficients().
///
/// Returns the set of virtual coefficient arrays to be written
/// (either the ones allocated by jtransformRequestWorkspace, or the
/// original source data arrays).
List<JvirtBarrayPtr> jtransformAdjustParameters(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  List<JvirtBarrayPtr> srcCoefArrays,
  JpegTransformInfo info,
) {
  // If force-to-grayscale is requested, adjust destination parameters
  if (info.forceGrayscale) {
    if (((dstinfo.jpegColorSpace == JColorSpace.yCbCr &&
                dstinfo.numComponents == 3) ||
            (dstinfo.jpegColorSpace == JColorSpace.grayscale &&
                dstinfo.numComponents == 1)) &&
        srcinfo.compInfo[0].hSampFactor == srcinfo.maxHSampFactor &&
        srcinfo.compInfo[0].vSampFactor == srcinfo.maxVSampFactor) {
      // We use jpegSetColorspace to make sure subsidiary settings get
      // fixed properly.  Among other things, it sets the target
      // hSampFactor & vSampFactor to 1, which typically won't match the
      // source.  We have to preserve the source's quantization table
      // number, however.
      final svQuantTblNo = dstinfo.compInfo[0].quantTblNo;
      jpegSetColorspace(dstinfo, JColorSpace.grayscale);
      dstinfo.compInfo[0].quantTblNo = svQuantTblNo;
    } else {
      errexit(dstinfo, JMessageCode.jerrConversionNotimpl);
    }
  } else if (info.numComponents == 1) {
    dstinfo.compInfo[0].hSampFactor = 1;
    dstinfo.compInfo[0].vSampFactor = 1;
  }

  // Correct the destination's image dimensions
  dstinfo.jpegWidth = info.outputWidth;
  dstinfo.jpegHeight = info.outputHeight;

  // Transpose destination image parameters, adjust quantization
  switch (info.transform) {
    case JXformCode.transpose:
    case JXformCode.transverse:
    case JXformCode.rot90:
    case JXformCode.rot270:
      _transposeCriticalParameters(dstinfo);
      break;
    case JXformCode.drop:
      if (info.dropWidth != 0 && info.dropHeight != 0) {
        _adjustQuant(
          srcinfo,
          srcCoefArrays,
          info.dropPtr!,
          info.dropCoefArrays!,
          info.trim,
          dstinfo,
        );
      }
      break;
    default:
      break;
  }

  // Adjust Exif properties
  if (srcinfo.markerList != null &&
      srcinfo.markerList!.marker == jpegApp0 + 1 &&
      srcinfo.markerList!.dataLength >= 6 &&
      srcinfo.markerList!.data[0] == 0x45 &&
      srcinfo.markerList!.data[1] == 0x78 &&
      srcinfo.markerList!.data[2] == 0x69 &&
      srcinfo.markerList!.data[3] == 0x66 &&
      srcinfo.markerList!.data[4] == 0 &&
      srcinfo.markerList!.data[5] == 0) {
    // Suppress output of JFIF marker
    dstinfo.writeJfifHeader = false;
    // Adjust Exif image parameters
    if (dstinfo.jpegWidth != srcinfo.imageWidth ||
        dstinfo.jpegHeight != srcinfo.imageHeight) {
      _adjustExifParameters(
        srcinfo.markerList!.data.sublist(6),
        srcinfo.markerList!.dataLength - 6,
        dstinfo.jpegWidth,
        dstinfo.jpegHeight,
      );
    }
  }

  // Return the appropriate output data set
  if (info.workspaceCoefArrays != null) {
    return info.workspaceCoefArrays!;
  }
  return srcCoefArrays;
}

// ============================================================
// Execute transformation
// ============================================================

/// Execute the actual transformation, if any.
///
/// This must be called *after* jpegWriteCoefficients, because it depends
/// on jpegWriteCoefficients to have computed subsidiary values such as
/// the per-component width and height fields in the destination object.
void jtransformExecuteTransform(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  List<JvirtBarrayPtr> srcCoefArrays,
  JpegTransformInfo info,
) {
  List<JvirtBarrayPtr>? dstCoefArrays = info.workspaceCoefArrays;

  switch (info.transform) {
    case JXformCode.none:
      if (info.outputWidth > srcinfo.outputWidth ||
          info.outputHeight > srcinfo.outputHeight) {
        if (info.outputWidth > srcinfo.outputWidth &&
            info.cropWidthSet == JCropCode.reflect) {
          _doCropExtReflect(
            srcinfo,
            dstinfo,
            info,
            srcCoefArrays,
            dstCoefArrays!,
          );
        } else if (info.outputWidth > srcinfo.outputWidth &&
            info.cropWidthSet == JCropCode.force) {
          _doCropExtFlat(srcinfo, dstinfo, info, srcCoefArrays, dstCoefArrays!);
        } else {
          _doCropExtZero(srcinfo, dstinfo, info, srcCoefArrays, dstCoefArrays!);
        }
      } else if (info.xCropOffset != 0 || info.yCropOffset != 0) {
        _doCrop(
          srcinfo,
          dstinfo,
          info.xCropOffset,
          info.yCropOffset,
          srcCoefArrays,
          dstCoefArrays!,
        );
      }
      break;
    case JXformCode.flipH:
      if (info.yCropOffset != 0 || info.slowHflip) {
        _doFlipH(
          srcinfo,
          dstinfo,
          info.xCropOffset,
          info.yCropOffset,
          srcCoefArrays,
          dstCoefArrays!,
        );
      } else {
        _doFlipHNoCrop(srcinfo, dstinfo, info.xCropOffset, srcCoefArrays);
      }
      break;
    case JXformCode.flipV:
      _doFlipV(
        srcinfo,
        dstinfo,
        info.xCropOffset,
        info.yCropOffset,
        srcCoefArrays,
        dstCoefArrays!,
      );
      break;
    case JXformCode.transpose:
      _doTranspose(
        srcinfo,
        dstinfo,
        info.xCropOffset,
        info.yCropOffset,
        srcCoefArrays,
        dstCoefArrays!,
      );
      break;
    case JXformCode.transverse:
      _doTransverse(
        srcinfo,
        dstinfo,
        info.xCropOffset,
        info.yCropOffset,
        srcCoefArrays,
        dstCoefArrays!,
      );
      break;
    case JXformCode.rot90:
      _doRot90(
        srcinfo,
        dstinfo,
        info.xCropOffset,
        info.yCropOffset,
        srcCoefArrays,
        dstCoefArrays!,
      );
      break;
    case JXformCode.rot180:
      _doRot180(
        srcinfo,
        dstinfo,
        info.xCropOffset,
        info.yCropOffset,
        srcCoefArrays,
        dstCoefArrays!,
      );
      break;
    case JXformCode.rot270:
      _doRot270(
        srcinfo,
        dstinfo,
        info.xCropOffset,
        info.yCropOffset,
        srcCoefArrays,
        dstCoefArrays!,
      );
      break;
    case JXformCode.wipe:
      if (info.cropWidthSet == JCropCode.reflect &&
          info.yCropOffset == 0 &&
          info.dropHeight ==
              jdivRoundUp(info.outputHeight, info.iMCUSampleHeight) &&
          (info.xCropOffset == 0 ||
              info.xCropOffset + info.dropWidth ==
                  jdivRoundUp(info.outputWidth, info.iMCUSampleWidth))) {
        _doReflect(
          srcinfo,
          dstinfo,
          info.xCropOffset,
          srcCoefArrays,
          info.dropWidth,
          info.dropHeight,
        );
      } else if (info.cropWidthSet == JCropCode.force) {
        _doFlatten(
          srcinfo,
          dstinfo,
          info.xCropOffset,
          info.yCropOffset,
          srcCoefArrays,
          info.dropWidth,
          info.dropHeight,
        );
      } else {
        _doWipe(
          srcinfo,
          dstinfo,
          info.xCropOffset,
          info.yCropOffset,
          srcCoefArrays,
          info.dropWidth,
          info.dropHeight,
        );
      }
      break;
    case JXformCode.drop:
      if (info.dropWidth != 0 && info.dropHeight != 0) {
        _doDrop(
          srcinfo,
          dstinfo,
          info.xCropOffset,
          info.yCropOffset,
          srcCoefArrays,
          info.dropPtr!,
          info.dropCoefArrays!,
          info.dropWidth,
          info.dropHeight,
        );
      }
      break;
    case JXformCode.roll:
      _doRoll(
        srcinfo,
        dstinfo,
        info.xCropOffset,
        info.yCropOffset,
        srcCoefArrays,
        dstCoefArrays!,
      );
      break;
  }
}

/// Determine whether lossless transformation is perfectly possible
/// for a specified image and transformation.
bool jtransformPerfectTransform(
  int imageWidth,
  int imageHeight,
  int mcuWidth,
  int mcuHeight,
  JpegTransformInfo info,
) {
  bool result = true;

  switch (info.transform) {
    case JXformCode.flipH:
    case JXformCode.rot270:
      if (imageWidth % mcuWidth != 0) result = false;
      break;
    case JXformCode.flipV:
    case JXformCode.rot90:
      if (imageHeight % mcuHeight != 0) result = false;
      break;
    case JXformCode.transverse:
    case JXformCode.rot180:
      if (imageWidth % mcuWidth != 0) result = false;
      if (imageHeight % mcuHeight != 0) result = false;
      break;
    case JXformCode.roll:
      if (imageWidth % mcuWidth != 0 && info.cropXoffset != 0) result = false;
      if (imageHeight % mcuHeight != 0 && info.cropYoffset != 0) result = false;
      break;
    default:
      break;
  }

  return result;
}

// ============================================================
// Marker copying support
// ============================================================

/// Setup decompression object to save desired markers in memory.
/// This must be called before jpegReadHeader() to have the desired effect.
void jcopyMarkersSetup(JpegDecompress srcinfo, JCopyOption option) {
  // Save comments unless JCOPYOPT_NONE or JCOPYOPT_ICC specified
  if (option != JCopyOption.none && option != JCopyOption.icc) {
    jpegSaveMarkers(srcinfo, jpegCom, 0xFFFF);
  }
  // Save all APPn markers iff JCOPYOPT_ALL* specified
  if (option == JCopyOption.all || option == JCopyOption.allExceptIcc) {
    for (int m = 0; m < 16; m++) {
      if (option == JCopyOption.allExceptIcc && m == 2) continue;
      jpegSaveMarkers(srcinfo, jpegApp0 + m, 0xFFFF);
    }
  }
  // Save only APP2 markers if JCOPYOPT_ICC specified
  if (option == JCopyOption.icc) {
    jpegSaveMarkers(srcinfo, jpegApp0 + 2, 0xFFFF);
  }
}

/// Copy markers saved in the given source object to the destination object.
/// This should be called just after jpegStartCompress() or
/// jpegWriteCoefficients().
void jcopyMarkersExecute(
  JpegDecompress srcinfo,
  JpegCompress dstinfo,
  JCopyOption option,
) {
  JpegSavedMarker? marker = srcinfo.markerList;
  while (marker != null) {
    if (option == JCopyOption.none) {
      marker = marker.next;
      continue;
    } else if (option == JCopyOption.comments) {
      if (marker.marker != jpegCom) {
        marker = marker.next;
        continue;
      }
    } else if (option == JCopyOption.allExceptIcc) {
      if (marker.marker == jpegApp0 + 2) {
        marker = marker.next;
        continue;
      }
    } else if (option == JCopyOption.icc) {
      if (marker.marker != jpegApp0 + 2) {
        marker = marker.next;
        continue;
      }
    }
    // To avoid confusion, we do not output JFIF and Adobe APP14 markers
    // if the encoder library already wrote one.
    if (dstinfo.writeJfifHeader &&
        marker.marker == jpegApp0 &&
        marker.dataLength >= 5 &&
        marker.data[0] == 0x4A &&
        marker.data[1] == 0x46 &&
        marker.data[2] == 0x49 &&
        marker.data[3] == 0x46 &&
        marker.data[4] == 0) {
      marker = marker.next;
      continue; // reject duplicate JFIF
    }
    if (dstinfo.writeAdobeMarker &&
        marker.marker == jpegApp0 + 14 &&
        marker.dataLength >= 5 &&
        marker.data[0] == 0x41 &&
        marker.data[1] == 0x64 &&
        marker.data[2] == 0x6F &&
        marker.data[3] == 0x62 &&
        marker.data[4] == 0x65) {
      marker = marker.next;
      continue; // reject duplicate Adobe
    }
    // Write the marker
    jpegWriteMarker(dstinfo, marker.marker, marker.data, marker.dataLength);
    marker = marker.next;
  }
}

/// Stub for jpeg_write_marker (implemented in jcmarker.dart's API).
void jpegWriteMarker(
  JpegCompress cinfo,
  int marker,
  List<int> data,
  int dataLen,
) {
  // This is normally implemented as part of the JPEG library API.
  // See jcmarker.dart for the actual implementation.
  cinfo.marker!.writeMarkerHeader!(cinfo, marker, dataLen);
  for (int i = 0; i < dataLen; i++) {
    cinfo.marker!.writeMarkerByte!(cinfo, data[i]);
  }
}
