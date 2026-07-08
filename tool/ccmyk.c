/*
 * ccmyk.c — C reference driver for CMYK / YCCK cross-validation.
 *
 * The stock cjpeg cannot read 4-component input, so this driver generates
 * a deterministic synthetic CMYK image in code (the same integer LCG as
 * the Dart battery / tool/cmyk.dart) and compresses it through libjpeg,
 * and decodes CMYK/YCCK JPEGs to a raw sample dump.  Pair it with
 * tool/cmyk.dart: given the same arguments both must produce
 * byte-identical JPEGs (enc) and byte-identical raw dumps (dec).
 *
 * Build against a no-SIMD static libjpeg-turbo 3.2.0 (see TODO.md):
 *   cc tool/ccmyk.c -I../libjpeg-turbo/src -I<builddir> <builddir>/libjpeg.a
 *
 * usage:
 *   ccmyk enc out.jpg <w> <h> <seed> <cmyk|ycck> [quality N] [prog]
 *         [arith] [opt] [restart N] [precision N]
 *   ccmyk dec in.jpg out.raw [scale N]   (N/8 scaling)
 *
 * Raw dump format: "RAW <w> <h> <ncomp> <maxval>\n" followed by samples
 * in scanline order, 2-byte big-endian when maxval > 255 else 1 byte.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "jpeglib.h"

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
  int ycck = strcmp(argv[4], "ycck") == 0;
  int quality = 75, progressive = 0, arith = 0, opt = 0, restart = 0;
  int precision = 8, i;
  unsigned short *samples;
  FILE *fp;

  for (i = 5; i < argc; i++) {
    if (!strcmp(argv[i], "quality")) quality = atoi(argv[++i]);
    else if (!strcmp(argv[i], "prog")) progressive = 1;
    else if (!strcmp(argv[i], "arith")) arith = 1;
    else if (!strcmp(argv[i], "opt")) opt = 1;
    else if (!strcmp(argv[i], "restart")) restart = atoi(argv[++i]);
    else if (!strcmp(argv[i], "precision")) precision = atoi(argv[++i]);
    else { fprintf(stderr, "bad enc arg %s\n", argv[i]); return 2; }
  }

  samples = malloc((size_t)w * h * 4 * sizeof(unsigned short));
  gen_samples(w, h, 4, (1 << precision) - 1, seed, samples);

  cinfo.err = jpeg_std_error(&jerr);
  jpeg_create_compress(&cinfo);
  if ((fp = fopen(outpath, "wb")) == NULL) return 2;
  jpeg_stdio_dest(&cinfo, fp);

  cinfo.image_width = w;
  cinfo.image_height = h;
  cinfo.input_components = 4;
  cinfo.in_color_space = JCS_CMYK;
  cinfo.data_precision = precision;
  jpeg_set_defaults(&cinfo);
  if (ycck)
    jpeg_set_colorspace(&cinfo, JCS_YCCK);
  jpeg_set_quality(&cinfo, quality, FALSE);
  if (progressive) jpeg_simple_progression(&cinfo);
  if (arith) cinfo.arith_code = TRUE;
  if (opt) cinfo.optimize_coding = TRUE;
  if (restart) cinfo.restart_in_rows = restart;

  jpeg_start_compress(&cinfo, TRUE);
  if (precision == 8) {
    JSAMPLE *row = malloc((size_t)w * 4);
    while (cinfo.next_scanline < cinfo.image_height) {
      JSAMPROW rp = row;
      for (i = 0; i < w * 4; i++)
        row[i] = (JSAMPLE)samples[(size_t)cinfo.next_scanline * w * 4 + i];
      jpeg_write_scanlines(&cinfo, &rp, 1);
    }
    free(row);
  } else {
    J12SAMPLE *row = malloc((size_t)w * 4 * sizeof(J12SAMPLE));
    while (cinfo.next_scanline < cinfo.image_height) {
      J12SAMPROW rp = row;
      for (i = 0; i < w * 4; i++)
        row[i] = (J12SAMPLE)samples[(size_t)cinfo.next_scanline * w * 4 + i];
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
  int scale = 0, i, maxval, col;
  FILE *in, *out;

  for (i = 2; i < argc; i++) {
    if (!strcmp(argv[i], "scale")) scale = atoi(argv[++i]);
    else { fprintf(stderr, "bad dec arg %s\n", argv[i]); return 2; }
  }

  if ((in = fopen(inpath, "rb")) == NULL) return 2;
  cinfo.err = jpeg_std_error(&jerr);
  jpeg_create_decompress(&cinfo);
  jpeg_stdio_src(&cinfo, in);
  jpeg_read_header(&cinfo, TRUE);
  if (scale) {
    cinfo.scale_num = scale;
    cinfo.scale_denom = 8;
  }
  jpeg_start_decompress(&cinfo);

  maxval = (1 << cinfo.data_precision) - 1;
  if ((out = fopen(outpath, "wb")) == NULL) return 2;
  fprintf(out, "RAW %u %u %d %d\n", cinfo.output_width, cinfo.output_height,
          cinfo.output_components, maxval);

  if (cinfo.data_precision == 8) {
    JSAMPLE *row = malloc((size_t)cinfo.output_width * cinfo.output_components);
    JSAMPROW rp = row;
    while (cinfo.output_scanline < cinfo.output_height) {
      jpeg_read_scanlines(&cinfo, &rp, 1);
      fwrite(row, 1, (size_t)cinfo.output_width * cinfo.output_components, out);
    }
    free(row);
  } else {
    J12SAMPLE *row =
      malloc((size_t)cinfo.output_width * cinfo.output_components * sizeof(J12SAMPLE));
    J12SAMPROW rp = row;
    while (cinfo.output_scanline < cinfo.output_height) {
      jpeg12_read_scanlines(&cinfo, &rp, 1);
      for (col = 0; col < (int)cinfo.output_width * cinfo.output_components;
           col++) {
        putc((row[col] >> 8) & 0xFF, out);
        putc(row[col] & 0xFF, out);
      }
    }
    free(row);
  }
  jpeg_finish_decompress(&cinfo);
  jpeg_destroy_decompress(&cinfo);
  fclose(in);
  fclose(out);
  return 0;
}

int main(int argc, char **argv)
{
  if (argc >= 3 && !strcmp(argv[1], "enc")) return do_enc(argc - 2, argv + 2);
  if (argc >= 3 && !strcmp(argv[1], "dec")) return do_dec(argc - 2, argv + 2);
  fprintf(stderr, "usage: ccmyk enc|dec ...\n");
  return 2;
}
