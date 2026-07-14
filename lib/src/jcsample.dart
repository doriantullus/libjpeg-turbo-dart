/*
 * jcsample.dart
 *
 * Dart port of jcsample.c
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1996, Thomas G. Lane.
 * Lossless JPEG Modifications:
 * Copyright (C) 1999, Ken Murchison.
 * libjpeg-turbo Modifications:
 * Copyright 2009 Pierre Ossman <ossman@cendio.se> for Cendio AB
 * Copyright (C) 2015, 2019, 2022, 2024-2026, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains downsampling routines.
 *
 * Downsampling input data is counted in "row groups".  A row group is defined
 * to be max_v_samp_factor rows of each component, from which the downsampler
 * produces v_samp_factor sample rows.  A single row group is processed in each
 * call to the downsampler module.
 *
 * The downsampler is responsible for edge-expansion of its output data
 * to fill an integral number of DCT blocks horizontally.  The source buffer
 * may be modified if it is helpful for this purpose (the source buffer is
 * allocated wide enough to correspond to the desired output width).
 * The caller (the prep controller) is responsible for vertical padding.
 *
 * The downsampler may request "context rows" by setting need_context_rows
 * during startup.  In this case, the input arrays will contain at least one
 * row group's worth of components above and below the passed-in data; the
 * caller will create dummy rows at image top and bottom by replicating the
 * first or last real component row(s).
 *
 * An excellent reference for image resampling is
 *   Digital Image Warping, George Wolberg, 1990.
 *   Pub. by IEEE Computer Society Press, Los Alamitos, CA. ISBN 0-8186-8944-7.
 *
 * The downsampling algorithm used here is a simple average of the source
 * components covered by the output sample.  The hi-falutin sampling literature
 * refers to this as a "box filter".  In general, the characteristics of a box
 * filter are not very good.  However, for the specific cases we normally use
 * (1:1 and 2:1 ratios), the box is equivalent to a "triangle filter", which is
 * not nearly so bad.  If you intend to use other sampling ratios, you'd be
 * well advised to improve this code.
 *
 * A simple input-smoothing capability is provided.  This is mainly intended
 * for cleaning up color-dithered GIF input files.  (If you find it inadequate,
 * we suggest using an external filtering program such as pnmconvol).  When
 * enabled, each input component C is replaced by a weighted sum of itself and
 * its eight neighbors.  C's weight is 1-8*SF, and each neighbor's weight is
 * SF, where SF = (smoothing_factor / 1024).
 * Currently, smoothing is only supported for 2h2v sampling factors.
 */

import 'dart:typed_data';

import 'jpeglib.dart';
import 'jmorecfg.dart';
import 'jerror.dart';
import 'jutils.dart';

// ============================================================
// Private subobject
// ============================================================

/// Pointer to routine to downsample a single component
typedef Downsample1Ptr =
    void Function(
      JpegCompress cinfo,
      JpegComponentInfo compptr,
      JSampArray inputData,
      JSampArray outputData,
    );

/// Private downsampler state (mirrors my_downsampler)
class _MyDownsampler extends JpegDownsampler {
  /// Downsampling method pointers, one per component
  List<Downsample1Ptr?> methods = List<Downsample1Ptr?>.filled(
    maxComponents,
    null,
  );

  /// True for methods that use context rows (the smooth downsamplers).
  /// Those methods expect the row above the group at inputData[0] (the C
  /// code reads input_data[-1] instead), so sepDownsample hands them a view
  /// that starts one row earlier.
  List<bool> methodNeedsContext = List<bool>.filled(maxComponents, false);
}

/// Convenience accessor
_MyDownsampler _getDownsampler(JpegCompress cinfo) =>
    cinfo.downsample as _MyDownsampler;

// ============================================================
// start_pass
// ============================================================

/// Initialize for a downsampling pass.
void startPassDownsample(JpegCompress cinfo) {
  // no work for now
}

// ============================================================
// expand_right_edge
// ============================================================

/// Expand a component horizontally from width input_cols to width output_cols,
/// by duplicating the rightmost samples.
void expandRightEdge(
  JSampArray imageData,
  int numRows,
  int inputCols,
  int outputCols,
) {
  final int numCols = outputCols - inputCols;
  if (numCols > 0) {
    for (int row = 0; row < numRows; row++) {
      final JSampRow ptr = imageData[row];
      final int pixval = ptr[inputCols - 1];
      for (int count = 0; count < numCols; count++) {
        ptr[inputCols + count] = pixval;
      }
    }
  }
}

// ============================================================
// sep_downsample
// ============================================================

/// Do downsampling for a whole row group (all components).
///
/// In this version we simply downsample each component independently.
void sepDownsample(
  JpegCompress cinfo,
  JSampImage inputBuf,
  int inRowIndex,
  JSampImage outputBuf,
  int outRowGroupIndex,
) {
  final _MyDownsampler downsample = _getDownsampler(cinfo);

  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final JpegComponentInfo compptr = cinfo.compInfo[ci];
    // Smooth methods expect the context row above at index 0 (C reads
    // input_data[-1]); plain methods expect the first group row at index 0.
    final int start = downsample.methodNeedsContext[ci]
        ? inRowIndex - 1
        : inRowIndex;
    final JSampArray inPtr = inputBuf[ci].sublist(start);
    final JSampArray outPtr = outputBuf[ci].sublist(
      outRowGroupIndex * compptr.vSampFactor,
    );
    downsample.methods[ci]!(cinfo, compptr, inPtr, outPtr);
  }
}

// ============================================================
// int_downsample (arbitrary integral ratios)
// ============================================================

/// Downsample components from a single plane.
/// One row group is processed per call.
/// This version handles arbitrary integral sampling ratios, without smoothing.
/// Note that this version is not actually used for customary sampling ratios.
void intDownsample(
  JpegCompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  JSampArray outputData,
) {
  final int dataUnit = (cinfo.master != null && cinfo.master!.lossless)
      ? 1
      : dctSize;
  final int outputCols = compptr.widthInBlocks * dataUnit;
  final int hExpand = cinfo.maxHSampFactor ~/ compptr.hSampFactor;
  final int vExpand = cinfo.maxVSampFactor ~/ compptr.vSampFactor;
  final int numpix = hExpand * vExpand;
  final int numpix2 = numpix ~/ 2;

  // Expand input data enough to let all the output samples be generated
  // by the standard loop.  Special-casing padded output would be more
  // efficient.
  expandRightEdge(
    inputData,
    cinfo.maxVSampFactor,
    cinfo.imageWidth,
    outputCols * hExpand,
  );

  int inrow = 0;
  for (int outrow = 0; outrow < compptr.vSampFactor; outrow++) {
    final JSampRow outptr = outputData[outrow];
    int outcol = 0;
    int outcolH = 0;
    while (outcol < outputCols) {
      int outvalue = 0;
      for (int v = 0; v < vExpand; v++) {
        final JSampRow inptr = inputData[inrow + v];
        int ip = outcolH;
        for (int h = 0; h < hExpand; h++) {
          outvalue += inptr[ip++];
        }
      }
      outptr[outcol] = ((outvalue + numpix2) ~/ numpix);
      outcol++;
      outcolH += hExpand;
    }
    inrow += vExpand;
  }
}

// ============================================================
// fullsize_downsample
// ============================================================

/// Downsample components from a single plane.
/// This version handles the special case of a full-size component,
/// without smoothing.
void fullsizeDownsample(
  JpegCompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  JSampArray outputData,
) {
  final int dataUnit = (cinfo.master != null && cinfo.master!.lossless)
      ? 1
      : dctSize;

  // Copy the data
  jcopySampleRows(
    inputData,
    0,
    outputData,
    0,
    cinfo.maxVSampFactor,
    cinfo.imageWidth,
  );
  // Edge-expand
  expandRightEdge(
    outputData,
    cinfo.maxVSampFactor,
    cinfo.imageWidth,
    compptr.widthInBlocks * dataUnit,
  );
}

// ============================================================
// h2v1_downsample
// ============================================================

/// Downsample components from a single plane.
/// This version handles the common case of 2:1 horizontal and 1:1 vertical,
/// without smoothing.
///
/// A note about the "bias" calculations: when rounding fractional values to
/// integer, we do not want to always round 0.5 up to the next integer.
/// If we did that, we'd introduce a noticeable bias towards larger values.
/// Instead, this code is arranged so that 0.5 will be rounded up or down at
/// alternate pixel locations (a simple ordered dither pattern).
void h2v1Downsample(
  JpegCompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  JSampArray outputData,
) {
  final int dataUnit = (cinfo.master != null && cinfo.master!.lossless)
      ? 1
      : dctSize;
  final int outputCols = compptr.widthInBlocks * dataUnit;

  // Expand input data enough to let all the output samples be generated
  // by the standard loop.  Special-casing padded output would be more
  // efficient.
  expandRightEdge(
    inputData,
    cinfo.maxVSampFactor,
    cinfo.imageWidth,
    outputCols * 2,
  );

  for (int outrow = 0; outrow < compptr.vSampFactor; outrow++) {
    final Uint16List outptr = outputData[outrow] as Uint16List;
    final Uint16List inptr = inputData[outrow] as Uint16List;
    int bias = 0; // bias = 0,1,0,1,... for successive samples
    int ip = 0;
    for (int outcol = 0; outcol < outputCols; outcol++) {
      outptr[outcol] = (inptr[ip] + inptr[ip + 1] + bias) >> 1;
      bias ^= 1; // 0=>1, 1=>0
      ip += 2;
    }
  }
}

// ============================================================
// h2v2_downsample
// ============================================================

/// Downsample components from a single plane.
/// This version handles the standard case of 2:1 horizontal and 2:1 vertical,
/// without smoothing.
void h2v2Downsample(
  JpegCompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  JSampArray outputData,
) {
  final int dataUnit = (cinfo.master != null && cinfo.master!.lossless)
      ? 1
      : dctSize;
  final int outputCols = compptr.widthInBlocks * dataUnit;

  // Expand input data enough to let all the output samples be generated
  // by the standard loop.  Special-casing padded output would be more
  // efficient.
  expandRightEdge(
    inputData,
    cinfo.maxVSampFactor,
    cinfo.imageWidth,
    outputCols * 2,
  );

  int inrow = 0;
  for (int outrow = 0; outrow < compptr.vSampFactor; outrow++) {
    final Uint16List outptr = outputData[outrow] as Uint16List;
    final Uint16List inptr0 = inputData[inrow] as Uint16List;
    final Uint16List inptr1 = inputData[inrow + 1] as Uint16List;
    int bias = 1; // bias = 1,2,1,2,... for successive samples
    int ip0 = 0;
    int ip1 = 0;
    for (int outcol = 0; outcol < outputCols; outcol++) {
      outptr[outcol] =
          (inptr0[ip0] +
              inptr0[ip0 + 1] +
              inptr1[ip1] +
              inptr1[ip1 + 1] +
              bias) >>
          2;
      bias ^= 3; // 1=>2, 2=>1
      ip0 += 2;
      ip1 += 2;
    }
    inrow += 2;
  }
}

// ============================================================
// h2v2_smooth_downsample (with input smoothing)
// ============================================================

/// Downsample components from a single plane.
/// This version handles the standard case of 2:1 horizontal and 2:1 vertical,
/// with smoothing.  One row of context is required.
///
/// NOTE: When [JpegDownsampler.needContextRows] is true, the caller (prep
/// controller) must provide inputData with one extra row above (at index 0)
/// and one extra row below. The first real data row is at index 1. This
/// mirrors the C convention where `input_data[-1]` accesses the context row
/// above.
void h2v2SmoothDownsample(
  JpegCompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  JSampArray outputData,
) {
  final int dataUnit = (cinfo.master != null && cinfo.master!.lossless)
      ? 1
      : dctSize;
  final int outputCols = compptr.widthInBlocks * dataUnit;

  // In the C code: expand_right_edge(input_data - 1, max_v_samp_factor + 2, ...)
  // Since inputData[0] is the context row above, we expand all
  // max_v_samp_factor + 2 rows starting from index 0.
  expandRightEdge(
    inputData,
    cinfo.maxVSampFactor + 2,
    cinfo.imageWidth,
    outputCols * 2,
  );

  // We don't bother to form the individual "smoothed" input component values;
  // we can directly compute the output which is the average of the four
  // smoothed values.  Each of the four member components contributes a
  // fraction (1-8*SF) to its own smoothed image and a fraction SF to each of
  // the three other smoothed components, therefore a total fraction (1-5*SF)/4
  // to the final output.  The four corner-adjacent neighbor components
  // contribute a fraction SF to just one smoothed component, or SF/4 to the
  // final output; while the eight edge-adjacent neighbors contribute SF to
  // each of two smoothed components, or SF/2 overall.  In order to use integer
  // arithmetic, these factors are scaled by 2^16 = 65536.  Also recall that
  // SF = smoothing_factor / 1024.

  final int memberscale =
      16384 - cinfo.smoothingFactor * 80; // scaled (1-5*SF)/4
  final int neighscale = cinfo.smoothingFactor * 16; // scaled SF/4

  // inputData[0] is the context row above; real data starts at index 1.
  // This mirrors C's input_data[-1] being at index 0.
  int inrow = 1;
  for (int outrow = 0; outrow < compptr.vSampFactor; outrow++) {
    final JSampRow outptr = outputData[outrow];
    final JSampRow inptr0 = inputData[inrow];
    final JSampRow inptr1 = inputData[inrow + 1];
    final JSampRow abovePtr = inputData[inrow - 1];
    final JSampRow belowPtr = inputData[inrow + 2];

    // Special case for first column: pretend column -1 is same as column 0
    int membersum = inptr0[0] + inptr0[1] + inptr1[0] + inptr1[1];
    int neighsum =
        abovePtr[0] +
        abovePtr[1] +
        belowPtr[0] +
        belowPtr[1] +
        inptr0[0] +
        inptr0[2] +
        inptr1[0] +
        inptr1[2];
    neighsum += neighsum;
    neighsum += abovePtr[0] + abovePtr[2] + belowPtr[0] + belowPtr[2];
    membersum = membersum * memberscale + neighsum * neighscale;
    int op = 0;
    outptr[op++] = ((membersum + 32768) >> 16);
    int ip0 = 2;
    int ip1 = 2;
    int iap = 2;
    int ibp = 2;

    for (int colctr = outputCols - 2; colctr > 0; colctr--) {
      // sum of components directly mapped to this output element
      membersum = inptr0[ip0] + inptr0[ip0 + 1] + inptr1[ip1] + inptr1[ip1 + 1];
      // sum of edge-neighbor components
      neighsum =
          abovePtr[iap] +
          abovePtr[iap + 1] +
          belowPtr[ibp] +
          belowPtr[ibp + 1] +
          inptr0[ip0 - 1] +
          inptr0[ip0 + 2] +
          inptr1[ip1 - 1] +
          inptr1[ip1 + 2];
      // The edge-neighbors count twice as much as corner-neighbors
      neighsum += neighsum;
      // Add in the corner-neighbors
      neighsum +=
          abovePtr[iap - 1] +
          abovePtr[iap + 2] +
          belowPtr[ibp - 1] +
          belowPtr[ibp + 2];
      // form final output scaled up by 2^16
      membersum = membersum * memberscale + neighsum * neighscale;
      // round, descale and output it
      outptr[op++] = ((membersum + 32768) >> 16);
      ip0 += 2;
      ip1 += 2;
      iap += 2;
      ibp += 2;
    }

    // Special case for last column
    membersum = inptr0[ip0] + inptr0[ip0 + 1] + inptr1[ip1] + inptr1[ip1 + 1];
    neighsum =
        abovePtr[iap] +
        abovePtr[iap + 1] +
        belowPtr[ibp] +
        belowPtr[ibp + 1] +
        inptr0[ip0 - 1] +
        inptr0[ip0 + 1] +
        inptr1[ip1 - 1] +
        inptr1[ip1 + 1];
    neighsum += neighsum;
    neighsum +=
        abovePtr[iap - 1] +
        abovePtr[iap + 1] +
        belowPtr[ibp - 1] +
        belowPtr[ibp + 1];
    membersum = membersum * memberscale + neighsum * neighscale;
    outptr[op] = ((membersum + 32768) >> 16);

    inrow += 2;
  }
}

// ============================================================
// fullsize_smooth_downsample (with input smoothing)
// ============================================================

/// Downsample components from a single plane.
/// This version handles the special case of a full-size component,
/// with smoothing.  One row of context is required.
///
/// NOTE: When [JpegDownsampler.needContextRows] is true, the caller (prep
/// controller) must provide inputData with one extra row above (at index 0)
/// and one extra row below. The first real data row is at index 1.
void fullsizeSmoothDownsample(
  JpegCompress cinfo,
  JpegComponentInfo compptr,
  JSampArray inputData,
  JSampArray outputData,
) {
  final int dataUnit = (cinfo.master != null && cinfo.master!.lossless)
      ? 1
      : dctSize;
  final int outputCols = compptr.widthInBlocks * dataUnit;

  // In the C code: expand_right_edge(input_data - 1, max_v_samp_factor + 2, ...)
  // Since inputData[0] is the context row above, we expand all
  // max_v_samp_factor + 2 rows starting from index 0.
  expandRightEdge(
    inputData,
    cinfo.maxVSampFactor + 2,
    cinfo.imageWidth,
    outputCols,
  );

  // Each of the eight neighbor components contributes a fraction SF to the
  // smoothed component, while the main component contributes (1-8*SF).  In
  // order to use integer arithmetic, these factors are multiplied by
  // 2^16 = 65536.  Also recall that SF = smoothing_factor / 1024.

  final int memberscale = 65536 - cinfo.smoothingFactor * 512; // scaled 1-8*SF
  final int neighscale = cinfo.smoothingFactor * 64; // scaled SF

  // inputData[0] is the context row above; real data starts at index 1.
  for (int outrow = 0; outrow < compptr.vSampFactor; outrow++) {
    final int dataRow = outrow + 1; // offset by context row
    final JSampRow outptr = outputData[outrow];
    final JSampRow inptr = inputData[dataRow];
    final JSampRow abovePtr = inputData[dataRow - 1];
    final JSampRow belowPtr = inputData[dataRow + 1];

    // Special case for first column
    int colsum = abovePtr[0] + belowPtr[0] + inptr[0];
    int membersum = inptr[0];
    int nextcolsum = abovePtr[1] + belowPtr[1] + inptr[1];
    int neighsum = colsum + (colsum - membersum) + nextcolsum;
    membersum = membersum * memberscale + neighsum * neighscale;
    outptr[0] = ((membersum + 32768) >> 16);
    int lastcolsum = colsum;
    colsum = nextcolsum;

    // Columns are processed in ascending order; colctr is only a countdown
    // (the C code advances pointers while colctr counts down).
    int col = 1;
    for (int colctr = outputCols - 2; colctr > 0; colctr--) {
      membersum = inptr[col];
      nextcolsum = abovePtr[col + 1] + belowPtr[col + 1] + inptr[col + 1];
      neighsum = lastcolsum + (colsum - membersum) + nextcolsum;
      membersum = membersum * memberscale + neighsum * neighscale;
      outptr[col] = ((membersum + 32768) >> 16);
      lastcolsum = colsum;
      colsum = nextcolsum;
      col++;
    }

    // Special case for last column
    final int lastIdx = outputCols - 1;
    membersum = inptr[lastIdx];
    neighsum = lastcolsum + (colsum - membersum) + colsum;
    membersum = membersum * memberscale + neighsum * neighscale;
    outptr[lastIdx] = ((membersum + 32768) >> 16);
  }
}

// ============================================================
// Module initialization routine for downsampling
// ============================================================

/// Initialize the downsampler for a compression run.
/// Mirrors _jinit_downsampler() in jcsample.c.
void jinitDownsampler(JpegCompress cinfo) {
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

  final _MyDownsampler downsample = _MyDownsampler();
  cinfo.downsample = downsample;
  downsample.startPass = startPassDownsample;
  downsample.downsample = sepDownsample;
  downsample.needContextRows = false;

  if (cinfo.ccir601Sampling) {
    errexit(cinfo, JMessageCode.jerrCcir601Notimpl);
  }

  bool smoothok = true;

  // Verify we can handle the sampling factors, and set up method pointers
  for (int ci = 0; ci < cinfo.numComponents; ci++) {
    final JpegComponentInfo compptr = cinfo.compInfo[ci];

    if (compptr.hSampFactor == cinfo.maxHSampFactor &&
        compptr.vSampFactor == cinfo.maxVSampFactor) {
      if (cinfo.smoothingFactor != 0 && inputSmoothingSupported) {
        downsample.methods[ci] = fullsizeSmoothDownsample;
        downsample.methodNeedsContext[ci] = true;
        downsample.needContextRows = true;
      } else {
        downsample.methods[ci] = fullsizeDownsample;
      }
    } else if (compptr.hSampFactor * 2 == cinfo.maxHSampFactor &&
        compptr.vSampFactor == cinfo.maxVSampFactor) {
      smoothok = false;
      downsample.methods[ci] = h2v1Downsample;
    } else if (compptr.hSampFactor * 2 == cinfo.maxHSampFactor &&
        compptr.vSampFactor * 2 == cinfo.maxVSampFactor) {
      if (cinfo.smoothingFactor != 0 && inputSmoothingSupported) {
        downsample.methods[ci] = h2v2SmoothDownsample;
        downsample.methodNeedsContext[ci] = true;
        downsample.needContextRows = true;
      } else {
        downsample.methods[ci] = h2v2Downsample;
      }
    } else if ((cinfo.maxHSampFactor % compptr.hSampFactor) == 0 &&
        (cinfo.maxVSampFactor % compptr.vSampFactor) == 0) {
      smoothok = false;
      downsample.methods[ci] = intDownsample;
    } else {
      errexit(cinfo, JMessageCode.jerrFractSampleNotimpl);
    }
  }

  if (cinfo.smoothingFactor != 0 && !smoothok && inputSmoothingSupported) {
    tracems(cinfo, 0, JMessageCode.jtrcSmoothNotimpl);
  }
}
