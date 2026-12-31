// How messages are cut out of the USB byte stream: COBS(body + CRC-32) and a zero byte.
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define FRAME_MAX_BODY 587
#define FRAME_CRC_SIZE 4
// One more byte for each 254, and the zero at the end.
#define FRAME_MAX_WIRE (FRAME_MAX_BODY + FRAME_CRC_SIZE + (FRAME_MAX_BODY + FRAME_CRC_SIZE) / 254 + 2)

typedef struct {
    uint8_t bytes[FRAME_MAX_WIRE];
    size_t length;
    bool too_long;
} frame_decoder_t;

// The number of bytes written to `wire`, which has room for FRAME_MAX_WIRE.
size_t frame_encode(const uint8_t *body, size_t length, uint8_t *wire);

// The length of the body that `byte` completes, or 0. The body is at the start of
// `decoder->bytes` until the next call. Damaged frames are dropped.
size_t frame_receive(frame_decoder_t *decoder, uint8_t byte);
