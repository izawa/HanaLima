// Runs on the Mac: the board's I2C with the test part at the other end of the two lines.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "i2c.h"
#include "i2c_pins.h"
#include "part.h"

#define CHECK(condition) \
    do { \
        if (!(condition)) { \
            fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
            exit(1); \
        } \
    } while (0)

static part_t part;
static bool board_sda, board_scl;  // pulled low
// The time, and how many microseconds the part takes for a step.
static uint32_t now, pace;

static bool sda(void) { return !board_sda && !part.pulls_sda; }
static bool scl(void) { return !board_scl && !part.pulls_scl; }

static void pass(uint32_t microseconds) {
    while (microseconds-- > 0) {
        now++;
        if (now % pace == 0) part_step(&part, sda(), scl(), now);
    }
}

void i2c_pull_sda(bool low) { board_sda = low; }
void i2c_pull_scl(bool low) { board_scl = low; }
bool i2c_sda_is_high(void) { return sda(); }
bool i2c_scl_is_high(void) { return scl(); }
void i2c_wait(uint32_t microseconds) { pass(microseconds); }
uint32_t i2c_now(void) { pass(1); return now; }

static uint8_t answer[8];

static bool is_free(void) { return !board_sda && !board_scl; }

static bool gives(i2c_result_t result, i2c_status_t status, uint8_t message, uint16_t byte) {
    // Longer than from one transfer of a guest to the next.
    pass(200);
    if (result.status == status && result.message == message && result.byte == byte && is_free()) return true;
    fprintf(stderr, "status %d, message %d, byte %d, pace %u\n", result.status, result.message, result.byte, (unsigned)pace);
    return false;
}

static bool succeeds(i2c_result_t result) { return gives(result, I2C_OK, I2C_NO_MESSAGE, I2C_UNKNOWN_BYTE); }

static i2c_result_t put(uint8_t number, uint16_t value) {
    const uint8_t data[] = {number, (uint8_t)(value >> 8), (uint8_t)value};
    return i2c_transfer(&(i2c_message_t){PART_ADDRESS, false, 3, data}, 1, answer);
}

static i2c_result_t get(uint8_t number, uint16_t length) {
    const i2c_message_t messages[] = {{PART_ADDRESS, false, 1, &number}, {PART_ADDRESS, true, length, NULL}};
    memset(answer, 0, sizeof answer);
    return i2c_transfer(messages, 2, answer);
}

static bool reads(uint8_t number, uint16_t value) {
    if (succeeds(get(number, 2)) && answer[0] == value >> 8 && answer[1] == (uint8_t)value) return true;
    fprintf(stderr, "%02x: %02x%02x\n", number, answer[0], answer[1]);
    return false;
}

static void test_registers(void) {
    part_init(&part);
    CHECK(reads(0x0F, 0x0117) && reads(0xF0, PART_IDENTITY) && reads(0x00, 0x0C80) && reads(0x01, 0x2220));
    CHECK(reads(0x02, 0x6000) && reads(0x03, 0x8000) && reads(0x07, 0));
    // The number is kept, one byte is the first of the two, and more than two begin again.
    const i2c_message_t again = {PART_ADDRESS, true, 2, NULL};
    CHECK(succeeds(get(0x0F, 1)) && answer[0] == 0x01);
    CHECK(succeeds(i2c_transfer(&again, 1, answer)) && answer[0] == 0x01 && answer[1] == 0x17);
    CHECK(succeeds(get(0x00, 5)) && memcmp(answer, "\x0C\x80\x0C\x80\x0C", 5) == 0);
    // Whatever the bits are, the board gets them all.
    for (int value = 0; value < 0x10000; value += 0x0101) CHECK(succeeds(put(0x02, (uint16_t)value)) && reads(0x02, (uint16_t)value));
    // The offset, a temperature of the test's, and as far as the numbers go.
    CHECK(succeeds(put(0x07, 0xFF80)) && reads(0x00, 0x0C00));
    CHECK(succeeds(put(0xF1, 0x8000)) && reads(0xF1, 0x8000) && reads(0x00, 0x8000));
    CHECK(succeeds(put(0xF1, 0x7FFF)) && succeeds(put(0x07, 1)) && reads(0x00, 0x7FFF));
    // As the simulated sensor does.
    CHECK(succeeds(put(0x01, 0xE800)) && reads(0x01, 0x2000) && succeeds(put(0x01, 0x0C00)) && reads(0x01, 0x2400));
    CHECK(succeeds(put(0x0F, 5)) && reads(0x0F, 0x0117));
    CHECK(succeeds(put(0x01, 2)) && succeeds(i2c_transfer(&again, 1, answer)) && answer[0] == 0x7F && reads(0x01, 0x2220) && reads(0x02, 0x6000) && reads(0x07, 0) && reads(0xF1, 0x7FFF));

    const uint8_t data[] = {0x02, 1, 2, 3}, unknown[] = {0x04};
    CHECK(gives(i2c_transfer(&(i2c_message_t){PART_ADDRESS, false, 4, data}, 1, answer), I2C_DATA_REFUSED, 0, 4));
    CHECK(gives(i2c_transfer(&(i2c_message_t){PART_ADDRESS, false, 1, unknown}, 1, answer), I2C_DATA_REFUSED, 0, 1));
    CHECK(gives(i2c_transfer(&(i2c_message_t){PART_ADDRESS + 1, false, 0, NULL}, 1, answer), I2C_NO_ADDRESS, 0, 0));
    CHECK(succeeds(i2c_transfer(&(i2c_message_t){PART_ADDRESS, false, 0, NULL}, 1, answer)));
}

static void test_failures(void) {
    part_init(&part);
    CHECK(succeeds(put(0xF2, 0xA501)) && gives(get(0x0F, 2), I2C_NO_ADDRESS, 0, 0) && reads(0x0F, 0x0117));

    // What isn't acknowledged isn't stored. One that is too short for the failure passes.
    CHECK(succeeds(put(0xF2, 0xA532)) && reads(0x02, 0x6000) && gives(put(0x02, 0x1234), I2C_DATA_REFUSED, 0, 3) && reads(0x02, 0x6000));
    CHECK(succeeds(put(0x02, 0x1234)) && reads(0x02, 0x1234));
    CHECK(succeeds(put(0xF2, 0xA512)) && gives(get(0x0F, 2), I2C_DATA_REFUSED, 0, 1) && reads(0x0F, 0x0117));

    // The board gives up after 10 ms. The next transfer waits for the rest of the 20 before it begins.
    CHECK(succeeds(put(0xF2, 0xA503)) && gives(get(0x0F, 2), I2C_CLOCK_HELD, 0, 1) && part.pulls_scl);
    CHECK(reads(0x0F, 0x0117) && !part.pulls_scl);

    // Also after the nine clocks that would free any other part.
    CHECK(succeeds(put(0xF2, 0xA504)) && gives(get(0x0F, 2), I2C_STUCK, 0, I2C_UNKNOWN_BYTE));
    pass(PART_PATIENCE - 100000);
    CHECK(gives(get(0x0F, 2), I2C_STUCK, 0, I2C_UNKNOWN_BYTE));
    pass(100000);
    CHECK(reads(0x0F, 0x0117));

    // Only from the STOP on, and forgotten when nothing comes.
    const uint8_t command[] = {0xF2, 0xA5, 0x01}, number[] = {0x0F};
    const i2c_message_t messages[] = {{PART_ADDRESS, false, 3, command}, {PART_ADDRESS, false, 1, number}, {PART_ADDRESS, true, 2, NULL}};
    CHECK(succeeds(i2c_transfer(messages, 3, answer)) && answer[1] == 0x17);
    pass(PART_PATIENCE);
    CHECK(reads(0x0F, 0x0117));

    // Without the mark, of another kind, and with a byte that isn't one.
    const uint16_t wrong[] = {0x0001, 0xA500, 0xA505, 0xA502, 0xA511, 0xA542};
    for (int i = 0; i < 6; i++) CHECK(gives(put(0xF2, wrong[i]), I2C_DATA_REFUSED, 0, 3) && reads(0x0F, 0x0117));
}

int main(void) {
    for (pace = 1; pace <= 3; pace++) {
        // Also where the clock of the part starts again from 0.
        now = pace == 1 ? UINT32_MAX - 1000000 : 0;
        test_registers();
        test_failures();
    }
    puts("The test part's tests passed.");
}
