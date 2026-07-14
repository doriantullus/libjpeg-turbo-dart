/*
 * jquant2.dart
 *
 * This file was part of the Independent JPEG Group's software:
 * Copyright (C) 1991-1996, Thomas G. Lane.
 * libjpeg-turbo Modifications:
 * Copyright (C) 2009, 2014-2015, 2020, 2022-2023, D. R. Commander.
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg
 * file.
 *
 * This file contains 2-pass color quantization (color mapping) routines.
 * These routines provide selection of a custom color map for an image,
 * followed by mapping of the image to that color map, with optional
 * Floyd-Steinberg dithering.
 * It is also possible to use just the second pass to map to an arbitrary
 * externally-given color map.
 *
 * Note: ordered dithering is not supported, since there isn't any fast
 * way to compute intercolor distances; it's unclear that ordered dither's
 * fundamental assumptions even hold with an irregularly spaced color map.
 */

import 'jpeglib.dart' hide JpegErrorMgr;
import 'jmorecfg.dart';
import 'jerror.dart';

// ============================================================
// Scale factors for RGB distances
// ============================================================

const int _rScale = 2; // scale R distances by this much
const int _gScale = 3; // scale G distances by this much
const int _bScale = 1; // and B by this much

int _c0Scale(JpegDecompress cinfo) =>
    (rgbRedOffset[cinfo.outColorSpace.index] == 0) ? _rScale : _bScale;
int _c1Scale(JpegDecompress cinfo) => _gScale;
int _c2Scale(JpegDecompress cinfo) =>
    (rgbBlueOffset[cinfo.outColorSpace.index] == 2) ? _bScale : _rScale;

// ============================================================
// Histogram constants
// ============================================================

/// maximum size of colormap (C MAXNUMCOLORS = _MAXJSAMPLE + 1:
/// 256 at 8-bit precision, 4096 at 12-bit precision)
int _maxNumColors(JpegDecompress cinfo) => cinfo.maxSample + 1;

/// bits of precision in R/B histogram
const int _histC0Bits = 5;

/// bits of precision in G histogram
const int _histC1Bits = 6;

/// bits of precision in B/R histogram
const int _histC2Bits = 5;

/// Number of elements along histogram axes
const int _histC0Elems = 1 << _histC0Bits;
const int _histC1Elems = 1 << _histC1Bits;
const int _histC2Elems = 1 << _histC2Bits;

/// Amounts to shift an input value to get a histogram index
/// (C: C0_SHIFT = BITS_IN_JSAMPLE - HIST_C0_BITS, etc. — the histogram
/// dimensions stay 32x64x32 at every precision; only the shifts grow:
/// 3/2/3 at 8-bit, 7/6/7 at 12-bit).
int _c0Shift(JpegDecompress cinfo) => cinfo.dataPrecision - _histC0Bits;
int _c1Shift(JpegDecompress cinfo) => cinfo.dataPrecision - _histC1Bits;
int _c2Shift(JpegDecompress cinfo) => cinfo.dataPrecision - _histC2Bits;

// ============================================================
// Private quantizer state
// ============================================================

/// 2-pass color quantizer state (mirrors my_cquantizer)
class _MyCQuantizer extends JpegColorQuantizer {
  // Space for the eventually created colormap is stashed here
  JSampArray? svColormap; // colormap allocated at init time
  int desired = 0; // desired # of colors = size of colormap

  // Variables for accumulating image statistics
  // histogram[c0][c1][c2] - 3-D histogram
  List<List<List<int>>>? histogram;

  bool needsZeroed = false; // TRUE if next pass must zero histogram

  // Variables for Floyd-Steinberg dithering
  List<int>? fserrors; // accumulated errors (3 per column)
  bool onOddRow = false; // flag to remember which row we are on
  List<int>? errorLimiter; // table for clamping the applied error
}

// ============================================================
// Box structure for color selection
// ============================================================

class _Box {
  // The bounds of the box (inclusive); expressed as histogram indexes
  int c0min = 0, c0max = 0;
  int c1min = 0, c1max = 0;
  int c2min = 0, c2max = 0;
  // The volume (actually 2-norm) of the box
  int volume = 0;
  // The number of nonzero histogram cells within this box
  int colorcount = 0;
}

// ============================================================
// Prescan: update the histogram
// ============================================================

void _prescanQuantize(
  JpegDecompress cinfo,
  JSampArray inputBuf,
  JSampArray outputBuf,
  int numRows,
) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;
  final histogram = cquantize.histogram!;
  int row;
  int col;
  int width = cinfo.outputWidth;
  final int c0shift = _c0Shift(cinfo);
  final int c1shift = _c1Shift(cinfo);
  final int c2shift = _c2Shift(cinfo);

  for (row = 0; row < numRows; row++) {
    final ptr = inputBuf[row];
    int ptrIdx = 0;
    for (col = width; col > 0; col--) {
      // get pixel value and index into the histogram
      final c0 = ptr[ptrIdx] >> c0shift;
      final c1 = ptr[ptrIdx + 1] >> c1shift;
      final c2 = ptr[ptrIdx + 2] >> c2shift;
      // Increment, saturating at 65535: C's histcell is UINT16 and the
      // `if (++*histp <= 0) (*histp)--` wrap-guard caps it there.  Dart
      // ints don't wrap, so cap explicitly — median-cut statistics must
      // match C on images with > 65535 pixels per histogram cell.
      final val = histogram[c0][c1][c2];
      if (val < 65535) {
        histogram[c0][c1][c2] = val + 1;
      }
      ptrIdx += 3;
    }
  }
}

// ============================================================
// Color selection routines
// ============================================================

/// Find the splittable box with the largest color population.
/// Returns null if no splittable boxes remain.
_Box? _findBiggestColorPop(List<_Box> boxlist, int numboxes) {
  _Box? which;
  int maxc = 0;

  for (int i = 0; i < numboxes; i++) {
    if (boxlist[i].colorcount > maxc && boxlist[i].volume > 0) {
      which = boxlist[i];
      maxc = boxlist[i].colorcount;
    }
  }
  return which;
}

/// Find the splittable box with the largest (scaled) volume.
/// Returns null if no splittable boxes remain.
_Box? _findBiggestVolume(List<_Box> boxlist, int numboxes) {
  _Box? which;
  int maxv = 0;

  for (int i = 0; i < numboxes; i++) {
    if (boxlist[i].volume > maxv) {
      which = boxlist[i];
      maxv = boxlist[i].volume;
    }
  }
  return which;
}

/// Shrink the min/max bounds of a box to enclose only nonzero elements,
/// and recompute its volume and population.
void _updateBox(JpegDecompress cinfo, _Box boxp) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;
  final histogram = cquantize.histogram!;
  int c0, c1, c2;
  int c0min, c0max, c1min, c1max, c2min, c2max;
  int dist0, dist1, dist2;
  int ccount;

  c0min = boxp.c0min;
  c0max = boxp.c0max;
  c1min = boxp.c1min;
  c1max = boxp.c1max;
  c2min = boxp.c2min;
  c2max = boxp.c2max;

  // Shrink c0min
  if (c0max > c0min) {
    outer0:
    for (c0 = c0min; c0 <= c0max; c0++) {
      for (c1 = c1min; c1 <= c1max; c1++) {
        for (c2 = c2min; c2 <= c2max; c2++) {
          if (histogram[c0][c1][c2] != 0) {
            boxp.c0min = c0min = c0;
            break outer0;
          }
        }
      }
    }
  }
  // Shrink c0max
  if (c0max > c0min) {
    outer1:
    for (c0 = c0max; c0 >= c0min; c0--) {
      for (c1 = c1min; c1 <= c1max; c1++) {
        for (c2 = c2min; c2 <= c2max; c2++) {
          if (histogram[c0][c1][c2] != 0) {
            boxp.c0max = c0max = c0;
            break outer1;
          }
        }
      }
    }
  }
  // Shrink c1min
  if (c1max > c1min) {
    outer2:
    for (c1 = c1min; c1 <= c1max; c1++) {
      for (c0 = c0min; c0 <= c0max; c0++) {
        for (c2 = c2min; c2 <= c2max; c2++) {
          if (histogram[c0][c1][c2] != 0) {
            boxp.c1min = c1min = c1;
            break outer2;
          }
        }
      }
    }
  }
  // Shrink c1max
  if (c1max > c1min) {
    outer3:
    for (c1 = c1max; c1 >= c1min; c1--) {
      for (c0 = c0min; c0 <= c0max; c0++) {
        for (c2 = c2min; c2 <= c2max; c2++) {
          if (histogram[c0][c1][c2] != 0) {
            boxp.c1max = c1max = c1;
            break outer3;
          }
        }
      }
    }
  }
  // Shrink c2min
  if (c2max > c2min) {
    outer4:
    for (c2 = c2min; c2 <= c2max; c2++) {
      for (c0 = c0min; c0 <= c0max; c0++) {
        for (c1 = c1min; c1 <= c1max; c1++) {
          if (histogram[c0][c1][c2] != 0) {
            boxp.c2min = c2min = c2;
            break outer4;
          }
        }
      }
    }
  }
  // Shrink c2max
  if (c2max > c2min) {
    outer5:
    for (c2 = c2max; c2 >= c2min; c2--) {
      for (c0 = c0min; c0 <= c0max; c0++) {
        for (c1 = c1min; c1 <= c1max; c1++) {
          if (histogram[c0][c1][c2] != 0) {
            boxp.c2max = c2max = c2;
            break outer5;
          }
        }
      }
    }
  }

  // Update box volume.
  // We use 2-norm rather than real volume here; this biases the method
  // against making long narrow boxes, and it has the side benefit that
  // a box is splittable iff norm > 0.
  dist0 = ((c0max - c0min) << _c0Shift(cinfo)) * _c0Scale(cinfo);
  dist1 = ((c1max - c1min) << _c1Shift(cinfo)) * _c1Scale(cinfo);
  dist2 = ((c2max - c2min) << _c2Shift(cinfo)) * _c2Scale(cinfo);
  boxp.volume = dist0 * dist0 + dist1 * dist1 + dist2 * dist2;

  // Now scan remaining volume of box and compute population
  ccount = 0;
  for (c0 = c0min; c0 <= c0max; c0++) {
    for (c1 = c1min; c1 <= c1max; c1++) {
      for (c2 = c2min; c2 <= c2max; c2++) {
        if (histogram[c0][c1][c2] != 0) {
          ccount++;
        }
      }
    }
  }
  boxp.colorcount = ccount;
}

/// Repeatedly select and split the largest box until we have enough boxes.
int _medianCut(
  JpegDecompress cinfo,
  List<_Box> boxlist,
  int numboxes,
  int desiredColors,
) {
  int n, lb;
  int c0, c1, c2, cmax;

  while (numboxes < desiredColors) {
    // Select box to split.
    // Current algorithm: by population for first half, then by volume.
    _Box? b1;
    if (numboxes * 2 <= desiredColors) {
      b1 = _findBiggestColorPop(boxlist, numboxes);
    } else {
      b1 = _findBiggestVolume(boxlist, numboxes);
    }
    if (b1 == null) {
      break; // no splittable boxes left!
    }
    _Box b2 = boxlist[numboxes]; // where new box will go
    // Copy the color bounds to the new box.
    b2.c0max = b1.c0max;
    b2.c1max = b1.c1max;
    b2.c2max = b1.c2max;
    b2.c0min = b1.c0min;
    b2.c1min = b1.c1min;
    b2.c2min = b1.c2min;
    // Choose which axis to split the box on.
    // Current algorithm: longest scaled axis.
    c0 = ((b1.c0max - b1.c0min) << _c0Shift(cinfo)) * _c0Scale(cinfo);
    c1 = ((b1.c1max - b1.c1min) << _c1Shift(cinfo)) * _c1Scale(cinfo);
    c2 = ((b1.c2max - b1.c2min) << _c2Shift(cinfo)) * _c2Scale(cinfo);
    // We want to break any ties in favor of green, then red, blue last.
    if (rgbRedOffset[cinfo.outColorSpace.index] == 0) {
      cmax = c1;
      n = 1;
      if (c0 > cmax) {
        cmax = c0;
        n = 0;
      }
      if (c2 > cmax) {
        n = 2;
      }
    } else {
      cmax = c1;
      n = 1;
      if (c2 > cmax) {
        cmax = c2;
        n = 2;
      }
      if (c0 > cmax) {
        n = 0;
      }
    }
    // Choose split point along selected axis, and update box bounds.
    // Current algorithm: split at halfway point.
    switch (n) {
      case 0:
        lb = (b1.c0max + b1.c0min) ~/ 2;
        b1.c0max = lb;
        b2.c0min = lb + 1;
        break;
      case 1:
        lb = (b1.c1max + b1.c1min) ~/ 2;
        b1.c1max = lb;
        b2.c1min = lb + 1;
        break;
      case 2:
        lb = (b1.c2max + b1.c2min) ~/ 2;
        b1.c2max = lb;
        b2.c2min = lb + 1;
        break;
    }
    // Update stats for boxes
    _updateBox(cinfo, b1);
    _updateBox(cinfo, b2);
    numboxes++;
  }
  return numboxes;
}

/// Compute representative color for a box, put it in colormap[icolor].
void _computeColor(JpegDecompress cinfo, _Box boxp, int icolor) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;
  final histogram = cquantize.histogram!;
  int c0, c1, c2;
  int c0min, c0max, c1min, c1max, c2min, c2max;
  int count;
  int total = 0;
  int c0total = 0;
  int c1total = 0;
  int c2total = 0;

  final int c0shift = _c0Shift(cinfo);
  final int c1shift = _c1Shift(cinfo);
  final int c2shift = _c2Shift(cinfo);

  c0min = boxp.c0min;
  c0max = boxp.c0max;
  c1min = boxp.c1min;
  c1max = boxp.c1max;
  c2min = boxp.c2min;
  c2max = boxp.c2max;

  for (c0 = c0min; c0 <= c0max; c0++) {
    for (c1 = c1min; c1 <= c1max; c1++) {
      for (c2 = c2min; c2 <= c2max; c2++) {
        count = histogram[c0][c1][c2];
        if (count != 0) {
          total += count;
          c0total += ((c0 << c0shift) + ((1 << c0shift) >> 1)) * count;
          c1total += ((c1 << c1shift) + ((1 << c1shift) >> 1)) * count;
          c2total += ((c2 << c2shift) + ((1 << c2shift) >> 1)) * count;
        }
      }
    }
  }

  cinfo.colormap![0][icolor] = (c0total + (total >> 1)) ~/ total;
  cinfo.colormap![1][icolor] = (c1total + (total >> 1)) ~/ total;
  cinfo.colormap![2][icolor] = (c2total + (total >> 1)) ~/ total;
}

/// Master routine for color selection
void _selectColors(JpegDecompress cinfo, int desiredColors) {
  late List<_Box> boxlist;
  int numboxes;
  int i;

  // Allocate workspace for box list
  boxlist = List<_Box>.generate(desiredColors, (_) => _Box());
  // Initialize one box containing whole space
  numboxes = 1;
  boxlist[0].c0min = 0;
  boxlist[0].c0max = cinfo.maxSample >> _c0Shift(cinfo);
  boxlist[0].c1min = 0;
  boxlist[0].c1max = cinfo.maxSample >> _c1Shift(cinfo);
  boxlist[0].c2min = 0;
  boxlist[0].c2max = cinfo.maxSample >> _c2Shift(cinfo);
  // Shrink it to actually-used volume and set its statistics
  _updateBox(cinfo, boxlist[0]);
  // Perform median-cut to produce final box list
  numboxes = _medianCut(cinfo, boxlist, numboxes, desiredColors);
  // Compute the representative color for each box, fill colormap
  for (i = 0; i < numboxes; i++) {
    _computeColor(cinfo, boxlist[i], i);
  }
  cinfo.actualNumberOfColors = numboxes;
  tracems1(cinfo, 1, JMessageCode.jtrcQuantSelected, numboxes);
}

// ============================================================
// Inverse colormap filling routines
// ============================================================

/// log2(histogram cells in update box) for each axis
const int _boxC0Log = _histC0Bits - 3;
const int _boxC1Log = _histC1Bits - 3;
const int _boxC2Log = _histC2Bits - 3;

const int _boxC0Elems = 1 << _boxC0Log;
const int _boxC1Elems = 1 << _boxC1Log;
const int _boxC2Elems = 1 << _boxC2Log;

int _boxC0Shift(JpegDecompress cinfo) => _c0Shift(cinfo) + _boxC0Log;
int _boxC1Shift(JpegDecompress cinfo) => _c1Shift(cinfo) + _boxC1Log;
int _boxC2Shift(JpegDecompress cinfo) => _c2Shift(cinfo) + _boxC2Log;

/// Nominal steps between cell centers ("x" in Thomas article)
// These are computed dynamically in the functions below since they
// depend on cinfo->out_color_space

int _stepC0Val(JpegDecompress cinfo) =>
    (1 << _c0Shift(cinfo)) * _c0Scale(cinfo);
int _stepC1Val(JpegDecompress cinfo) =>
    (1 << _c1Shift(cinfo)) * _c1Scale(cinfo);
int _stepC2Val(JpegDecompress cinfo) =>
    (1 << _c2Shift(cinfo)) * _c2Scale(cinfo);

/// Locate the colormap entries close enough to an update box to be candidates
/// for the nearest entry to some cell(s) in the update box.
int _findNearbyColors(
  JpegDecompress cinfo,
  int minc0,
  int minc1,
  int minc2,
  List<int> colorlist,
) {
  int numcolors = cinfo.actualNumberOfColors;
  int maxc0, maxc1, maxc2;
  int centerc0, centerc1, centerc2;
  int i, x, ncolors;
  int minmaxdist, minDist, maxDist, tdist;
  List<int> mindist = List<int>.filled(_maxNumColors(cinfo), 0);

  // Compute true coordinates of update box's upper corner and center.
  maxc0 = minc0 + ((1 << _boxC0Shift(cinfo)) - (1 << _c0Shift(cinfo)));
  centerc0 = (minc0 + maxc0) >> 1;
  maxc1 = minc1 + ((1 << _boxC1Shift(cinfo)) - (1 << _c1Shift(cinfo)));
  centerc1 = (minc1 + maxc1) >> 1;
  maxc2 = minc2 + ((1 << _boxC2Shift(cinfo)) - (1 << _c2Shift(cinfo)));
  centerc2 = (minc2 + maxc2) >> 1;

  int c0s = _c0Scale(cinfo);
  int c1s = _c1Scale(cinfo);
  int c2s = _c2Scale(cinfo);

  // For each color in colormap, find:
  //  1. its minimum squared-distance to any point in the update box
  //     (zero if color is within update box);
  //  2. its maximum squared-distance to any point in the update box.
  minmaxdist = 0x7FFFFFFF;

  for (i = 0; i < numcolors; i++) {
    // We compute the squared-c0-distance term, then add in the other two.
    x = cinfo.colormap![0][i];
    if (x < minc0) {
      tdist = (x - minc0) * c0s;
      minDist = tdist * tdist;
      tdist = (x - maxc0) * c0s;
      maxDist = tdist * tdist;
    } else if (x > maxc0) {
      tdist = (x - maxc0) * c0s;
      minDist = tdist * tdist;
      tdist = (x - minc0) * c0s;
      maxDist = tdist * tdist;
    } else {
      // within cell range so no contribution to min_dist
      minDist = 0;
      if (x <= centerc0) {
        tdist = (x - maxc0) * c0s;
        maxDist = tdist * tdist;
      } else {
        tdist = (x - minc0) * c0s;
        maxDist = tdist * tdist;
      }
    }

    x = cinfo.colormap![1][i];
    if (x < minc1) {
      tdist = (x - minc1) * c1s;
      minDist += tdist * tdist;
      tdist = (x - maxc1) * c1s;
      maxDist += tdist * tdist;
    } else if (x > maxc1) {
      tdist = (x - maxc1) * c1s;
      minDist += tdist * tdist;
      tdist = (x - minc1) * c1s;
      maxDist += tdist * tdist;
    } else {
      // within cell range so no contribution to min_dist
      if (x <= centerc1) {
        tdist = (x - maxc1) * c1s;
        maxDist += tdist * tdist;
      } else {
        tdist = (x - minc1) * c1s;
        maxDist += tdist * tdist;
      }
    }

    x = cinfo.colormap![2][i];
    if (x < minc2) {
      tdist = (x - minc2) * c2s;
      minDist += tdist * tdist;
      tdist = (x - maxc2) * c2s;
      maxDist += tdist * tdist;
    } else if (x > maxc2) {
      tdist = (x - maxc2) * c2s;
      minDist += tdist * tdist;
      tdist = (x - minc2) * c2s;
      maxDist += tdist * tdist;
    } else {
      // within cell range so no contribution to min_dist
      if (x <= centerc2) {
        tdist = (x - maxc2) * c2s;
        maxDist += tdist * tdist;
      } else {
        tdist = (x - minc2) * c2s;
        maxDist += tdist * tdist;
      }
    }

    mindist[i] = minDist; // save away the results
    if (maxDist < minmaxdist) {
      minmaxdist = maxDist;
    }
  }

  // Now we know that no cell in the update box is more than minmaxdist
  // away from some colormap entry.  Therefore, only colors that are
  // within minmaxdist of some part of the box need be considered.
  ncolors = 0;
  for (i = 0; i < numcolors; i++) {
    if (mindist[i] <= minmaxdist) {
      colorlist[ncolors++] = i;
    }
  }
  return ncolors;
}

/// Find the closest colormap entry for each cell in the update box,
/// given the list of candidate colors prepared by find_nearby_colors.
void _findBestColors(
  JpegDecompress cinfo,
  int minc0,
  int minc1,
  int minc2,
  int numcolors,
  List<int> colorlist,
  List<int> bestcolor,
) {
  int ic0, ic1, ic2;
  int i, icolor;
  int dist0, dist1; // initial distance values
  int dist2; // current distance in inner loop
  int xx0, xx1; // distance increments
  int xx2;
  int inc0, inc1, inc2; // initial values for increments
  int c0s = _c0Scale(cinfo);
  int c1s = _c1Scale(cinfo);
  int c2s = _c2Scale(cinfo);
  int stepC0 = _stepC0Val(cinfo);
  int stepC1 = _stepC1Val(cinfo);
  int stepC2 = _stepC2Val(cinfo);

  // This array holds the distance to the nearest-so-far color for each cell
  int boxTotal = _boxC0Elems * _boxC1Elems * _boxC2Elems;
  List<int> bestdist = List<int>.filled(boxTotal, 0);

  // Initialize best-distance for each cell of the update box
  for (i = 0; i < boxTotal; i++) {
    bestdist[i] = 0x7FFFFFFF;
  }

  for (i = 0; i < numcolors; i++) {
    icolor = colorlist[i];
    // Compute (square of) distance from minc0/c1/c2 to this color
    inc0 = (minc0 - cinfo.colormap![0][icolor]) * c0s;
    dist0 = inc0 * inc0;
    inc1 = (minc1 - cinfo.colormap![1][icolor]) * c1s;
    dist0 += inc1 * inc1;
    inc2 = (minc2 - cinfo.colormap![2][icolor]) * c2s;
    dist0 += inc2 * inc2;
    // Form the initial difference increments
    inc0 = inc0 * (2 * stepC0) + stepC0 * stepC0;
    inc1 = inc1 * (2 * stepC1) + stepC1 * stepC1;
    inc2 = inc2 * (2 * stepC2) + stepC2 * stepC2;
    // Now loop over all cells in box, updating distance per Thomas method
    int bp = 0;
    int cp = 0;
    xx0 = inc0;
    for (ic0 = _boxC0Elems - 1; ic0 >= 0; ic0--) {
      dist1 = dist0;
      xx1 = inc1;
      for (ic1 = _boxC1Elems - 1; ic1 >= 0; ic1--) {
        dist2 = dist1;
        xx2 = inc2;
        for (ic2 = _boxC2Elems - 1; ic2 >= 0; ic2--) {
          if (dist2 < bestdist[bp]) {
            bestdist[bp] = dist2;
            bestcolor[cp] = icolor;
          }
          dist2 += xx2;
          xx2 += 2 * stepC2 * stepC2;
          bp++;
          cp++;
        }
        dist1 += xx1;
        xx1 += 2 * stepC1 * stepC1;
      }
      dist0 += xx0;
      xx0 += 2 * stepC0 * stepC0;
    }
  }
}

/// Fill the inverse-colormap entries in the update box that contains
/// histogram cell c0/c1/c2.
void _fillInverseCmap(JpegDecompress cinfo, int c0, int c1, int c2) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;
  final histogram = cquantize.histogram!;
  int minc0, minc1, minc2;
  int ic0, ic1, ic2;
  int c0Base, c1Base, c2Base;
  // This array lists the candidate colormap indexes.
  List<int> colorlist = List<int>.filled(_maxNumColors(cinfo), 0);
  int numcolors;
  // This array holds the actually closest colormap index for each cell.
  int boxTotal = _boxC0Elems * _boxC1Elems * _boxC2Elems;
  List<int> bestcolor = List<int>.filled(boxTotal, 0);

  // Convert cell coordinates to update box ID
  c0 >>= _boxC0Log;
  c1 >>= _boxC1Log;
  c2 >>= _boxC2Log;

  // Compute true coordinates of update box's origin corner.
  minc0 = (c0 << _boxC0Shift(cinfo)) + ((1 << _c0Shift(cinfo)) >> 1);
  minc1 = (c1 << _boxC1Shift(cinfo)) + ((1 << _c1Shift(cinfo)) >> 1);
  minc2 = (c2 << _boxC2Shift(cinfo)) + ((1 << _c2Shift(cinfo)) >> 1);

  // Determine which colormap entries are close enough to be candidates
  numcolors = _findNearbyColors(cinfo, minc0, minc1, minc2, colorlist);

  // Determine the actually nearest colors.
  _findBestColors(cinfo, minc0, minc1, minc2, numcolors, colorlist, bestcolor);

  // Save the best color numbers (plus 1) in the main cache array
  c0Base = c0 << _boxC0Log; // convert ID back to base cell indexes
  c1Base = c1 << _boxC1Log;
  c2Base = c2 << _boxC2Log;
  int cp = 0;
  for (ic0 = 0; ic0 < _boxC0Elems; ic0++) {
    for (ic1 = 0; ic1 < _boxC1Elems; ic1++) {
      for (ic2 = 0; ic2 < _boxC2Elems; ic2++) {
        histogram[c0Base + ic0][c1Base + ic1][c2Base + ic2] =
            bestcolor[cp++] + 1;
      }
    }
  }
}

// ============================================================
// Pass 2: map pixels to colormapped representation
// ============================================================

/// This version performs no dithering
void _pass2NoDither(
  JpegDecompress cinfo,
  JSampArray inputBuf,
  JSampArray outputBuf,
  int numRows,
) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;
  final histogram = cquantize.histogram!;
  int row;
  int col;
  int width = cinfo.outputWidth;
  final int c0shift = _c0Shift(cinfo);
  final int c1shift = _c1Shift(cinfo);
  final int c2shift = _c2Shift(cinfo);

  for (row = 0; row < numRows; row++) {
    final inptr = inputBuf[row];
    final outptr = outputBuf[row];
    int inIdx = 0;
    int outIdx = 0;
    for (col = width; col > 0; col--) {
      // get pixel value and index into the cache
      int c0 = inptr[inIdx++] >> c0shift;
      int c1 = inptr[inIdx++] >> c1shift;
      int c2 = inptr[inIdx++] >> c2shift;
      int cachep = histogram[c0][c1][c2];
      // If we have not seen this color before, find nearest colormap entry
      // and update the cache
      if (cachep == 0) {
        _fillInverseCmap(cinfo, c0, c1, c2);
        cachep = histogram[c0][c1][c2];
      }
      // Now emit the colormap index for this cell
      outptr[outIdx++] = cachep - 1;
    }
  }
}

/// This version performs Floyd-Steinberg dithering
void _pass2FsDither(
  JpegDecompress cinfo,
  JSampArray inputBuf,
  JSampArray outputBuf,
  int numRows,
) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;
  final histogram = cquantize.histogram!;
  int cur0, cur1, cur2; // current error or pixel value
  int belowerr0, belowerr1, belowerr2; // error for pixel below cur
  int bpreverr0, bpreverr1, bpreverr2; // error for below/prev col
  int inIdx, outIdx;
  int dir; // +1 or -1 depending on direction
  int dir3; // 3*dir
  int row;
  int col;
  int width = cinfo.outputWidth;
  final rangeLimit = cinfo.sampleRangeLimit!;
  final int rangeLimitBase = cinfo.sampleRangeLimitBase;
  final int maxSample = cinfo.maxSample;
  final int c0shift = _c0Shift(cinfo);
  final int c1shift = _c1Shift(cinfo);
  final int c2shift = _c2Shift(cinfo);
  final errorLimit = cquantize.errorLimiter!;
  final colormap0 = cinfo.colormap![0];
  final colormap1 = cinfo.colormap![1];
  final colormap2 = cinfo.colormap![2];
  final fserrors = cquantize.fserrors!;

  for (row = 0; row < numRows; row++) {
    inIdx = 0;
    outIdx = 0;
    int errIdx;
    if (cquantize.onOddRow) {
      // work right to left in this row
      inIdx = (width - 1) * 3;
      outIdx = width - 1;
      dir = -1;
      dir3 = -3;
      errIdx = (width + 1) * 3; // => entry after last column
      cquantize.onOddRow = false;
    } else {
      // work left to right in this row
      dir = 1;
      dir3 = 3;
      errIdx = 0; // => entry before first real column
      cquantize.onOddRow = true;
    }
    // Preset error values: no error propagated to first pixel from left
    cur0 = cur1 = cur2 = 0;
    // and no error propagated to row below yet
    belowerr0 = belowerr1 = belowerr2 = 0;
    bpreverr0 = bpreverr1 = bpreverr2 = 0;

    for (col = width; col > 0; col--) {
      // curN holds the error propagated from the previous pixel on the
      // current line.  Add the error propagated from the previous line
      // to form the complete error correction term for this pixel, and
      // round the error term (which is expressed * 16) to an integer.
      cur0 = (cur0 + fserrors[errIdx + dir3 + 0] + 8) >> 4;
      cur1 = (cur1 + fserrors[errIdx + dir3 + 1] + 8) >> 4;
      cur2 = (cur2 + fserrors[errIdx + dir3 + 2] + 8) >> 4;
      // Limit the error using transfer function set by init_error_limit.
      // The table is indexed -maxSample..maxSample via a +maxSample
      // offset (C advances the table pointer instead).
      cur0 = errorLimit[cur0 + maxSample];
      cur1 = errorLimit[cur1 + maxSample];
      cur2 = errorLimit[cur2 + maxSample];
      // Form pixel value + error, and range-limit to 0..maxSample
      cur0 += inputBuf[row][inIdx + 0];
      cur1 += inputBuf[row][inIdx + 1];
      cur2 += inputBuf[row][inIdx + 2];
      cur0 = rangeLimit[cur0 + rangeLimitBase];
      cur1 = rangeLimit[cur1 + rangeLimitBase];
      cur2 = rangeLimit[cur2 + rangeLimitBase];
      // Index into the cache with adjusted pixel value
      int c0 = cur0 >> c0shift;
      int c1 = cur1 >> c1shift;
      int c2 = cur2 >> c2shift;
      int cachep = histogram[c0][c1][c2];
      // If we have not seen this color before, find nearest colormap entry
      if (cachep == 0) {
        _fillInverseCmap(cinfo, c0, c1, c2);
        cachep = histogram[c0][c1][c2];
      }
      // Now emit the colormap index for this cell
      int pixcode = cachep - 1;
      outputBuf[row][outIdx] = pixcode;
      // Compute representation error for this pixel
      cur0 -= colormap0[pixcode];
      cur1 -= colormap1[pixcode];
      cur2 -= colormap2[pixcode];
      // Compute error fractions to be propagated to adjacent pixels
      int bnexterr;
      bnexterr = cur0; // Process component 0
      fserrors[errIdx + 0] = bpreverr0 + cur0 * 3;
      bpreverr0 = belowerr0 + cur0 * 5;
      belowerr0 = bnexterr;
      cur0 *= 7;
      bnexterr = cur1; // Process component 1
      fserrors[errIdx + 1] = bpreverr1 + cur1 * 3;
      bpreverr1 = belowerr1 + cur1 * 5;
      belowerr1 = bnexterr;
      cur1 *= 7;
      bnexterr = cur2; // Process component 2
      fserrors[errIdx + 2] = bpreverr2 + cur2 * 3;
      bpreverr2 = belowerr2 + cur2 * 5;
      belowerr2 = bnexterr;
      cur2 *= 7;
      // Advance pixel pointers to next column
      inIdx += dir3;
      outIdx += dir;
      errIdx += dir3;
    }
    // Post-loop cleanup: unload the final error values
    fserrors[errIdx + 0] = bpreverr0;
    fserrors[errIdx + 1] = bpreverr1;
    fserrors[errIdx + 2] = bpreverr2;
  }
}

// ============================================================
// Initialize the error-limiting transfer function (lookup table)
// ============================================================

void _initErrorLimit(JpegDecompress cinfo) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;
  List<int> table;
  int in_, out;
  final int maxSample = cinfo.maxSample;

  // Allocate table, indexed -maxSample..+maxSample
  table = List<int>.filled(maxSample * 2 + 1, 0);
  cquantize.errorLimiter = table;

  int stepSize = (maxSample + 1) ~/ 16;
  int offset = maxSample; // so can index -maxSample..+maxSample

  // Map errors 1:1 up to +- maxSample/16
  out = 0;
  for (in_ = 0; in_ < stepSize; in_++, out++) {
    table[offset + in_] = out;
    table[offset - in_] = -out;
  }
  // Map errors 1:2 up to +- 3*maxSample/16
  for (; in_ < stepSize * 3; in_++, out += (in_ & 1) != 0 ? 0 : 1) {
    table[offset + in_] = out;
    table[offset - in_] = -out;
  }
  // Clamp the rest to final out value (which is (maxSample+1)/8)
  for (; in_ <= maxSample; in_++) {
    table[offset + in_] = out;
    table[offset - in_] = -out;
  }
}

// ============================================================
// Pass management
// ============================================================

/// Finish up at the end of pass 1 (prescan)
void _finishPass1(JpegDecompress cinfo) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;

  // Select the representative colors and fill in cinfo->colormap
  cinfo.colormap = cquantize.svColormap;
  _selectColors(cinfo, cquantize.desired);
  // Force next pass to zero the color index table
  cquantize.needsZeroed = true;
}

/// Finish up at the end of pass 2
void _finishPass2(JpegDecompress cinfo) {
  // no work
}

/// Initialize for each processing pass.
void _startPass2Quant(JpegDecompress cinfo, bool isPreScan) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;
  final histogram = cquantize.histogram!;

  // Only F-S dithering or no dithering is supported.
  // If user asks for ordered dither, give them F-S.
  if (cinfo.ditherMode != JDitherMode.none) {
    cinfo.ditherMode = JDitherMode.fs;
  }

  if (isPreScan) {
    // Set up method pointers
    cquantize.colorQuantize = _prescanQuantize;
    cquantize.finishPass = _finishPass1;
    cquantize.needsZeroed = true; // Always zero histogram
  } else {
    // Set up method pointers
    if (cinfo.ditherMode == JDitherMode.fs) {
      cquantize.colorQuantize = _pass2FsDither;
    } else {
      cquantize.colorQuantize = _pass2NoDither;
    }
    cquantize.finishPass = _finishPass2;

    // Make sure color count is acceptable
    int i = cinfo.actualNumberOfColors;
    if (i < 1) {
      errexit1(cinfo, JMessageCode.jerrQuantFewColors, 1);
    }
    if (i > _maxNumColors(cinfo)) {
      errexit1(cinfo, JMessageCode.jerrQuantManyColors, _maxNumColors(cinfo));
    }

    if (cinfo.ditherMode == JDitherMode.fs) {
      int arraysize = (cinfo.outputWidth + 2) * 3;
      // Allocate Floyd-Steinberg workspace if we didn't already.
      if (cquantize.fserrors == null) {
        cquantize.fserrors = List<int>.filled(arraysize, 0);
      }
      // Initialize the propagated errors to zero.
      for (int j = 0; j < cquantize.fserrors!.length; j++) {
        cquantize.fserrors![j] = 0;
      }
      // Make the error-limit table if we didn't already.
      if (cquantize.errorLimiter == null) {
        _initErrorLimit(cinfo);
      }
      cquantize.onOddRow = false;
    }
  }

  // Zero the histogram or inverse color map, if necessary
  if (cquantize.needsZeroed) {
    for (int i = 0; i < _histC0Elems; i++) {
      for (int j = 0; j < _histC1Elems; j++) {
        for (int k = 0; k < _histC2Elems; k++) {
          histogram[i][j][k] = 0;
        }
      }
    }
    cquantize.needsZeroed = false;
  }

  // Wire up the public method pointers
  cinfo.cquantize!.startPass = cquantize.startPass;
  cinfo.cquantize!.colorQuantize = cquantize.colorQuantize;
  cinfo.cquantize!.finishPass = cquantize.finishPass;
  cinfo.cquantize!.newColorMap = cquantize.newColorMap;
}

/// Switch to a new external colormap between output passes.
void _newColorMap2Quant(JpegDecompress cinfo) {
  final cquantize = cinfo.cquantize as _MyCQuantizer;
  // Reset the inverse color map
  cquantize.needsZeroed = true;
}

// ============================================================
// Module initialization routine for 2-pass color quantization
// ============================================================

/// Initialize the 2-pass color quantizer module.
void jinit2passQuantizer(JpegDecompress cinfo) {
  final cquantize = _MyCQuantizer();
  cinfo.cquantize = cquantize;
  cquantize.startPass = _startPass2Quant;
  cquantize.newColorMap = _newColorMap2Quant;
  cquantize.fserrors = null; // flag optional arrays not allocated
  cquantize.errorLimiter = null;

  // Make sure jdmaster didn't give me a case I can't handle
  if (cinfo.outColorComponents != 3 ||
      cinfo.outColorSpace == JColorSpace.rgb565) {
    errexit(cinfo, JMessageCode.jerrNotimpl);
  }
  if (cinfo.master!.lossless) {
    errexit(cinfo, JMessageCode.jerrNotimpl);
  }

  // Allocate the histogram/inverse colormap storage
  cquantize.histogram = List.generate(
    _histC0Elems,
    (_) =>
        List.generate(_histC1Elems, (_) => List<int>.filled(_histC2Elems, 0)),
  );
  cquantize.needsZeroed = true; // histogram is garbage now

  // Allocate storage for the completed colormap, if required.
  if (cinfo.enable2passQuant) {
    // Make sure color count is acceptable
    int desired = cinfo.desiredNumberOfColors;
    // Lower bound on # of colors ... somewhat arbitrary as long as > 0
    if (desired < 8) {
      errexit1(cinfo, JMessageCode.jerrQuantFewColors, 8);
    }
    // Make sure colormap indexes can be represented by JSAMPLEs
    if (desired > _maxNumColors(cinfo)) {
      errexit1(cinfo, JMessageCode.jerrQuantManyColors, _maxNumColors(cinfo));
    }
    cquantize.svColormap = List<JSampRow>.generate(
      3,
      (_) => List<int>.filled(desired, 0),
    );
    cquantize.desired = desired;
  } else {
    cquantize.svColormap = null;
  }

  // Only F-S dithering or no dithering is supported.
  // If user asks for ordered dither, give them F-S.
  if (cinfo.ditherMode != JDitherMode.none) {
    cinfo.ditherMode = JDitherMode.fs;
  }

  // Allocate Floyd-Steinberg workspace if necessary.
  if (cinfo.ditherMode == JDitherMode.fs) {
    cquantize.fserrors = List<int>.filled((cinfo.outputWidth + 2) * 3, 0);
    // Might as well create the error-limiting table too.
    _initErrorLimit(cinfo);
  }

  // Wire up the public method pointers
  cinfo.cquantize!.startPass = cquantize.startPass;
  cinfo.cquantize!.colorQuantize = cquantize.colorQuantize;
  cinfo.cquantize!.finishPass = cquantize.finishPass;
  cinfo.cquantize!.newColorMap = cquantize.newColorMap;
}
