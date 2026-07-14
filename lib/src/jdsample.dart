/*
 * jdsample.dart
 *
 * Dart port of jdsample.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright 2009 Pierre Ossman <ossman@cendio.se> for Cendio AB
 * Copyright (C) 2010, 2015-2016, 2022, 2024-2026, D. R. Commander.
 * Copyright (C) 2015, Google, Inc.
 * Copyright (C) 2019-2020, Arm Limited.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains upsampling routines.
 *
 * Upsampling input data is counted in "row groups".  A row group is defined to
 * be (v_samp_factor * DCT_scaled_size / min_DCT_scaled_size) sample rows of
 * each component.  Upsampling will normally produce max_v_samp_factor rows of
 * each component from each row group (but this could vary if the upsampler is
 * applying a scale factor of its own).
 *
 * An excellent reference for image resampling is
 *   Digital Image Warping, George Wolberg, 1990.
 *   Pub. by IEEE Computer Society Press, Los Alamitos, CA. ISBN 0-8186-8944-7.
 */

import 'dart:typed_data';

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jutils.dart';

// ============================================================
// Private subobject
// ============================================================

/// Pointer to routine to upsample a single component.
///
/// [inputData] is the full component sample array and [inRow0] is the index
/// of the first row of the current row group within it.  In the C code the
/// row-group offset is applied via pointer arithmetic and the fancy v2
/// upsamplers read context rows at negative indices; here they read
/// `inputData[inRow0 - 1]`, which the main controller's "funny pointer"
/// lists guarantee to be valid (one row group of context precedes row 0).
typedef Upsample1Ptr =
    void Function(
      JpegDecompress cinfo,
      JpegComponentInfo compptr,
      JSampArray inputData,
      int inRow0,
      JSampArray outputData,
    );

/// Private upsampler state (mirrors my_upsampler)
class _MyUpsampler extends JpegUpsampler {
  /// Per-component upsample method pointers
  List<Upsample1Ptr?> methods = List<Upsample1Ptr?>.filled(maxComponents, null);

  /// Height of an input row group (per component)
  List<int> rowgroupHeight = List<int>.filled(maxComponents, 0);

  /// Per-component horizontal expansion factor (for int_upsample)
  List<int> hExpand = List<int>.filled(maxComponents, 0);

  /// Per-component vertical expansion factor (for int_upsample)
  List<int> vExpand = List<int>.filled(maxComponents, 0);

  /// Color buffer: per-component upsampled data
  List<JSampArray?> colorBuf = List<JSampArray?>.filled(maxComponents, null);

  /// Snapshot of [colorBuf] handed to the color converter (rebuilt when the
  /// conversion buffer is refilled, so no per-row allocations are needed).
  final List<JSampArray> colorImage = List<JSampArray>.filled(
    maxComponents,
    const [],
  );

  /// Next row to be emitted from color_buf
  int nextRowOut = 0;

  /// Remaining rows to be processed
  int rowsToGo = 0;
}

/// Convenience accessor
_MyUpsampler _getUpsampler(JpegDecompress cinfo) =>
    cinfo.upsample as _MyUpsampler;

/// jpeg_skip_scanlines() (jdapistd.c) pokes the separate upsampler's state
/// directly; these expose the two fields it touches.  Only valid when the
/// merged upsampler is not in use.
void skipResetUpsampler(JpegDecompress cinfo) {
  final upsample = _getUpsampler(cinfo);
  upsample.nextRowOut = cinfo.maxVSampFactor;
  upsample.rowsToGo = cinfo.outputHeight - cinfo.outputScanline;
}

/// See [skipResetUpsampler]; sets only rows_to_go.
void skipSetRowsToGo(JpegDecompress cinfo) {
  _getUpsampler(cinfo).rowsToGo = cinfo.outputHeight - cinfo.outputScanline;
}

// ============================================================
// start_pass_upsample
// ============================================================

/// Initialize for an upsampling pass.
void startPassUpsample(JpegDecompress cinfo) {
  final _MyUpsampler upsample = _getUpsampler(cinfo);

  // Mark the conversion buffer empty
  upsample.nextRowOut = cinfo.maxVSampFactor;
  // Initialize total-height counter for detecting bottom of image
  upsample.rowsToGo = cinfo.outputHeight;
}

// ============================================================
// sep_upsample
// ============================================================

/// Control routine to do upsampling (and color conversion).
///
/// In this version we upsample each component independently.
/// We upsample one row group into the conversion buffer, then apply
/// color conversion a row at a time.
void sepUpsample(
  JpegDecompress cinfo,
  JSampImage inputBuf,
  List<int> inRowGroupCtr,
  int inRowGroupsAvail,
  JSampArray outputBuf,
  List<int> outRowCtr,
  int outRowsAvail,
) {
  final _MyUpsampler upsample = _getUpsampler(cinfo);

  // Fill the conversion buffer, if it's empty
  if (upsample.nextRowOut >= cinfo.maxVSampFactor) {
    for (int ci = 0; ci < cinfo.numComponents; ci++) {
      final JpegComponentInfo compptr = cinfo.compInfo[ci];
      // Invoke per-component upsample method.
      // For fullsize_upsample, the method sets upsample.colorBuf[ci] directly.
      // For other methods, colorBuf[ci] is pre-allocated and we pass it in.
      // In context mode the component arrays carry one leading row group of
      // context rows, so the first data row sits at index rowgroupHeight[ci].
      final int rgH = upsample.rowgroupHeight[ci];
      final int inRow0 =
          inRowGroupCtr[0] * rgH + (upsample.needContextRows ? rgH : 0);
      upsample.methods[ci]!(
        cinfo,
        compptr,
        inputBuf[ci],
        inRow0,
        upsample.colorBuf[ci] ?? const [],
      );
      // For noop_upsample components colorBuf is null; those are never
      // referenced by the color converter.
      upsample.colorImage[ci] = upsample.colorBuf[ci] ?? const [];
    }
    upsample.nextRowOut = 0;
  }

  // Color-convert and emit rows

  // How many we have in the buffer:
  int numRows = cinfo.maxVSampFactor - upsample.nextRowOut;
  // Not more than the distance to the end of the image.  Need this test
  // in case the image height is not a multiple of max_v_samp_factor:
  if (numRows > upsample.rowsToGo) {
    numRows = upsample.rowsToGo;
  }
  // And not more than what the client can accept:
  final int remaining = outRowsAvail - outRowCtr[0];
  if (numRows > remaining) {
    numRows = remaining;
  }

  // Color-convert the rows starting at nextRowOut.  The converter takes a
  // starting input row, so no sublist views are needed on the input side.
  // Skip the sublist copy in the common case (offset 0, one row per call).
  final JSampArray outRows = outRowCtr[0] == 0
      ? outputBuf
      : outputBuf.sublist(outRowCtr[0]);
  cinfo.cconvert!.colorConvert!(
    cinfo,
    upsample.colorImage,
    upsample.nextRowOut,
    outRows,
    numRows,
  );

  // Adjust counts
  outRowCtr[0] += numRows;
  upsample.rowsToGo -= numRows;
  upsample.nextRowOut += numRows;
  // When the buffer is emptied, declare this input row group consumed
  if (upsample.nextRowOut >= cinfo.maxVSampFactor) {
    inRowGroupCtr[0]++;
  }
}

// ============================================================
// fullsize_upsample
// ============================================================

/// For full-size components, we just make color_buf[ci] point at the
/// input buffer, and thus avoid copying any data.  Note that this is
/// safe only because sep_upsample doesn't declare the input row group
/// "consumed" until we are done color converting and emitting it.
void fullsizeUpsample(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  int inRow0,
  JSampArray outputData,
) {
  // In the C version, *output_data_ptr = input_data.
  // Since we can't do pointer-to-pointer in Dart, we copy the row references.
  // The caller (sepUpsample) uses upsample.colorBuf[ci] which we modify here.
  // Skip the sublist copy when there is no row offset to fold in.
  final _MyUpsampler upsample = _getUpsampler(cinfo);
  upsample.colorBuf[compptr.componentIndex] = inRow0 == 0
      ? inputData
      : inputData.sublist(inRow0);
}

// ============================================================
// noop_upsample
// ============================================================

/// This is a no-op version used for "uninteresting" components.
/// These components will not be referenced by color conversion.
void noopUpsample(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  int inRow0,
  JSampArray outputData,
) {
  // safety check — set to null
  final _MyUpsampler upsample = _getUpsampler(cinfo);
  upsample.colorBuf[compptr.componentIndex] = null;
}

// ============================================================
// int_upsample (arbitrary integral ratios)
// ============================================================

/// This version handles any integral sampling ratios.
/// This is not used for typical JPEG files, so it need not be fast.  Nor, for
/// that matter, is it particularly accurate: the algorithm is simple
/// replication of the input sample onto the corresponding output components.
/// The hi-falutin sampling literature refers to this as a "box filter".  A box
/// filter tends to introduce visible artifacts, so if you are actually going to
/// use 3:1 or 4:1 sampling ratios you would be well advised to improve this
/// code.
void intUpsample(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  int inRow0,
  JSampArray outputData,
) {
  final _MyUpsampler upsample = _getUpsampler(cinfo);
  final int hExpand = upsample.hExpand[compptr.componentIndex];
  final int vExpand = upsample.vExpand[compptr.componentIndex];
  final int outWidth = cinfo.outputWidth;

  int inrow = 0;
  int outrow = 0;
  while (outrow < cinfo.maxVSampFactor) {
    // Generate one output row with proper horizontal expansion
    final JSampRow inptr = inputData[inRow0 + inrow];
    final JSampRow outptr = outputData[outrow];
    int ip = 0;
    int op = 0;
    while (op < outWidth) {
      final int invalue = inptr[ip++];
      for (int h = 0; h < hExpand; h++) {
        outptr[op++] = invalue;
      }
    }
    // Generate any additional output rows by duplicating the first one
    if (vExpand > 1) {
      jcopySampleRows(
        outputData,
        outrow,
        outputData,
        outrow + 1,
        vExpand - 1,
        cinfo.outputWidth,
      );
    }
    inrow++;
    outrow += vExpand;
  }
}

// ============================================================
// h2v1_upsample
// ============================================================

/// Fast processing for the common case of 2:1 horizontal and 1:1 vertical.
/// It's still a box filter.
void h2v1Upsample(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  int inRow0,
  JSampArray outputData,
) {
  final int outWidth = cinfo.outputWidth;

  for (int inrow = 0; inrow < cinfo.maxVSampFactor; inrow++) {
    final JSampRow inptr = inputData[inRow0 + inrow];
    final JSampRow outptr = outputData[inrow];
    int ip = 0;
    int op = 0;
    while (op < outWidth) {
      final int invalue = inptr[ip++];
      outptr[op++] = invalue;
      outptr[op++] = invalue;
    }
  }
}

// ============================================================
// h2v2_upsample
// ============================================================

/// Fast processing for the common case of 2:1 horizontal and 2:1 vertical.
/// It's still a box filter.
void h2v2Upsample(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  int inRow0,
  JSampArray outputData,
) {
  final int outWidth = cinfo.outputWidth;

  int inrow = 0;
  int outrow = 0;
  while (outrow < cinfo.maxVSampFactor) {
    final JSampRow inptr = inputData[inRow0 + inrow];
    final JSampRow outptr = outputData[outrow];
    int ip = 0;
    int op = 0;
    while (op < outWidth) {
      final int invalue = inptr[ip++];
      outptr[op++] = invalue;
      outptr[op++] = invalue;
    }
    jcopySampleRows(
      outputData,
      outrow,
      outputData,
      outrow + 1,
      1,
      cinfo.outputWidth,
    );
    inrow++;
    outrow += 2;
  }
}

// ============================================================
// h2v1_fancy_upsample
// ============================================================

/// Fancy processing for the common case of 2:1 horizontal and 1:1 vertical.
///
/// The upsampling algorithm is linear interpolation between component centers,
/// also known as a "triangle filter".  This is a good compromise between speed
/// and visual quality.  The centers of the output components are 1/4 and 3/4 of
/// the way between input component centers.
///
/// A note about the "bias" calculations: when rounding fractional values to
/// integer, we do not want to always round 0.5 up to the next integer.
/// If we did that, we'd introduce a noticeable bias towards larger values.
/// Instead, this code is arranged so that 0.5 will be rounded up or down at
/// alternate pixel locations (a simple ordered dither pattern).
void h2v1FancyUpsample(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  int inRow0,
  JSampArray outputData,
) {
  for (int inrow = 0; inrow < cinfo.maxVSampFactor; inrow++) {
    final Uint16List inptr = inputData[inRow0 + inrow] as Uint16List;
    final Uint16List outptr = outputData[inrow] as Uint16List;

    // Special case for first column
    int invalue = inptr[0];
    outptr[0] = invalue;
    outptr[1] = (invalue * 3 + inptr[1] + 2) >> 2;
    int ip = 1;
    int op = 2;

    for (int colctr = compptr.downsampledWidth - 2; colctr > 0; colctr--) {
      // General case: 3/4 * nearer component + 1/4 * further component
      invalue = inptr[ip] * 3;
      ip++;
      outptr[op++] = (invalue + inptr[ip - 2] + 1) >> 2;
      outptr[op++] = (invalue + inptr[ip] + 2) >> 2;
    }

    // Special case for last column
    invalue = inptr[ip];
    outptr[op++] = (invalue * 3 + inptr[ip - 1] + 1) >> 2;
    outptr[op] = invalue;
  }
}

// ============================================================
// h1v2_fancy_upsample
// ============================================================

/// Fancy processing for 1:1 horizontal and 2:1 vertical (4:4:0 subsampling).
///
/// This is a less common case, but it can be encountered when losslessly
/// rotating/transposing a JPEG file that uses 4:2:2 chroma subsampling.
void h1v2FancyUpsample(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  int inRow0,
  JSampArray outputData,
) {
  final int downsampledWidth = compptr.downsampledWidth;

  int inrow = 0;
  int outrow = 0;
  while (outrow < cinfo.maxVSampFactor) {
    for (int v = 0; v < 2; v++) {
      // inptr0 points to nearest input row, inptr1 points to next nearest
      final Uint16List inptr0 = inputData[inRow0 + inrow] as Uint16List;
      final Uint16List inptr1;
      final int bias;
      if (v == 0) {
        // next nearest is row above (context row provided by jdmainct)
        inptr1 = inputData[inRow0 + inrow - 1] as Uint16List;
        bias = 1;
      } else {
        // next nearest is row below (context row provided by jdmainct)
        inptr1 = inputData[inRow0 + inrow + 1] as Uint16List;
        bias = 2;
      }
      final Uint16List outptr = outputData[outrow++] as Uint16List;

      for (int colctr = 0; colctr < downsampledWidth; colctr++) {
        final int thiscolsum = inptr0[colctr] * 3 + inptr1[colctr];
        outptr[colctr] = (thiscolsum + bias) >> 2;
      }
    }
    inrow++;
  }
}

// ============================================================
// h2v2_fancy_upsample
// ============================================================

/// Fancy processing for the common case of 2:1 horizontal and 2:1 vertical.
/// Again a triangle filter; see comments for h2v1 case, above.
///
/// It is OK for us to reference the adjacent input rows because we demanded
/// context from the main buffer controller (see initialization code).
void h2v2FancyUpsample(
  JpegDecompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  int inRow0,
  JSampArray outputData,
) {
  final int downsampledWidth = compptr.downsampledWidth;

  int inrow = 0;
  int outrow = 0;
  while (outrow < cinfo.maxVSampFactor) {
    for (int v = 0; v < 2; v++) {
      // inptr0 points to nearest input row, inptr1 points to next nearest
      final Uint16List inptr0 = inputData[inRow0 + inrow] as Uint16List;
      final Uint16List inptr1;
      if (v == 0) {
        // next nearest is row above (context row provided by jdmainct)
        inptr1 = inputData[inRow0 + inrow - 1] as Uint16List;
      } else {
        // next nearest is row below (context row provided by jdmainct)
        inptr1 = inputData[inRow0 + inrow + 1] as Uint16List;
      }
      final Uint16List outptr = outputData[outrow++] as Uint16List;

      // Special case for first column
      int thiscolsum = inptr0[0] * 3 + inptr1[0];
      int nextcolsum = inptr0[1] * 3 + inptr1[1];
      outptr[0] = (thiscolsum * 4 + 8) >> 4;
      outptr[1] = (thiscolsum * 3 + nextcolsum + 7) >> 4;
      int lastcolsum = thiscolsum;
      thiscolsum = nextcolsum;

      int ip = 2;
      int op = 2;
      for (int colctr = downsampledWidth - 2; colctr > 0; colctr--) {
        // General case: 3/4 * nearer component + 1/4 * further component in
        // each dimension, thus 9/16, 3/16, 3/16, 1/16 overall
        nextcolsum = inptr0[ip] * 3 + inptr1[ip];
        ip++;
        outptr[op++] = (thiscolsum * 3 + lastcolsum + 8) >> 4;
        outptr[op++] = (thiscolsum * 3 + nextcolsum + 7) >> 4;
        lastcolsum = thiscolsum;
        thiscolsum = nextcolsum;
      }

      // Special case for last column
      outptr[op++] = (thiscolsum * 3 + lastcolsum + 8) >> 4;
      outptr[op] = (thiscolsum * 4 + 7) >> 4;
    }
    inrow++;
  }
}

// ============================================================
// Module initialization routine for upsampling
// ============================================================

/// Initialize the upsampler for a decompression run.
/// Mirrors _jinit_upsampler() in jdsample.c.
void jinitUpsampler(JpegDecompress cinfo) {
  // Verify data precision
  if (cinfo.master != null && cinfo.master!.lossless) {
    if (cinfo.dataPrecision > 16 || cinfo.dataPrecision < 2) {
      errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
    }
  } else {
    if (cinfo.dataPrecision != 8 && cinfo.dataPrecision != 12) {
      errexit1(cinfo, JMessageCode.jerrBadPrecision, cinfo.dataPrecision);
    }
  }

  final _MyUpsampler upsample;
  if (!cinfo.master!.jinitUpsamplerNoAlloc) {
    upsample = _MyUpsampler();
    cinfo.upsample = upsample;
    upsample.startPass = startPassUpsample;
    upsample.upsample = sepUpsample;
    upsample.needContextRows = false; // until we find out differently
  } else {
    upsample = _getUpsampler(cinfo);
  }

  if (cinfo.ccir601Sampling) {
    // this isn't supported
    errexit(cinfo, JMessageCode.jerrCcir601Notimpl);
  }

  // jdmainct.c doesn't support context rows when min_DCT_scaled_size = 1,
  // so don't ask for it.
  final bool doFancy = cinfo.doFancyUpsampling && cinfo.minDctHScaledSize > 1;

  // Verify we can handle the sampling factors, select per-component methods,
  // and create storage as needed.
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final JpegComponentInfo compptr = cinfo.compInfo[ci];

    // Compute size of an "input group" after IDCT scaling.  This many samples
    // are to be converted to max_h_samp_factor * max_v_samp_factor components.
    final int hInGroup =
        (compptr.hSampFactor * compptr.dctHScaledSize) ~/
        cinfo.minDctHScaledSize;
    final int vInGroup =
        (compptr.vSampFactor * compptr.dctVScaledSize) ~/
        cinfo.minDctVScaledSize;
    final int hOutGroup = cinfo.maxHSampFactor;
    final int vOutGroup = cinfo.maxVSampFactor;
    upsample.rowgroupHeight[ci] = vInGroup; // save for use later
    bool needBuffer = true;

    if (!compptr.componentNeeded) {
      // Don't bother to upsample an uninteresting component.
      upsample.methods[ci] = noopUpsample;
      needBuffer = false;
    } else if (hInGroup == hOutGroup && vInGroup == vOutGroup) {
      // Fullsize components can be processed without any work.
      upsample.methods[ci] = fullsizeUpsample;
      needBuffer = false;
    } else if (hInGroup * 2 == hOutGroup && vInGroup == vOutGroup) {
      // Special cases for 2h1v upsampling
      if (doFancy && compptr.downsampledWidth > 2) {
        upsample.methods[ci] = h2v1FancyUpsample;
      } else {
        upsample.methods[ci] = h2v1Upsample;
      }
    } else if (hInGroup == hOutGroup && vInGroup * 2 == vOutGroup && doFancy) {
      // Non-fancy upsampling is handled by the generic method
      upsample.methods[ci] = h1v2FancyUpsample;
      upsample.needContextRows = true;
    } else if (hInGroup * 2 == hOutGroup && vInGroup * 2 == vOutGroup) {
      // Special cases for 2h2v upsampling
      if (doFancy && compptr.downsampledWidth > 2) {
        upsample.methods[ci] = h2v2FancyUpsample;
        upsample.needContextRows = true;
      } else {
        upsample.methods[ci] = h2v2Upsample;
      }
    } else if ((hOutGroup % hInGroup) == 0 && (vOutGroup % vInGroup) == 0) {
      // Generic integral-factors upsampling method
      upsample.methods[ci] = intUpsample;
      upsample.hExpand[ci] = hOutGroup ~/ hInGroup;
      upsample.vExpand[ci] = vOutGroup ~/ vInGroup;
    } else {
      errexit(cinfo, JMessageCode.jerrFractSampleNotimpl);
    }

    if (needBuffer && !cinfo.master!.jinitUpsamplerNoAlloc) {
      final int samplesPerRow = jroundUp(
        cinfo.outputWidth,
        cinfo.maxHSampFactor,
      );
      // Uint16List rows, matching the jmemmgr sample-row representation
      // that the typed upsample/color-convert loops rely on.
      upsample.colorBuf[ci] = List<JSampRow>.generate(
        cinfo.maxVSampFactor,
        (_) => Uint16List(samplesPerRow),
      );
    }
  }
}
