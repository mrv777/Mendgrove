#include "CMendgroveJPEG.h"
#include <setjmp.h>
#include <stdio.h>
#include <string.h>
#include <jpeglib.h>

enum { max_edge = 8192, max_pixels = 16777216, max_bytes = 64 * 1024 * 1024 };

static unsigned read_be16(const uint8_t *p) {
    return ((unsigned)p[0] << 8) | p[1];
}

// The public libjpeg ABI does not directly expose the SOF marker. Walk
// length-delimited header segments, never marker-like bytes inside metadata.
size_t mendgrove_sv1_size(const uint8_t *jpeg, size_t length, size_t width, size_t height) {
    if (!jpeg || !width || !height || width > max_edge || height > max_edge ||
        width * height > max_pixels || length < 28 || length > max_bytes ||
        read_be16(jpeg) != 0xffd8 || read_be16(jpeg + length - 2) != 0xffd9)
        return 0;

    const size_t end = length - 2;
    size_t offset = 2;
    int component = -1, huffman = 0;
    for (int n = 0; n < 256 && offset < end; n++) {
        if (jpeg[offset] != 0xff) return 0;
        while (offset < end && jpeg[offset] == 0xff) offset++;
        if (end - offset < 3) return 0;
        const uint8_t marker = jpeg[offset++];
        const uint8_t *segment = jpeg + offset;
        const size_t count = read_be16(segment);
        if (count < 2 || count > end - offset) return 0;
        offset += count;
        if (marker == 0xc3) { // lossless Huffman, one 16-bit component, 1x1
            if (component >= 0 || count != 11 || segment[2] != 16 ||
                read_be16(segment + 3) != height || read_be16(segment + 5) != width ||
                segment[7] != 1 || segment[9] != 0x11 || segment[10] != 0) return 0;
            component = segment[8];
        } else if (marker == 0xda) { // predictor 1, no point transform
            if (!huffman || count != 8 || segment[2] != 1 || segment[3] != component ||
                (segment[4] & 15) || segment[5] != 1 || segment[6] || segment[7] ||
                offset >= end) return 0;
            return width * height * 2;
        } else if (marker == 0xc4) {
            huffman = 1;
        } else if (marker != 0xdd && marker != 0xfe && !(marker >= 0xe0 && marker <= 0xef)) {
            return 0;
        }
    }
    return 0;
}

struct codec {
    struct jpeg_error_mgr errors;
    jmp_buf stopped;
    struct jpeg_decompress_struct image;
};

static void stop(j_common_ptr image) {
    struct codec *state = (struct codec *)image->err;
    longjmp(state->stopped, 1);
}

static void message(j_common_ptr image, int level) {
    // A warning can indicate synthesized pixels after an early end marker.
    if (level < 0) stop(image);
}

static int decode(struct codec *state, const uint8_t *jpeg, size_t length,
                  size_t width, size_t height, uint8_t *output) {
    if (setjmp(state->stopped)) return 0;
    j_decompress_ptr image = &state->image;
    jpeg_create_decompress(image);
    jpeg_mem_src(image, jpeg, length);
    if (jpeg_read_header(image, TRUE) != JPEG_HEADER_OK ||
        image->image_width != width || image->image_height != height ||
        image->data_precision != 16 || image->num_components != 1 ||
        image->jpeg_color_space != JCS_GRAYSCALE || image->comps_in_scan != 1 ||
        image->Ss != 1 || image->Se || image->Ah || image->Al ||
        image->progressive_mode || image->arith_code || jpeg_has_multiple_scans(image))
        return 0;
    image->out_color_space = JCS_GRAYSCALE;
    if (!jpeg_start_decompress(image) || image->output_components != 1 ||
        image->output_width != width || image->output_height != height) return 0;

    // Swift Data need not be aligned for UInt16, including small inline data.
    J16SAMPLE samples[max_edge];
    J16SAMPROW row = samples;
    for (size_t y = 0; y < height; y++) {
        if (jpeg16_read_scanlines(image, &row, 1) != 1) return 0;
#if __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
        memcpy(output, samples, width * 2);
#else
        for (size_t x = 0; x < width; x++) {
            output[x * 2] = (uint8_t)samples[x];
            output[x * 2 + 1] = (uint8_t)(samples[x] >> 8);
        }
#endif
        output += width * 2;
    }
    return jpeg_finish_decompress(image) && image->input_scan_number == 1 &&
           image->src->bytes_in_buffer == 0 && state->errors.num_warnings == 0;
}

int mendgrove_sv1_decode(const uint8_t *jpeg, size_t length, size_t width, size_t height,
                      uint8_t *output, size_t output_length) {
    if (!output || !output_length ||
        mendgrove_sv1_size(jpeg, length, width, height) != output_length) return 0;
    // Storage lives in the caller of setjmp. After longjmp no modified
    // automatic variable in its own stack frame is consulted for cleanup.
    struct codec state = {0};
    state.image.err = jpeg_std_error(&state.errors);
    state.errors.error_exit = stop;
    state.errors.emit_message = message;
    const int ok = decode(&state, jpeg, length, width, height, output);
    jpeg_destroy_decompress(&state.image);
    return ok;
}
