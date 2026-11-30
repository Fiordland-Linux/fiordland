#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <lz4.h>
#include <zlib-ng.h>

static char *slurp(const char *path, size_t *n) {
  FILE *f = fopen(path, "rb");
  if (!f) { perror(path); exit(2); }
  fseek(f, 0, SEEK_END);
  *n = (size_t)ftell(f);
  fseek(f, 0, SEEK_SET);
  char *b = malloc(*n);
  if (!b || fread(b, 1, *n, f) != *n) { perror("read"); exit(2); }
  fclose(f);
  return b;
}

int main(int argc, char **argv) {
  if (argc != 4) { fprintf(stderr, "usage: codec lz4|lz4d|zng|zngd FILE REPEAT\n"); return 2; }
  size_t n;
  char *in = slurp(argv[2], &n);
  int rep = atoi(argv[3]);
  unsigned long long sum = 0;
  if (!strcmp(argv[1], "lz4") || !strcmp(argv[1], "lz4d")) {
    int cap = LZ4_compressBound((int)n);
    char *c = malloc((size_t)cap), *d = malloc(n);
    int cn = LZ4_compress_default(in, c, (int)n, cap);
    for (int i = 0; i < rep; i++) {
      if (argv[1][3] == 'd') sum += (unsigned)LZ4_decompress_safe(c, d, cn, (int)n);
      else sum += (unsigned)LZ4_compress_default(in, c, (int)n, cap);
    }
    if (argv[1][3] == 'd' && memcmp(in, d, n)) { fprintf(stderr, "lz4 roundtrip failed\n"); return 1; }
  } else {
    size_t cap = zng_compressBound(n), cn = cap, dn = n;
    unsigned char *c = malloc(cap), *d = malloc(n);
    if (zng_compress2(c, &cn, (unsigned char *)in, n, 6) != Z_OK) return 1;
    for (int i = 0; i < rep; i++) {
      if (!strcmp(argv[1], "zngd")) { dn = n; zng_uncompress(d, &dn, c, cn); sum += dn; }
      else { size_t m = cap; zng_compress2(c, &m, (unsigned char *)in, n, 6); sum += m; }
    }
    if (!strcmp(argv[1], "zngd") && memcmp(in, d, n)) { fprintf(stderr, "zlib-ng roundtrip failed\n"); return 1; }
  }
  printf("%llu\n", sum);
  return 0;
}
