#include "frame.h"

// CRC-32/ISO-HDLC. Pass 0 first, then what the last call returned.
static uint32_t crc32(uint32_t crc, const uint8_t *bytes, size_t length) {
    crc = ~crc;
    for (size_t i = 0; i < length; i++) {
        crc ^= bytes[i];
        for (int bit = 0; bit < 8; bit++) crc = crc >> 1 ^ (crc & 1 ? 0xEDB88320u : 0);
    }
    return ~crc;
}

size_t frame_encode(const uint8_t *body, size_t length, uint8_t *wire) {
    const uint32_t crc = crc32(0, body, length);
    size_t code_at = 0, end = 1;
    for (size_t i = 0; i < length + FRAME_CRC_SIZE; i++) {
        if (end - code_at == 255) {
            wire[code_at] = 255;
            code_at = end++;
        }
        const uint8_t byte = i < length ? body[i] : (uint8_t)(crc >> 8 * (i - length));
        if (byte != 0) {
            wire[end++] = byte;
        } else {
            wire[code_at] = (uint8_t)(end - code_at);
            code_at = end++;
        }
    }
    wire[code_at] = (uint8_t)(end - code_at);
    wire[end++] = 0;
    return end;
}

// In place. The length, or 0 when it isn't COBS.
static size_t cobs_decode(uint8_t *bytes, size_t length) {
    size_t in = 0, out = 0;
    while (in < length) {
        const uint8_t code = bytes[in++];
        if (code - 1u > length - in) return 0;
        for (int i = 1; i < code; i++) bytes[out++] = bytes[in++];
        if (code != 255 && in < length) bytes[out++] = 0;
    }
    return out;
}

size_t frame_receive(frame_decoder_t *decoder, uint8_t byte) {
    if (byte != 0) {
        if (decoder->length < sizeof decoder->bytes) {
            decoder->bytes[decoder->length++] = byte;
        } else {
            decoder->too_long = true;
        }
        return 0;
    }
    const size_t length = decoder->too_long ? 0 : cobs_decode(decoder->bytes, decoder->length);
    decoder->length = 0;
    decoder->too_long = false;
    if (length <= FRAME_CRC_SIZE || length > FRAME_MAX_BODY + FRAME_CRC_SIZE) return 0;
    const size_t body = length - FRAME_CRC_SIZE;
    const uint8_t *sent = decoder->bytes + body;
    const uint32_t crc = sent[0] | sent[1] << 8 | sent[2] << 16 | (uint32_t)sent[3] << 24;
    return crc32(0, decoder->bytes, body) == crc ? body : 0;
}
