// Runs on the Mac: the frames, the protocol, the I2C with the bus of bus.c, the lines and the LED.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "bus.h"
#include "frame.h"
#include "i2c.h"
#include "inputs.h"
#include "led.h"
#include "protocol.h"
#include "status.h"

#define CHECK(condition) \
    do { \
        if (!(condition)) { \
            fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #condition); \
            exit(1); \
        } \
    } while (0)

typedef struct {
    char name[32];
    uint8_t body[FRAME_MAX_BODY], wire[FRAME_MAX_WIRE];
    size_t body_length, wire_length;
} vector_t;

#define MAX_VECTORS 21
static vector_t vectors[MAX_VECTORS];
static int vector_count;

static const board_t board = {2, {0x11, 0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18}, 0, 0};

static size_t parse_hex(const char *text, uint8_t *bytes, size_t room) {
    const size_t length = strlen(text) / 2;
    CHECK(length <= room);
    for (size_t i = 0; i < length; i++) {
        unsigned value;
        CHECK(sscanf(text + 2 * i, "%2x", &value) == 1);
        bytes[i] = (uint8_t)value;
    }
    return length;
}

static void load(const char *path) {
    FILE *file = fopen(path, "r");
    CHECK(file != NULL);
    static char line[4096], body[2048], wire[2048];
    while (fgets(line, sizeof line, file)) {
        if (line[0] == '#') continue;
        CHECK(vector_count < MAX_VECTORS);
        vector_t *vector = &vectors[vector_count++];
        CHECK(sscanf(line, "%31s %2047s %2047s", vector->name, body, wire) == 3);
        vector->body_length = parse_hex(body, vector->body, sizeof vector->body);
        vector->wire_length = parse_hex(wire, vector->wire, sizeof vector->wire);
    }
    fclose(file);
}

static const vector_t *find(const char *name) {
    for (int i = 0; i < vector_count; i++) {
        if (strcmp(vectors[i].name, name) == 0) return &vectors[i];
    }
    CHECK(!"no such vector");
    return NULL;
}

static bool completes(frame_decoder_t *decoder, const uint8_t *wire, size_t length, const vector_t *vector) {
    size_t body = 0;
    for (size_t i = 0; i < length; i++) {
        body = frame_receive(decoder, wire[i]);
        if (i + 1 < length) CHECK(body == 0);
    }
    return body == vector->body_length && memcmp(decoder->bytes, vector->body, body) == 0;
}

static void test_frames(void) {
    static frame_decoder_t decoder;
    uint8_t wire[FRAME_MAX_WIRE];
    for (int i = 0; i < vector_count; i++) {
        const vector_t *vector = &vectors[i];
        CHECK(frame_encode(vector->body, vector->body_length, wire) == vector->wire_length);
        CHECK(memcmp(wire, vector->wire, vector->wire_length) == 0);
        CHECK(completes(&decoder, wire, vector->wire_length, vector));
        // Any one byte damaged, lost or made a delimiter: nothing, and the next frame is fine.
        for (size_t at = 0; at + 1 < vector->wire_length; at++) {
            for (int damage = 0; damage < 3; damage++) {
                for (size_t j = 0; j < vector->wire_length; j++) {
                    uint8_t byte = vector->wire[j];
                    if (j == at && damage == 1) continue;
                    if (j == at) byte = damage == 0 ? byte ^ 0x10 : 0;
                    CHECK(frame_receive(&decoder, byte) == 0);
                }
                frame_receive(&decoder, 0);
                CHECK(completes(&decoder, vector->wire, vector->wire_length, vector));
            }
        }
    }
    // Something much longer than a frame, and empty frames.
    for (int i = 0; i < 5000; i++) CHECK(frame_receive(&decoder, 0x55) == 0);
    for (int i = 0; i < 3; i++) CHECK(frame_receive(&decoder, 0) == 0);
    CHECK(completes(&decoder, vectors[0].wire, vectors[0].wire_length, &vectors[0]));
}

// Every length: the blocks of 254 bytes are where COBS goes wrong.
static void test_lengths(void) {
    static frame_decoder_t decoder;
    static vector_t vector;
    for (int fill = 0; fill < 2; fill++) {
        for (vector.body_length = 1; vector.body_length <= FRAME_MAX_BODY; vector.body_length++) {
            memset(vector.body, fill, vector.body_length);
            const size_t length = frame_encode(vector.body, vector.body_length, vector.wire);
            CHECK(length <= FRAME_MAX_WIRE);
            CHECK(completes(&decoder, vector.wire, length, &vector));
        }
    }
}

static uint8_t reply[FRAME_MAX_BODY];
static uint32_t now = 5000;

static bool answers(const char *request, const char *expected) {
    const vector_t *asked = find(request), *wanted = find(expected);
    return protocol_answer(&board, asked->body, asked->body_length, now, reply) == wanted->body_length &&
           memcmp(reply, wanted->body, wanted->body_length) == 0;
}

// The status of the reply to a request with this payload, or -1 without one.
static int ask_board(const board_t *asked, uint8_t type, uint32_t session, uint32_t sequence, const char *payload) {
    uint8_t request[FRAME_MAX_BODY] = {1, type};
    memcpy(request + 2, &session, 4);
    memcpy(request + 6, &sequence, 4);
    const size_t length = 10 + parse_hex(payload, request + 10, sizeof request - 10);
    return protocol_answer(asked, request, length, now, reply) == 0 ? -1 : reply[10];
}

static int ask(uint8_t type, uint32_t session, uint32_t sequence, const char *payload) {
    return ask_board(&board, type, session, sequence, payload);
}

// What the LED tells.
static bool shows(status_link_t link, status_outcome_t outcome) {
    return status_get()->link == link && status_get()->outcome == outcome;
}

static void test_protocol(void) {
    const uint32_t session = 0x04030201;
    bus_reset((bus_fault_t){0});
    CHECK(ask(0x10, session, 2, "016b010100") == 0x09);  // before HELLO
    CHECK(ask(0x10, 0, 2, "016b010100") == 0x09);
    CHECK(ask(0x01, 0, 1, "") == 0x09);
    CHECK(bus_log[0] == 0);
    CHECK(shows(STATUS_WAITING, STATUS_NO_TRANSFER));
    CHECK(answers("hello", "hello-reply"));
    CHECK(shows(STATUS_IN_USE, STATUS_NO_TRANSFER));
    CHECK(answers("read-id", "read-id-reply"));
    CHECK(strcmp(bus_log, "Sd6+00+Sd7+05-P") == 0);
    CHECK(shows(STATUS_IN_USE, STATUS_SUCCEEDED));
    CHECK(!status_get()->is_old);

    const uint32_t version = status_get()->version;
    bus_reset((bus_fault_t){0});
    CHECK(ask(0x10, session, 2, "016b010100") == 0x09);  // the same again
    CHECK(ask(0x01, session, 1, "") == 0x09);            // HELLO again
    CHECK(ask(0x10, session, 2, "016b010100") == 0x09);
    CHECK(ask(0x10, session + 1, 3, "016b010100") == 0x09);
    CHECK(ask(0x10, session, 3, "") == 0x01);
    CHECK(ask(0x10, session, 4, "00") == 0x01);
    CHECK(ask(0x10, session, 5, "016b0101") == 0x01);
    CHECK(ask(0x10, session, 6, "016b010100ff") == 0x01);
    CHECK(ask(0x10, session, 7, "016b000300aabb") == 0x01);
    CHECK(ask(0x10, session, 8, "0180010100") == 0x01);
    CHECK(ask(0x10, session, 9, "016b020100") == 0x01);
    CHECK(ask(0x10, session, 10, "016b010102") == 0x02);           // 513 bytes
    CHECK(ask(0x10, session, 11, "11") == 0x02);                   // 17 messages
    CHECK(ask(0x10, session, 12, "026b000100006b010000") == 0x02);  // a read of nothing
    // None of these got as far as the bus, or the LED.
    CHECK(bus_log[0] == 0 && status_get()->version == version);
    CHECK(ask(0x10, session, 15, "016b010002") == 0x00);  // 512 bytes

    // What was read before the message that failed comes back, and only that.
    CHECK(ask(0x10, session, 16, "036b0101006b01010048010100") == 0x03);
    CHECK(reply[11] == 2 && reply[12] == 0 && reply[13] == 0);
    CHECK(shows(STATUS_IN_USE, STATUS_PART_FAILED));

    // What a fault of the Mac's did to a transfer: only the LED takes note of it.
    bus_reset((bus_fault_t){0});
    CHECK(answers("strike", "strike-reply"));
    CHECK(shows(STATUS_IN_USE, STATUS_NOT_SENT));
    CHECK(ask(0x11, session, 19, "024803") == 0x00);
    CHECK(shows(STATUS_IN_USE, STATUS_ALTERED));
    CHECK(ask(0x11, session, 20, "016b") == 0x01 && ask(0x11, session, 21, "016b0100") == 0x01);
    CHECK(ask(0x11, session, 22, "006b01") == 0x01 && ask(0x11, session, 23, "036b01") == 0x01);
    CHECK(ask(0x11, session, 24, "018001") == 0x01);
    CHECK(ask(0x11, session, 25, "016b00") == 0x01 && ask(0x11, session, 26, "016b04") == 0x01);
    CHECK(ask(0x11, session + 1, 27, "016b01") == 0x09);
    CHECK(shows(STATUS_IN_USE, STATUS_ALTERED) && bus_log[0] == 0);

    CHECK(ask(0x3F, session, 17, "") == -1);
    CHECK(ask(0x02, session, 17, "00") == -1);
    const uint8_t other_version[] = {2, 1, 1, 0, 0, 0, 1, 0, 0, 0};
    CHECK(protocol_answer(&board, other_version, sizeof other_version, now, reply) == 0);
    CHECK(protocol_answer(&board, other_version, 9, now, reply) == 0);

    // What a development board uses isn't understood.
    CHECK(ask(0x12, session, 17, "000000000000") == -1);
    const uint8_t hello[] = {1, 0x01, 9, 0, 0, 0, 1, 0, 0, 0};
    CHECK(protocol_answer(&board, hello, sizeof hello, now, reply) == 33 && reply[11] == 3 && reply[32] == 0);
}

// How a session ends.
static void test_sessions(void) {
    protocol_end_session();
    CHECK(ask(0x02, 7, 1, "") == 0x09);
    CHECK(answers("hello", "hello-reply"));
    // A HELLO that is refused doesn't end the session.
    CHECK(ask(0x01, 7, 0, "") == 0x09);
    CHECK(ask(0x01, 0, 9, "") == 0x09);
    CHECK(answers("ping", "ping-reply"));
    CHECK(shows(STATUS_IN_USE, STATUS_NO_TRANSFER));
    CHECK(answers("goodbye", "goodbye-reply"));
    CHECK(shows(STATUS_WAITING, STATUS_NO_TRANSFER));
    CHECK(ask(0x10, 0x04030201, 8, "016b010100") == 0x09);
    // Nobody to lose.
    protocol_end_session();
    CHECK(shows(STATUS_WAITING, STATUS_NO_TRANSFER));

    // 1 second without a request, also when the clock wraps around.
    now = UINT32_MAX - 500;
    CHECK(ask(0x01, 7, 1, "") == 0x00);
    now += 999;
    protocol_check_time(now);
    CHECK(ask(0x02, 7, 2, "") == 0x00);
    now += 999;
    CHECK(ask(0x02, 7, 3, "") == 0x00);
    now += 1000;
    CHECK(ask(0x02, 7, 4, "") == 0x09);
    CHECK(shows(STATUS_LOST, STATUS_NO_TRANSFER));
    CHECK(ask(0x01, 8, 1, "") == 0x00);
    CHECK(ask(0x10, 8, 2, "016b010100") == 0x00);
    CHECK(shows(STATUS_IN_USE, STATUS_SUCCEEDED));
    now += 1000;
    protocol_check_time(now);
    CHECK(ask(0x10, 8, 3, "016b010100") == 0x09);
    CHECK(shows(STATUS_LOST, STATUS_NO_TRANSFER));
    // The port was closed.
    CHECK(ask(0x01, 9, 1, "") == 0x00);
    protocol_end_session();
    CHECK(shows(STATUS_LOST, STATUS_NO_TRANSFER));
    CHECK(ask(0x02, 9, 2, "") == 0x09);
}

// What is shown when transfers follow each other.
static void test_status(void) {
    const status_outcome_t read = STATUS_SUCCEEDED, unsent = STATUS_NOT_SENT;
    const status_outcome_t altered = STATUS_ALTERED, failed = STATUS_PART_FAILED;
    status_connected();
    const uint32_t version = status_get()->version;
    status_transfer(read, 100);
    status_transfer(read, 200);
    CHECK(status_get()->version == version + 2 && !status_get()->is_old);
    // It gets old, once.
    status_check_time(200 + STATUS_HOLD - 1);
    CHECK(!status_get()->is_old && status_get()->version == version + 2);
    status_check_time(200 + STATUS_HOLD);
    status_check_time(200 + STATUS_HOLD + 1);
    CHECK(shows(STATUS_IN_USE, STATUS_SUCCEEDED) && status_get()->is_old && status_get()->version == version + 3);

    // One that the Mac made fail stays for its time, whatever succeeds meanwhile. Then the last
    // of those is shown, for the rest of its own time.
    status_transfer(unsent, 5000);
    status_transfer(read, 5100);
    status_transfer(read, 5000 + STATUS_HOLD - 1);
    CHECK(shows(STATUS_IN_USE, STATUS_NOT_SENT) && !status_get()->is_old);
    status_check_time(5000 + STATUS_HOLD);
    CHECK(shows(STATUS_IN_USE, STATUS_SUCCEEDED) && !status_get()->is_old);
    status_check_time(5000 + 2 * STATUS_HOLD - 2);
    CHECK(!status_get()->is_old);
    status_check_time(5000 + 2 * STATUS_HOLD - 1);
    CHECK(shows(STATUS_IN_USE, STATUS_SUCCEEDED) && status_get()->is_old);

    // Without a success meanwhile it gets old, and the next success is shown at once.
    status_transfer(failed, 10000);
    status_check_time(10000 + STATUS_HOLD);
    CHECK(shows(STATUS_IN_USE, STATUS_PART_FAILED) && status_get()->is_old);
    status_transfer(read, 10000 + STATUS_HOLD);
    CHECK(shows(STATUS_IN_USE, STATUS_SUCCEEDED) && !status_get()->is_old);
    // Which a transfer finds out by itself.
    status_transfer(unsent, 15000);
    status_transfer(read, 15000 + STATUS_HOLD);
    CHECK(shows(STATUS_IN_USE, STATUS_SUCCEEDED));
    // Another that didn't go well needn't wait, and the success before it is forgotten.
    status_transfer(altered, 20000);
    status_transfer(read, 20050);
    status_transfer(failed, 20100);
    CHECK(shows(STATUS_IN_USE, STATUS_PART_FAILED));
    status_check_time(20100 + STATUS_HOLD);
    CHECK(shows(STATUS_IN_USE, STATUS_PART_FAILED) && status_get()->is_old);

    // Also when the clock wraps round.
    status_transfer(unsent, UINT32_MAX - 10);
    status_transfer(read, 20);
    status_check_time(STATUS_HOLD - 12);
    CHECK(shows(STATUS_IN_USE, STATUS_NOT_SENT) && !status_get()->is_old);
    status_check_time(STATUS_HOLD - 11);
    CHECK(shows(STATUS_IN_USE, STATUS_SUCCEEDED) && !status_get()->is_old);

    // Nothing of it is left for the next Mac.
    status_transfer(unsent, 30000);
    status_transfer(read, 30001);
    status_disconnected(true);
    CHECK(shows(STATUS_WAITING, STATUS_NO_TRANSFER) && status_get()->version > version);
    status_connected();
    status_check_time(30000 + STATUS_HOLD);
    CHECK(shows(STATUS_IN_USE, STATUS_NO_TRANSFER) && !status_get()->is_old);
}

static bool gives(i2c_result_t result, i2c_status_t status, uint8_t message, uint16_t byte) {
    if (result.status == status && result.message == message && result.byte == byte && bus_is_free()) return true;
    fprintf(stderr, "status %d, message %d, byte %d, log %s\n", result.status, result.message, result.byte, bus_log);
    return false;
}

static void test_i2c(void) {
    uint8_t read[4] = {0};
    const uint8_t data[] = {0x10, 0xA5, 0x5A}, again[] = {0x10};
    const i2c_message_t write = {0x6B, false, 3, data}, point = {0x6B, false, 1, again}, get = {0x6B, true, 2, NULL};
    const i2c_message_t probe = {0x6B, false, 0, NULL}, nobody = {0x48, false, 1, data};

    bus_reset((bus_fault_t){0});
    CHECK(gives(i2c_transfer((i2c_message_t[]){write, point, get}, 3, read), I2C_OK, I2C_NO_MESSAGE, I2C_UNKNOWN_BYTE));
    CHECK(read[0] == 0xA5 && read[1] == 0x5A);
    CHECK(strcmp(bus_log, "Sd6+10+a5+5a+Sd6+10+Sd7+a5+5a-P") == 0);

    bus_reset((bus_fault_t){0});
    CHECK(gives(i2c_transfer(&probe, 1, read), I2C_OK, I2C_NO_MESSAGE, I2C_UNKNOWN_BYTE));
    CHECK(strcmp(bus_log, "Sd6+P") == 0);

    bus_reset((bus_fault_t){0});
    CHECK(gives(i2c_transfer((i2c_message_t[]){probe, nobody}, 2, read), I2C_NO_ADDRESS, 1, 0));
    CHECK(strcmp(bus_log, "Sd6+S90-P") == 0);

    bus_reset((bus_fault_t){.refuse_byte = 2});
    CHECK(gives(i2c_transfer(&write, 1, read), I2C_DATA_REFUSED, 0, 2));
    CHECK(strcmp(bus_log, "Sd6+10+a5-P") == 0);

    // SDA is low when it should be high: in a byte that is written, and at the STOP.
    bus_reset((bus_fault_t){.spoiled_byte = 2});
    CHECK(gives(i2c_transfer(&write, 1, read), I2C_STUCK, 0, 2));
    bus_reset((bus_fault_t){.sda_low_from_byte = 3});
    CHECK(gives(i2c_transfer(&write, 1, read), I2C_STUCK, 0, I2C_UNKNOWN_BYTE));

    // The part holds the clock: for a while, and for too long.
    bus_reset((bus_fault_t){.hold_byte = 1, .hold_time = 5000});
    CHECK(gives(i2c_transfer((i2c_message_t[]){point, get}, 2, read), I2C_OK, I2C_NO_MESSAGE, I2C_UNKNOWN_BYTE));
    bus_reset((bus_fault_t){.hold_byte = 1, .hold_time = 20000});
    CHECK(gives(i2c_transfer(&write, 1, read), I2C_CLOCK_HELD, 0, 2));
    // After the last byte: whether it was carried out is unknown.
    bus_reset((bus_fault_t){.hold_byte = 3, .hold_time = 20000});
    CHECK(gives(i2c_transfer(&write, 1, read), I2C_CLOCK_HELD, 0, I2C_UNKNOWN_BYTE));

    // A read that ended in the middle of any byte doesn't disturb the next transfer.
    for (int byte = 0; byte < 256; byte++) {
        bus_reset((bus_fault_t){.hold_byte = 1, .hold_time = 15000});
        bus_registers[0x11] = (uint8_t)byte;
        CHECK(gives(i2c_transfer((i2c_message_t[]){probe, get}, 2, read), I2C_CLOCK_HELD, 1, 2));
        bus_fault = (bus_fault_t){0};
        CHECK(gives(i2c_transfer((i2c_message_t[]){point, get}, 2, read), I2C_OK, I2C_NO_MESSAGE, I2C_UNKNOWN_BYTE));
        CHECK(read[1] == byte);
    }

    // Each message is held for 9 ms, so the twelfth is past 100 ms.
    i2c_message_t many[16];
    for (int i = 0; i < 16; i++) many[i] = probe;
    bus_reset((bus_fault_t){.hold_byte = 0, .hold_time = 9000});
    const i2c_result_t late = i2c_transfer(many, 16, read);
    CHECK(late.status == I2C_TIMED_OUT && late.message == 11 && bus_is_free());

    // Nine clocks free SDA at most.
    for (int clocks = 1; clocks <= 9; clocks++) {
        bus_reset((bus_fault_t){.sda_stuck_clocks = clocks});
        CHECK(gives(i2c_transfer(&probe, 1, read), I2C_OK, I2C_NO_MESSAGE, I2C_UNKNOWN_BYTE));
    }
    bus_reset((bus_fault_t){.sda_stuck_clocks = 1000});
    CHECK(gives(i2c_transfer(&probe, 1, read), I2C_STUCK, 0, I2C_UNKNOWN_BYTE));
    bus_reset((bus_fault_t){.scl_stuck = true});
    CHECK(gives(i2c_transfer(&probe, 1, read), I2C_STUCK, 0, I2C_UNKNOWN_BYTE));
    CHECK(bus_log[0] == 0);
}

static bool pins[MAX_INPUTS];
// The lines that are outputs, and how often one was let go of.
static bool is_driven[MAX_INPUTS];
static int releases;
bool line_pin_is_high(int line) { return pins[line]; }
uint32_t line_pins_lock(void) { return 0; }
void line_pins_unlock(uint32_t state) { (void)state; }

// Line 3 is wired to line 2, and both are low when nobody drives them.
static void set_pin(int line, bool high) {
    if (pins[line] != high) inputs_changed(line, high, !high, high);
    pins[line] = high;
    if (line == 2) set_pin(3, high);
}
void line_pin_drive(int line, bool high) {
    is_driven[line] = true;
    set_pin(line, high);
}
void line_pin_release(int line) {
    is_driven[line] = false;
    releases++;
    set_pin(line, false);
}
void line_pins_settle(void) {}

static bool notices(const board_t *asked, const char *expected) {
    const size_t length = protocol_notice(asked, now, reply);
    if (expected == NULL) return length == 0;
    const vector_t *wanted = find(expected);
    return length == wanted->body_length && memcmp(reply, wanted->body, length) == 0;
}

static void test_inputs(void) {
    // What the interrupt sees, and the edges it stands for.
    static const struct { bool was, rose, fell, is; int edges; } cases[] = {
        {0, 1, 0, 1, 1}, {1, 0, 1, 0, 1},  // an edge
        {0, 1, 1, 0, 2}, {1, 1, 1, 1, 2},  // a pulse that is over
        {0, 1, 0, 0, 2}, {1, 0, 1, 1, 2},  // one that ended after the interrupt began,
        {0, 0, 1, 0, 0}, {1, 1, 0, 1, 0},  // and the interrupt for its end
        {0, 1, 1, 1, 1}, {1, 1, 1, 0, 1},  // it bounced: at least one
    };
    input_t taken[MAX_INPUTS];
    for (size_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        pins[1] = cases[i].was;
        inputs_begin(2);
        inputs_changed(1, cases[i].rose, cases[i].fell, cases[i].is);
        CHECK(inputs_take(2, taken) == (cases[i].edges > 0));
        CHECK(taken[1].is_high == cases[i].is && taken[1].edges == cases[i].edges && taken[0].edges == 0);
        CHECK(!inputs_take(2, taken) && taken[1].is_high == cases[i].is);
    }

    board_t wired = board;
    wired.inputs = 2;
    protocol_end_session();
    pins[0] = false;
    pins[1] = true;
    CHECK(notices(&wired, NULL));  // nobody to tell
    CHECK(ask_board(&wired, 0x01, 0x04030201, 1, "") == 0x00);
    CHECK(reply[21] == 7);
    CHECK(notices(&wired, "inputs-first"));
    inputs_changed(0, true, false, true);
    for (int i = 0; i < 70001; i++) inputs_changed(1, true, true, true);
    CHECK(notices(&wired, NULL));  // too soon
    now++;
    CHECK(notices(&wired, "inputs-changed"));
    now++;
    CHECK(notices(&wired, NULL));
    // The levels again.
    CHECK(ask_board(&wired, 0x02, 0x04030201, 2, "") == 0x00);
    CHECK(protocol_notice(&wired, now, reply) == 17 && reply[11] == 1 && reply[12] == 0 && reply[14] == 1 && reply[15] == 0);
    CHECK(notices(&wired, NULL));
    // The next session begins with the lines as they are.
    inputs_changed(0, false, true, false);
    CHECK(ask_board(&wired, 0x01, 9, 1, "") == 0x00);
    CHECK(protocol_notice(&wired, now, reply) == 17 && reply[11] == 0 && reply[12] == 0);
    CHECK(ask_board(&wired, 0x01, 10, 1, "") == 0x00);
    CHECK(protocol_notice(&board, now, reply) == 0);  // a board without inputs
    CHECK(find("inputs-changed")->wire_length <= NOTICE_MAX_WIRE);
}

static bool drives_nothing(void) {
    for (int i = 0; i < MAX_INPUTS; i++) {
        if (is_driven[i]) return false;
    }
    return true;
}

// The lines that the guest drives, and everything that ends that.
static void test_outputs(void) {
    board_t zero = board;
    zero.inputs = 4;
    zero.outputs = 0x5;
    protocol_end_session();
    memset(pins, 0, sizeof pins);
    CHECK(ask_board(&zero, 0x13, 0x04030201, 1, "0202") == 0x09 && drives_nothing());  // before HELLO
    CHECK(ask_board(&zero, 0x01, 0x04030201, 1, "") == 0x00 && reply[21] == 0x17);
    now++;
    CHECK(protocol_notice(&zero, now, reply) == 23);

    // High: the answer already has the other end of the wire, and nobody is told of that twice.
    const vector_t *asked = find("drive");
    CHECK(protocol_answer(&zero, asked->body, asked->body_length, now, reply) == find("drive-reply")->body_length);
    CHECK(memcmp(reply, find("drive-reply")->body, find("drive-reply")->body_length) == 0);
    CHECK(is_driven[2] && !is_driven[0]);
    now++;
    CHECK(notices(&zero, NULL));
    // Low, which isn't the same as letting go.
    CHECK(ask_board(&zero, 0x13, 0x04030201, 21, "0201") == 0x00 && is_driven[2] && !pins[2]);
    CHECK(reply[11] == 4 && reply[18] == 0 && reply[19] == 1 && reply[21] == 0 && reply[22] == 1);
    CHECK(ask_board(&zero, 0x13, 0x04030201, 22, "0202") == 0x00);
    CHECK(ask_board(&zero, 0x13, 0x04030201, 23, "0200") == 0x00 && drives_nothing() && !pins[3]);
    // Not a line that a part may drive, nor one that there isn't, nor what isn't understood.
    CHECK(ask_board(&zero, 0x13, 0x04030201, 24, "0102") == 0x02 && ask_board(&zero, 0x13, 0x04030201, 25, "0302") == 0x02);
    CHECK(ask_board(&zero, 0x13, 0x04030201, 26, "0402") == 0x02 && ask_board(&zero, 0x13, 0x04030201, 27, "ff02") == 0x02);
    CHECK(ask_board(&zero, 0x13, 0x04030201, 28, "0203") == 0x01 && ask_board(&zero, 0x13, 0x04030201, 29, "02") == 0x01);
    CHECK(ask_board(&zero, 0x13, 0x04030201, 30, "020200") == 0x01);
    CHECK(ask_board(&zero, 0x13, 0x04030202, 31, "0202") == 0x09 && ask_board(&zero, 0x13, 0x04030201, 30, "0202") == 0x09);
    CHECK(drives_nothing());

    // GOODBYE, the port that is closed, a second without a request, and another Mac.
    for (uint32_t end = 0; end < 4; end++) {
        const uint32_t session = 100 + end;
        CHECK(ask_board(&zero, 0x01, session, 1, "") == 0x00);
        CHECK(ask_board(&zero, 0x13, session, 2, "0002") == 0x00 && ask_board(&zero, 0x13, session, 3, "0202") == 0x00);
        CHECK(is_driven[0] && is_driven[2] && pins[3]);
        releases = 0;
        if (end == 0) CHECK(ask_board(&zero, 0x03, session, 4, "") == 0x00);
        if (end == 1) protocol_end_session();
        if (end == 2) {
            now += SESSION_TIMEOUT - 1;
            protocol_check_time(now);
            CHECK(is_driven[0] && is_driven[2]);
            now++;
            protocol_check_time(now);
        }
        if (end == 3) CHECK(ask_board(&zero, 0x01, 200, 1, "") == 0x00);
        CHECK(drives_nothing() && releases == 2);
        CHECK(ask_board(&zero, 0x13, session, 5, "0202") == 0x09 && drives_nothing());
    }
    // What the next Mac hears first is the lines without the last one's outputs, and no edge.
    now++;
    CHECK(protocol_notice(&zero, now, reply) == 23);
    for (int i = 11; i < 23; i++) CHECK(reply[i] == 0);
    CHECK(find("inputs-most")->wire_length <= NOTICE_MAX_WIRE);
    protocol_end_session();
}

// The LED: `color` from `from` until just before `until`, dim for a moment each second.
static void expect_color(led_t *led, uint32_t color, uint32_t from, uint32_t until) {
    for (uint32_t now = from; now < until; now += 10) CHECK(led_color(led, status_get(), now) == (now % 1000 < 50 ? color / 8 : color));
}

static void test_led(void) {
    led_t led = {0};
    const status_outcome_t good = STATUS_SUCCEEDED, bad = STATUS_PART_FAILED;
    status_disconnected(true);
    expect_color(&led, LED_BLUE, 10000, 11000);
    status_connected();
    expect_color(&led, LED_GREEN, 11000, 11100);

    // Many that go well are flashes, not a steady light.
    for (uint32_t now = 11100; now < 11500; now += 10) {
        status_transfer(good, now);
        CHECK(led_color(&led, status_get(), now) == ((now - 11100) / 100 % 2 == 0 ? LED_CYAN : LED_GREEN));
    }
    // A failure is there at once, and what goes well meanwhile doesn't end it.
    status_transfer(bad, 11500);
    status_transfer(good, 11510);
    expect_color(&led, LED_RED, 11500, 12000);
    expect_color(&led, LED_GREEN, 12000, 12400);
    // Another one is as long again.
    status_transfer(bad, 13100);
    expect_color(&led, LED_RED, 13100, 13400);
    status_transfer(bad, 13400);
    expect_color(&led, LED_RED, 13400, 13900);
    status_transfer(STATUS_NOT_SENT, 13900);
    expect_color(&led, LED_PURPLE, 13900, 14400);
    // The Mac tells that it changed an answer after the transfer went well.
    status_transfer(STATUS_ALTERED, 15100);
    expect_color(&led, LED_CYAN, 15100, 15350);
    expect_color(&led, LED_PURPLE, 15350, 15850);
    status_check_time(17000);  // It is old, which is nothing new.
    expect_color(&led, LED_GREEN, 17050, 18000);

    // Without a pause between them, purple is still there, and so is the beat.
    int purple = 0, dim = 0;
    for (uint32_t now = 18000; now < 20000; now += 10) {
        if (now % 50 == 0) status_transfer(STATUS_ALTERED, now);
        const uint32_t color = led_color(&led, status_get(), now);
        purple += color == LED_PURPLE;
        dim += color == LED_CYAN / 8 || color == LED_PURPLE / 8 || color == LED_GREEN / 8;
    }
    CHECK(purple > 100 && dim == 10);

    // The connection counts more than any transfer.
    status_transfer(bad, 20000);
    expect_color(&led, LED_RED, 20000, 20100);
    status_disconnected(false);
    expect_color(&led, LED_RED, 20100, 20250);
    expect_color(&led, LED_OFF, 20250, 20500);
    expect_color(&led, LED_RED, 20500, 20750);
    status_connected();
    expect_color(&led, LED_GREEN, 20750, 21000);
}

int main(int count, char **arguments) {
    CHECK(count == 2);
    load(arguments[1]);
    test_frames();
    test_lengths();
    test_i2c();
    test_protocol();
    test_sessions();
    test_status();
    test_inputs();
    test_outputs();
    test_led();
    puts("The firmware's tests passed.");
}
