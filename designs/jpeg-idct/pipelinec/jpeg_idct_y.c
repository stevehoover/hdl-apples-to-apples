// jpeg_idct_y (columns): 32-bit coefficients, results shifted by 15, transposed output index (jpeg_idct.h).
#include "jpeg_idct.h"
JPEG_IDCT_MODULE(jpeg_idct_y, int32_t, 15, 1)
