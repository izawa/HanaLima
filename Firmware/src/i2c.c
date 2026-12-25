#include "i2c.h"

#include "i2c_pins.h"

// The standard mode wants at least 4.7 µs of low and 4.0 µs of high.
#define HALF 5
// From the clock's fall to the next change of SDA, so that no part takes that for a START or STOP.
#define HOLD 1

static uint32_t started;

// The clock counts as high only once it is: a part may hold it, and the pull-ups are weak.
static i2c_status_t raise_clock(void) {
    const uint32_t released = i2c_now();
    i2c_pull_scl(false);
    while (!i2c_scl_is_high()) {
        const uint32_t now = i2c_now();
        if (now - released > I2C_MAX_STRETCH) return I2C_CLOCK_HELD;
        if (now - started > I2C_MAX_TIME) return I2C_TIMED_OUT;
    }
    i2c_wait(HALF);
    return i2c_now() - started > I2C_MAX_TIME ? I2C_TIMED_OUT : I2C_OK;
}

static void lower_clock(void) {
    i2c_pull_scl(true);
    i2c_wait(HOLD);
}

// One clock. `high` lets go of SDA, for a 1 or to listen. `seen` is what SDA was.
static i2c_status_t clock_bit(bool high, bool *seen) {
    i2c_pull_sda(!high);
    i2c_wait(HALF);
    const i2c_status_t status = raise_clock();
    if (status != I2C_OK) return status;
    *seen = i2c_sda_is_high();
    lower_clock();
    return I2C_OK;
}

static i2c_status_t start(void) {
    i2c_pull_sda(false);
    i2c_wait(HALF);
    const i2c_status_t status = raise_clock();
    if (status != I2C_OK) return status;
    if (!i2c_sda_is_high()) return I2C_STUCK;
    i2c_pull_sda(true);
    i2c_wait(HALF);
    lower_clock();
    return I2C_OK;
}

static i2c_status_t stop(void) {
    i2c_pull_sda(true);
    i2c_wait(HALF);
    const i2c_status_t status = raise_clock();
    i2c_pull_sda(false);
    i2c_wait(HALF);
    if (status != I2C_OK) return status;
    return i2c_sda_is_high() ? I2C_OK : I2C_STUCK;
}

// Before a transfer. A part that was left in the middle of a byte may hold SDA until it has had
// the rest of its clocks: the ninth is the acknowledgement, which nobody gives. Once SDA is high
// with the clock high, the START that follows ends whatever the part was doing.
static i2c_status_t free_bus(void) {
    i2c_pull_sda(false);
    if (raise_clock() != I2C_OK) return I2C_STUCK;
    for (int i = 0; i < 9 && !i2c_sda_is_high(); i++) {
        lower_clock();
        i2c_wait(HALF);
        if (raise_clock() != I2C_OK) return I2C_STUCK;
    }
    return i2c_sda_is_high() ? I2C_OK : I2C_STUCK;
}

static i2c_status_t write_byte(uint8_t byte, bool *acknowledged) {
    bool seen;
    for (int bit = 7; bit >= 0; bit--) {
        const bool high = byte >> bit & 1;
        const i2c_status_t status = clock_bit(high, &seen);
        if (status != I2C_OK) return status;
        // The part got another byte than this one.
        if (high && !seen) return I2C_STUCK;
    }
    const i2c_status_t status = clock_bit(true, &seen);
    *acknowledged = status == I2C_OK && !seen;
    return status;
}

static i2c_status_t read_byte(uint8_t *byte, bool is_last) {
    bool seen;
    for (int bit = 0; bit < 8; bit++) {
        const i2c_status_t status = clock_bit(true, &seen);
        if (status != I2C_OK) return status;
        *byte = (uint8_t)(*byte << 1 | seen);
    }
    return clock_bit(is_last, &seen);
}

// `at` is the byte it got to.
static i2c_status_t carry_out(const i2c_message_t *message, uint8_t *read, uint16_t *at) {
    *at = I2C_UNKNOWN_BYTE;
    i2c_status_t status = start();
    if (status != I2C_OK) return status;
    bool acknowledged;
    *at = 0;
    status = write_byte((uint8_t)(message->address << 1 | message->is_read), &acknowledged);
    if (status != I2C_OK) return status;
    if (!acknowledged) return I2C_NO_ADDRESS;
    for (uint16_t i = 0; i < message->length; i++) {
        *at = i + 1;
        if (message->is_read) {
            status = read_byte(&read[i], i + 1 == message->length);
        } else {
            status = write_byte(message->data[i], &acknowledged);
            if (status == I2C_OK && !acknowledged) status = I2C_DATA_REFUSED;
        }
        if (status != I2C_OK) return status;
    }
    return I2C_OK;
}

i2c_result_t i2c_transfer(const i2c_message_t *messages, uint8_t count, uint8_t *read) {
    for (int i = 0; i < count; i++) {
        // The part would begin to send, and keep the STOP from being one.
        if (messages[i].is_read && messages[i].length == 0) return (i2c_result_t){I2C_UNSUPPORTED, I2C_NO_MESSAGE, I2C_UNKNOWN_BYTE};
    }
    started = i2c_now();
    i2c_result_t result = {free_bus(), 0, I2C_UNKNOWN_BYTE};
    if (result.status != I2C_OK) {
        i2c_pull_scl(false);
        return result;
    }
    for (; result.message < count; result.message++) {
        const i2c_message_t *message = &messages[result.message];
        result.status = carry_out(message, read, &result.byte);
        if (result.status != I2C_OK) break;
        if (message->is_read) read += message->length;
    }
    if (result.status != I2C_OK) {
        // As far as it goes: what is left is for the next transfer's free_bus.
        if (result.status == I2C_NO_ADDRESS || result.status == I2C_DATA_REFUSED) stop();
        i2c_pull_sda(false);
        i2c_wait(HALF);
        i2c_pull_scl(false);
        return result;
    }
    // Everything arrived, but a part that holds the clock now may not have carried it out.
    result = (i2c_result_t){stop(), I2C_NO_MESSAGE, I2C_UNKNOWN_BYTE};
    if (result.status != I2C_OK) result.message = count - 1;
    return result;
}
