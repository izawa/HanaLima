// The I2C bus, made by pulling its two lines low and letting go of them (docs/30, chapter 5).
#pragma once

#include <stdbool.h>
#include <stdint.h>

// The clock isn't faster than this.
#define I2C_HZ 100000
#define I2C_MAX_MESSAGES 16
// What the messages of a transfer write and read together.
#define I2C_MAX_BYTES 512
// How long a part may hold the clock low, and how long a transfer may take, in microseconds.
#define I2C_MAX_STRETCH 10000
#define I2C_MAX_TIME 100000

#define I2C_NO_MESSAGE 0xFF
#define I2C_UNKNOWN_BYTE 0xFFFF

typedef struct {
    uint8_t address;  // 7 bits
    bool is_read;
    uint16_t length;
    const uint8_t *data;  // of a write
} i2c_message_t;

typedef enum {
    I2C_OK = 0x00,
    I2C_UNSUPPORTED = 0x02,   // nothing was sent
    I2C_NO_ADDRESS = 0x03,    // no part acknowledged the address
    I2C_DATA_REFUSED = 0x04,  // the part didn't acknowledge a byte written
    I2C_CLOCK_HELD = 0x05,
    I2C_STUCK = 0x06,         // a line is low that should be high, also after the attempt to free it
    I2C_TIMED_OUT = 0x07,
} i2c_status_t;

typedef struct {
    i2c_status_t status;
    uint8_t message;  // the one that failed
    uint16_t byte;    // 0 for the address, then 1 for the first byte of data
} i2c_result_t;

// Carries out a transfer: its messages with a repeated START between them, then a STOP. `read`
// gets what they read, one after the other. Both lines are let go of at the end.
i2c_result_t i2c_transfer(const i2c_message_t *messages, uint8_t count, uint8_t *read);
