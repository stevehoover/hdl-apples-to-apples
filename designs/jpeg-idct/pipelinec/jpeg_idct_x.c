// jpeg_idct_x (rows): 16-bit coefficients, results shifted by 11, row-major output index (jpeg_idct.h).
#include "jpeg_idct.h"
JPEG_IDCT_MODULE(jpeg_idct_x, int16_t, 11, 0)
