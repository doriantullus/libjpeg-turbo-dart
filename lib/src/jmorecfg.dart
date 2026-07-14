/*
 * jmorecfg.dart
 *
 * Dart port of jmorecfg.h
 * Additional configuration options and basic type definitions.
 *
 * Copyright (C) 1991-1997 Thomas G. Lane
 * Modified 1997-2009 by Guido Vollbeding
 * Lossless JPEG Modifications: Copyright (C) 1999 Ken Murchison
 * libjpeg-turbo Modifications: Copyright (C) 2009-2026 D. R. Commander
 * Dart port:
 * Copyright (C) 2026, Fredrik Smedberg.
 * For conditions of distribution and use, see the accompanying README.ijg file.
 */

/// Maximum number of components (color channels) allowed in JPEG image.
const int maxComponents = 10;

// ============================================================
// Basic data types
// ============================================================

/// JSAMPLE: Representation of a single sample (pixel element value).
/// In Dart we use int. Range 0..255 for 8-bit precision.
typedef JSAMPLE = int;

/// Maximum value for an 8-bit sample
const int maxJsample = 255;

/// Center value for an 8-bit sample (used for level shifting)
const int centerJsample = 128;

/// J12SAMPLE: 12-bit precision sample. Range 0..4095.
typedef J12SAMPLE = int;

const int maxJ12sample = 4095;
const int centerJ12sample = 2048;

/// J16SAMPLE: 16-bit precision sample. Range 0..65535.
typedef J16SAMPLE = int;

const int maxJ16sample = 65535;
const int centerJ16sample = 32768;

/// JCOEF: Representation of a DCT frequency coefficient.
/// This should be a signed value of at least 16 bits.
typedef JCOEF = int;

/// JOCTET: Compressed datastream bytes. EXACTLY 8 bits.
typedef JOCTET = int;

/// UINT8: must hold values 0..255.
typedef UINT8 = int;

/// UINT16: must hold values 0..65535.
typedef UINT16 = int;

/// INT16: must hold values -32768..32767.
typedef INT16 = int;

/// INT32: must hold signed 32-bit values.
typedef INT32 = int;

/// JLONG: must hold signed 32-bit values (Dart int is 64-bit so fine).
typedef JLONG = int;

/// JDIMENSION: Datatype used for image dimensions.
/// JPEG standard supports images up to 64K*64K.
typedef JDIMENSION = int;

/// Maximum supported image dimension
const int jpegMaxDimension = 65500;

// ============================================================
// RGB color offsets (for colorspace extensions)
// ============================================================

const int rgbRed = 0;
const int rgbGreen = 1;
const int rgbBlue = 2;
const int rgbPixelSize = 3;

const int jpegNumcs = 17;

const int extRgbRed = 0;
const int extRgbGreen = 1;
const int extRgbBlue = 2;
const int extRgbPixelSize = 3;

const int extRgbxRed = 0;
const int extRgbxGreen = 1;
const int extRgbxBlue = 2;
const int extRgbxPixelSize = 4;

const int extBgrRed = 2;
const int extBgrGreen = 1;
const int extBgrBlue = 0;
const int extBgrPixelSize = 3;

const int extBgrxRed = 2;
const int extBgrxGreen = 1;
const int extBgrxBlue = 0;
const int extBgrxPixelSize = 4;

const int extXbgrRed = 3;
const int extXbgrGreen = 2;
const int extXbgrBlue = 1;
const int extXbgrPixelSize = 4;

const int extXrgbRed = 1;
const int extXrgbGreen = 2;
const int extXrgbBlue = 3;
const int extXrgbPixelSize = 4;

/// RGB offset tables for colorspace lookups
const List<int> rgbRedOffset = [
  -1,
  -1,
  rgbRed,
  -1,
  -1,
  -1,
  extRgbRed,
  extRgbxRed,
  extBgrRed,
  extBgrxRed,
  extXbgrRed,
  extXrgbRed,
  extRgbxRed,
  extBgrxRed,
  extXbgrRed,
  extXrgbRed,
  -1,
];

const List<int> rgbGreenOffset = [
  -1,
  -1,
  rgbGreen,
  -1,
  -1,
  -1,
  extRgbGreen,
  extRgbxGreen,
  extBgrGreen,
  extBgrxGreen,
  extXbgrGreen,
  extXrgbGreen,
  extRgbxGreen,
  extBgrxGreen,
  extXbgrGreen,
  extXrgbGreen,
  -1,
];

const List<int> rgbBlueOffset = [
  -1,
  -1,
  rgbBlue,
  -1,
  -1,
  -1,
  extRgbBlue,
  extRgbxBlue,
  extBgrBlue,
  extBgrxBlue,
  extXbgrBlue,
  extXrgbBlue,
  extRgbxBlue,
  extBgrxBlue,
  extXbgrBlue,
  extXrgbBlue,
  -1,
];

const List<int> rgbPixelSizeTable = [
  -1,
  -1,
  rgbPixelSize,
  -1,
  -1,
  -1,
  extRgbPixelSize,
  extRgbxPixelSize,
  extBgrPixelSize,
  extBgrxPixelSize,
  extXbgrPixelSize,
  extXrgbPixelSize,
  extRgbxPixelSize,
  extBgrxPixelSize,
  extXbgrPixelSize,
  extXrgbPixelSize,
  -1,
];

// ============================================================
// Speed optimization types (in pure Dart, we just use int)
// ============================================================

/// MULTIPLIER: type for fastest integer multiply
typedef MULTIPLIER = int;

/// FAST_FLOAT: used in floating-point DCT routines
typedef FAST_FLOAT = double;

// ============================================================
// DCT types
// ============================================================

/// DCTELEM: Type for DCT workspace elements
typedef DCTELEM = int;

/// UDCTELEM: Unsigned DCT element
typedef UDCTELEM = int;

/// UDCTELEM2: Double-width unsigned DCT element
typedef UDCTELEM2 = int;

// ============================================================
// Capability options (all enabled in this port)
// ============================================================

const bool dctIslowSupported = true;
const bool dctIastSupported = true;
const bool dctFloatSupported = true;

const bool cMultiscanFilesSupported = true;
const bool cProgressiveSupported = true;
const bool cLosslessSupported = true;
const bool entropyOptSupported = true;
const bool inputSmoothingSupported = true;

const bool dMultiscanFilesSupported = true;
const bool dProgressiveSupported = true;
const bool dLosslessSupported = true;
const bool saveMarkersSupported = true;
const bool blockSmoothingSupported = true;
const bool idctScalingSupported = true;
const bool upsampleMergingSupported = true;
const bool quant1passSupported = true;
const bool quant2passSupported = true;

// ============================================================
// Right-shift behavior
// ============================================================

/// In Dart, >> on int performs arithmetic right shift (sign-extending)
/// which is exactly what the C code assumes. No special handling needed.
int rightShift(int x, int shft) => x >> shft;

/// Range mask: 2 bits wider than legal samples
const int rangeMask = maxJsample * 4 + 3;

/// Range mask for 12-bit samples (jdct.h RANGE_MASK with _MAXJSAMPLE = 4095)
const int rangeMask12 = maxJ12sample * 4 + 3;

// ============================================================
// IDCT multiplier types
// ============================================================

/// ISLOW_MULT_TYPE: used by islow IDCT
typedef ISLOW_MULT_TYPE = int;

/// IFAST_MULT_TYPE: used by ifast IDCT
typedef IFAST_MULT_TYPE = int;

/// IFAST_SCALE_BITS: fractional bits in scale factors for ifast
/// (jdct.h: 2 at 8-bit precision, 13 at 12-bit precision)
const int ifastScaleBits = 2;
const int ifastScaleBits12 = 13;

/// FLOAT_MULT_TYPE: used by float IDCT
typedef FLOAT_MULT_TYPE = double;
