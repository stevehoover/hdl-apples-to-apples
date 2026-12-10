// The benchmark program: the workload for cycle counts and power. Sorting, a CRC and halfword arithmetic exercise
// forwarding, load-use stalls, taken and not-taken branches, and every load/store width.
#include <stdint.h>

#define N 32
static uint32_t a[N];
static uint32_t rng = 12345;

static uint32_t next(void) { rng ^= rng << 13; rng ^= rng >> 17; rng ^= rng << 5; return rng; }

static uint32_t crc32(const uint8_t *p, int n) {
  uint32_t c = ~0u;
  while (n--) {
    c ^= *p++;
    for (int k = 0; k < 8; k++) c = (c >> 1) ^ (0xEDB88320u & -(c & 1));
  }
  return ~c;
}

uint32_t bench(void) {
  for (int i = 0; i < N; i++) a[i] = next();
  for (int i = 1; i < N; i++) {  // Insertion sort.
    uint32_t v = a[i];
    int j = i - 1;
    while (j >= 0 && a[j] > v) { a[j + 1] = a[j]; j--; }
    a[j + 1] = v;
  }
  for (int i = 1; i < N; i++) if (a[i - 1] > a[i]) return 0;
  int16_t h[16];
  int32_t s = 0;
  for (int i = 0; i < 16; i++) h[i] = (int16_t)(a[i] >> 7);
  for (int i = 0; i < 16; i++) s += h[i] >> 2;
  return crc32((const uint8_t *)a, 32) ^ (uint32_t)s;
}

#ifdef HOST
#include <stdio.h>
int main(void) { printf("0x%08x\n", bench()); return 0; }
#else
int main(void) { return bench() == EXPECTED ? 0 : 1; }
#endif
