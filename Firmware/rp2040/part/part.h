// The other end of the I2C bus: a part for tests, which passes for a TMP117 at 0x48 and goes wrong
// when it is told to (docs/30, chapter 4). It gets the levels of the two lines and says which of
// them it pulls low, so that the Mac's tests can wire it to the board's own i2c.c.
//
// Its registers are those of the simulated sensor (TMP117.swift), and these, which no TMP117 has:
//
//   F0  reads PART_IDENTITY
//   F1  the temperature before the offset, in 1/128 °C
//   F2  written A5 and a byte: the next failure, from the STOP on. It strikes once, and is
//       forgotten after 5 seconds.
//         01  doesn't acknowledge the address
//         n2  doesn't acknowledge the nth byte that is written, 1 to 3
//         03  holds the clock for 20 ms after the address
//         04  holds SDA until those 5 seconds are over
#pragma once

#include <stdbool.h>
#include <stdint.h>

#define PART_ADDRESS 0x48
#define PART_IDENTITY 0x484C
// In microseconds.
#define PART_HOLD 20000
#define PART_PATIENCE 5000000

typedef struct {
    // What the last step ended with.
    bool sda, scl;
    bool pulls_sda, pulls_scl;
    enum { PART_IDLE, PART_ADDRESSED, PART_WRITTEN, PART_READ } state;
    int bits;       // of the byte that is under way; the ninth is its acknowledgement
    int length;     // the bytes of data before it
    uint8_t shift;
    bool acknowledges;
    uint8_t pointer, high;
    uint16_t value;  // that is read
    int16_t measured;
    uint16_t configuration, high_limit, low_limit, offset;
    uint8_t failure;       // as in F2, 0 for none
    uint8_t next_failure;  // before the STOP
    uint32_t stopped;      // when the failure began
    uint32_t held;         // when it began to hold the clock
} part_t;

void part_init(part_t *part);
// `sda` and `scl` are the lines as they are, with what the part itself pulls. For the board to find
// its answers in time, steps must not be more than 3 µs apart.
void part_step(part_t *part, bool sda, bool scl, uint32_t now);
