#ifndef MENDGROVE_JPEG_H
#define MENDGROVE_JPEG_H

#include <stddef.h>
#include <stdint.h>

// Returns zero for unsupported headers or dimensions.
size_t mendgrove_sv1_size(const uint8_t *jpeg, size_t length, size_t width, size_t height);

// Output is usable only on success (return value 1).
int mendgrove_sv1_decode(const uint8_t *jpeg, size_t length, size_t width, size_t height,
                      uint8_t *output, size_t output_length);

#endif
