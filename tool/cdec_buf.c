/* Buffered-image mode reference driver — logic mirrors tool/dec_buf.dart
 * exactly so every output pass can be byte-compared.
 *
 * cc cdec_buf.c -I<jpeg-src>/src -I<build> <build>/libjpeg.a -o cdec_buf
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <jpeglib.h>

static struct jpeg_decompress_struct cinfo;
static const char *prefix;
static int last_only, pass;
static JDIMENSION w, h;
static int nc;
static unsigned char *rowbuf, *pixels;

static void write_pass(int is_last)
{
  pass++;
  if (last_only && !is_last) return;
  char path[4096];
  if (last_only) snprintf(path, sizeof(path), "%s.pnm", prefix);
  else snprintf(path, sizeof(path), "%s_p%02d.pnm", prefix, pass);
  FILE *o = fopen(path, "wb");
  if (cinfo.quantize_colors) {
    fprintf(o, "P6\n%u %u\n255\n", w, h);
    int ncomp = cinfo.out_color_components;
    unsigned char *line = malloc((size_t)w * 3);
    for (JDIMENSION y = 0; y < h; y++) {
      for (JDIMENSION x = 0; x < w; x++) {
        int idx = pixels[(size_t)y * w + x];
        if (ncomp == 3) {
          line[x * 3] = cinfo.colormap[0][idx];
          line[x * 3 + 1] = cinfo.colormap[1][idx];
          line[x * 3 + 2] = cinfo.colormap[2][idx];
        } else {
          line[x * 3] = line[x * 3 + 1] = line[x * 3 + 2] =
              cinfo.colormap[0][idx];
        }
      }
      fwrite(line, 1, (size_t)w * 3, o);
    }
    free(line);
  } else {
    fprintf(o, "%s\n%u %u\n255\n", nc == 3 ? "P6" : "P5", w, h);
    fwrite(pixels, 1, (size_t)w * h * nc, o);
  }
  fclose(o);
}

static void read_pass(void)
{
  JDIMENSION r = 0;
  while (cinfo.output_scanline < h) {
    JSAMPROW rows[1] = { rowbuf };
    if (jpeg_read_scanlines(&cinfo, rows, 1) == 0) {
      fprintf(stderr, "unexpected suspension at row %u\n", r);
      exit(1);
    }
    memcpy(pixels + (size_t)r * w * nc, rowbuf, (size_t)w * nc);
    r++;
  }
}

int main(int argc, char **argv)
{
  const char *inpath = argv[1];
  prefix = argv[2];
  int inc = 0, onepass = 0, colors = 0;
  for (int i = 3; i < argc; i++) {
    if (!strcmp(argv[i], "-inc")) inc = 1;
    else if (!strcmp(argv[i], "-colors")) colors = atoi(argv[++i]);
    else if (!strcmp(argv[i], "-onepass")) onepass = 1;
    else if (!strcmp(argv[i], "-last")) last_only = 1;
    else { fprintf(stderr, "unknown option %s\n", argv[i]); return 2; }
  }

  FILE *f = fopen(inpath, "rb");
  fseek(f, 0, SEEK_END);
  long len = ftell(f);
  fseek(f, 0, SEEK_SET);
  unsigned char *buf = malloc(len);
  fread(buf, 1, len, f);
  fclose(f);

  struct jpeg_error_mgr jerr;
  cinfo.err = jpeg_std_error(&jerr);
  jpeg_create_decompress(&cinfo);
  jpeg_mem_src(&cinfo, buf, len);
  jpeg_read_header(&cinfo, TRUE);

  cinfo.buffered_image = TRUE;
  if (colors > 0) {
    cinfo.quantize_colors = TRUE;
    cinfo.desired_number_of_colors = colors;
    if (onepass) {
      cinfo.two_pass_quantize = FALSE;
      cinfo.dither_mode = JDITHER_ORDERED;
      cinfo.enable_1pass_quant = TRUE;
    } else {
      cinfo.two_pass_quantize = TRUE;
      cinfo.enable_2pass_quant = TRUE;
    }
  }

  jpeg_start_decompress(&cinfo);

  w = cinfo.output_width;
  h = cinfo.output_height;
  nc = cinfo.output_components;
  rowbuf = malloc((size_t)w * nc);
  pixels = malloc((size_t)w * h * nc);

  if (!inc) {
    while (jpeg_consume_input(&cinfo) != JPEG_REACHED_EOI)
      ;
    int nscans = cinfo.input_scan_number;
    for (int scan = 1; scan <= nscans; scan++) {
      jpeg_start_output(&cinfo, scan);
      read_pass();
      jpeg_finish_output(&cinfo);
      write_pass(scan == nscans);
    }
  } else {
    int scan = 1;
    for (;;) {
      jpeg_start_output(&cinfo, scan);
      read_pass();
      jpeg_finish_output(&cinfo);
      int done = jpeg_input_complete(&cinfo) &&
                 scan >= cinfo.input_scan_number;
      write_pass(done);
      if (done) break;
      scan++;
    }
  }

  jpeg_finish_decompress(&cinfo);
  jpeg_destroy_decompress(&cinfo);
  free(buf); free(rowbuf); free(pixels);
  fprintf(stderr, "passes: %d\n", pass);
  return 0;
}
