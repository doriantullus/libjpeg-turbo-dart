/*
 * cext.c — C reference driver for extended pixel formats / RGB565.
 *
 * djpeg/cjpeg cannot exercise the JCS_EXT_* colorspaces or RGB565 output,
 * so this driver decodes JPEGs with an arbitrary out_color_space to a raw
 * dump, and compresses a deterministic synthetic image (same integer LCG
 * as tool/ext.dart) from an arbitrary in_color_space.  Pair it with
 * tool/ext.dart: given the same arguments both must produce byte-identical
 * raw dumps (dec) and byte-identical JPEGs (enc).
 *
 * Build against a no-SIMD static libjpeg-turbo 3.2.0 (see TODO.md):
 *   cc tool/cext.c -I../libjpeg-turbo/src -I<builddir> <builddir>/libjpeg.a
 *
 * usage:
 *   cext dec in.jpg out.raw <space> [dither none|ordered|fs] [nosmooth]
 *        [scale N] [rows N]                          (N/8 scaling)
 *   cext enc out.jpg <w> <h> <seed> <space> [quality N] [prog] [arith]
 *        [opt] [restart N] [precision N] [samp HxV] [gray] [rgb]
 *
 * <space>: rgb extrgb extrgbx extbgr extbgrx extxbgr extxrgb extrgba
 *          extbgra extabgr extargb rgb565 gray
 *
 * Raw dump format: "RAW <w> <h> <ncomp> <maxval>\n" followed by rows in
 * scanline order; RGB565 rows are output_width*2 bytes, other 8-bit rows
 * output_width*ncomp bytes, 12-bit rows 2-byte big-endian samples.
 * Row buffers are malloc'd (4-byte aligned) so the RGB565 alignment
 * prologue in jdcol565.c never fires, matching the Dart port.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "jpeglib.h"

static const struct { const char *name; J_COLOR_SPACE cs; int comps; }
spaces[] = {
  { "gray",    JCS_GRAYSCALE, 1 },
  { "rgb",     JCS_RGB,       3 },
  { "extrgb",  JCS_EXT_RGB,   3 },
  { "extrgbx", JCS_EXT_RGBX,  4 },
  { "extbgr",  JCS_EXT_BGR,   3 },
  { "extbgrx", JCS_EXT_BGRX,  4 },
  { "extxbgr", JCS_EXT_XBGR,  4 },
  { "extxrgb", JCS_EXT_XRGB,  4 },
  { "extrgba", JCS_EXT_RGBA,  4 },
  { "extbgra", JCS_EXT_BGRA,  4 },
  { "extabgr", JCS_EXT_ABGR,  4 },
  { "extargb", JCS_EXT_ARGB,  4 },
  { "rgb565",  JCS_RGB565,    3 },
};

static int find_space(const char *name, J_COLOR_SPACE *cs, int *comps)
{
  size_t i;
  for (i = 0; i < sizeof(spaces) / sizeof(spaces[0]); i++) {
    if (!strcmp(spaces[i].name, name)) {
      *cs = spaces[i].cs;
      if (comps) *comps = spaces[i].comps;
      return 1;
    }
  }
  return 0;
}

static void gen_samples(int w, int h, int ncomp, int maxval, long long seed,
                        unsigned short *out)
{
  long long rng = seed;
  int x, y, c, i = 0;

  for (y = 0; y < h; y++) {
    for (x = 0; x < w; x++) {
      for (c = 0; c < ncomp; c++) {
        int v8, v;
        rng = (rng * 1103515245LL + 12345LL) & 0x7FFFFFFFLL;
        v8 = ((x * 255) / w + (y * 191) / h + c * 37 + (int)((rng >> 16) & 0x1F)) & 0xFF;
        v = (maxval == 255) ? v8 : (v8 * maxval) / 255;
        out[i++] = (unsigned short)v;
      }
    }
  }
}

static int do_enc(int argc, char **argv)
{
  struct jpeg_compress_struct cinfo;
  struct jpeg_error_mgr jerr;
  const char *outpath = argv[0];
  int w = atoi(argv[1]), h = atoi(argv[2]);
  long long seed = atoll(argv[3]);
  J_COLOR_SPACE cs;
  int comps;
  int quality = 75, progressive = 0, arith = 0, opt = 0, restart = 0;
  int precision = 8, gray = 0, rgbspace = 0, hs = 0, vs = 0, i;
  unsigned short *samples;
  FILE *fp;

  if (!find_space(argv[4], &cs, &comps)) {
    fprintf(stderr, "bad space %s\n", argv[4]);
    return 2;
  }
  if (cs == JCS_RGB565) { fprintf(stderr, "cannot encode from rgb565\n"); return 2; }

  for (i = 5; i < argc; i++) {
    if (!strcmp(argv[i], "quality")) quality = atoi(argv[++i]);
    else if (!strcmp(argv[i], "prog")) progressive = 1;
    else if (!strcmp(argv[i], "arith")) arith = 1;
    else if (!strcmp(argv[i], "opt")) opt = 1;
    else if (!strcmp(argv[i], "restart")) restart = atoi(argv[++i]);
    else if (!strcmp(argv[i], "precision")) precision = atoi(argv[++i]);
    else if (!strcmp(argv[i], "gray")) gray = 1;
    else if (!strcmp(argv[i], "rgb")) rgbspace = 1;
    else if (!strcmp(argv[i], "samp")) {
      if (sscanf(argv[++i], "%dx%d", &hs, &vs) != 2) return 2;
    }
    else { fprintf(stderr, "bad enc arg %s\n", argv[i]); return 2; }
  }

  samples = malloc((size_t)w * h * comps * sizeof(unsigned short));
  gen_samples(w, h, comps, (1 << precision) - 1, seed, samples);

  cinfo.err = jpeg_std_error(&jerr);
  jpeg_create_compress(&cinfo);
  if ((fp = fopen(outpath, "wb")) == NULL) return 2;
  jpeg_stdio_dest(&cinfo, fp);

  cinfo.image_width = w;
  cinfo.image_height = h;
  cinfo.input_components = comps;
  cinfo.in_color_space = cs;
  cinfo.data_precision = precision;
  jpeg_set_defaults(&cinfo);
  if (gray)
    jpeg_set_colorspace(&cinfo, JCS_GRAYSCALE);
  else if (rgbspace)
    jpeg_set_colorspace(&cinfo, JCS_RGB);
  if (hs) {
    cinfo.comp_info[0].h_samp_factor = hs;
    cinfo.comp_info[0].v_samp_factor = vs;
  }
  jpeg_set_quality(&cinfo, quality, FALSE);
  if (progressive) jpeg_simple_progression(&cinfo);
  if (arith) cinfo.arith_code = TRUE;
  if (opt) cinfo.optimize_coding = TRUE;
  if (restart) cinfo.restart_in_rows = restart;

  jpeg_start_compress(&cinfo, TRUE);
  if (precision == 8) {
    JSAMPLE *row = malloc((size_t)w * comps);
    while (cinfo.next_scanline < cinfo.image_height) {
      JSAMPROW rp = row;
      for (i = 0; i < w * comps; i++)
        row[i] = (JSAMPLE)samples[(size_t)cinfo.next_scanline * w * comps + i];
      jpeg_write_scanlines(&cinfo, &rp, 1);
    }
    free(row);
  } else {
    J12SAMPLE *row = malloc((size_t)w * comps * sizeof(J12SAMPLE));
    while (cinfo.next_scanline < cinfo.image_height) {
      J12SAMPROW rp = row;
      for (i = 0; i < w * comps; i++)
        row[i] = (J12SAMPLE)samples[(size_t)cinfo.next_scanline * w * comps + i];
      jpeg12_write_scanlines(&cinfo, &rp, 1);
    }
    free(row);
  }
  jpeg_finish_compress(&cinfo);
  jpeg_destroy_compress(&cinfo);
  fclose(fp);
  free(samples);
  return 0;
}

static int do_dec(int argc, char **argv)
{
  struct jpeg_decompress_struct cinfo;
  struct jpeg_error_mgr jerr;
  const char *inpath = argv[0], *outpath = argv[1];
  J_COLOR_SPACE cs;
  int scale = 0, nosmooth = 0, rows = 1, i, r, maxval, col;
  int rowbytes;
  J_DITHER_MODE dither = JDITHER_FS;  /* library default */
  FILE *in, *out;

  if (!find_space(argv[2], &cs, NULL)) {
    fprintf(stderr, "bad space %s\n", argv[2]);
    return 2;
  }

  for (i = 3; i < argc; i++) {
    if (!strcmp(argv[i], "scale")) scale = atoi(argv[++i]);
    else if (!strcmp(argv[i], "nosmooth")) nosmooth = 1;
    else if (!strcmp(argv[i], "rows")) rows = atoi(argv[++i]);
    else if (!strcmp(argv[i], "dither")) {
      i++;
      if (!strcmp(argv[i], "none")) dither = JDITHER_NONE;
      else if (!strcmp(argv[i], "ordered")) dither = JDITHER_ORDERED;
      else if (!strcmp(argv[i], "fs")) dither = JDITHER_FS;
      else { fprintf(stderr, "bad dither %s\n", argv[i]); return 2; }
    }
    else { fprintf(stderr, "bad dec arg %s\n", argv[i]); return 2; }
  }

  if ((in = fopen(inpath, "rb")) == NULL) return 2;
  cinfo.err = jpeg_std_error(&jerr);
  jpeg_create_decompress(&cinfo);
  jpeg_stdio_src(&cinfo, in);
  jpeg_read_header(&cinfo, TRUE);
  cinfo.out_color_space = cs;
  cinfo.dither_mode = dither;
  if (nosmooth) cinfo.do_fancy_upsampling = FALSE;
  if (scale) {
    cinfo.scale_num = scale;
    cinfo.scale_denom = 8;
  }
  jpeg_start_decompress(&cinfo);

  maxval = (1 << cinfo.data_precision) - 1;
  if ((out = fopen(outpath, "wb")) == NULL) return 2;
  fprintf(out, "RAW %u %u %d %d\n", cinfo.output_width, cinfo.output_height,
          cinfo.output_components, maxval);

  if (cs == JCS_RGB565)
    rowbytes = (int)cinfo.output_width * 2;
  else
    rowbytes = (int)cinfo.output_width * cinfo.output_components;

  if (cinfo.data_precision == 8) {
    JSAMPROW *rp = malloc(sizeof(JSAMPROW) * rows);
    for (r = 0; r < rows; r++)
      rp[r] = malloc((size_t)rowbytes);
    while (cinfo.output_scanline < cinfo.output_height) {
      JDIMENSION got = jpeg_read_scanlines(&cinfo, rp, rows);
      for (r = 0; r < (int)got; r++)
        fwrite(rp[r], 1, (size_t)rowbytes, out);
    }
    for (r = 0; r < rows; r++) free(rp[r]);
    free(rp);
  } else {
    J12SAMPROW *rp = malloc(sizeof(J12SAMPROW) * rows);
    int rowsamples = (int)cinfo.output_width * cinfo.output_components;
    for (r = 0; r < rows; r++)
      rp[r] = malloc((size_t)rowsamples * sizeof(J12SAMPLE));
    while (cinfo.output_scanline < cinfo.output_height) {
      JDIMENSION got = jpeg12_read_scanlines(&cinfo, rp, rows);
      for (r = 0; r < (int)got; r++) {
        for (col = 0; col < rowsamples; col++) {
          putc((rp[r][col] >> 8) & 0xFF, out);
          putc(rp[r][col] & 0xFF, out);
        }
      }
    }
    for (r = 0; r < rows; r++) free(rp[r]);
    free(rp);
  }
  jpeg_finish_decompress(&cinfo);
  jpeg_destroy_decompress(&cinfo);
  fclose(in);
  fclose(out);
  return 0;
}

int main(int argc, char **argv)
{
  if (argc >= 5 && !strcmp(argv[1], "dec")) return do_dec(argc - 2, argv + 2);
  if (argc >= 7 && !strcmp(argv[1], "enc")) return do_enc(argc - 2, argv + 2);
  fprintf(stderr, "usage: cext enc|dec ...\n");
  return 2;
}
