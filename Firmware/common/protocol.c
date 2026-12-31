#include "protocol.h"

#include <string.h>

#include "i2c.h"
#include "inputs.h"
#include "line_pins.h"
#include "status.h"

#define MAJOR 1
#define MINOR 3
// Major version, type, session (4 bytes), sequence (4 bytes). Numbers are little-endian.
#define HEADER_SIZE 10

enum {
    HELLO = 0x01, PING = 0x02, GOODBYE = 0x03, I2C_TRANSFER = 0x10, STRIKE = 0x11, DRIVE = 0x13,
    // What the board says without being asked.
    INPUTS = 0x20,
    // 0x12 and 0x21 are taken: a development board uses them, with bit 3 of the features.
    REPLY = 0x80,
};
// The outputs since minor version 3.
enum { FEATURE_I2C = 1 << 0, FEATURE_INPUTS = 1 << 1, FEATURE_STRIKES = 1 << 2, FEATURE_OUTPUTS = 1 << 4 };
// Besides those of i2c_status_t.
enum { OK = 0x00, MALFORMED = 0x01, WRONG_SESSION = 0x09 };

// The Mac picks a new one each time it opens the port. 0: none.
static uint32_t session;
static uint32_t last_sequence;
static uint32_t last_request;  // when
static bool is_due;            // Tell of the lines even if nothing changed.
static uint32_t last_notice;   // when
static uint8_t driven;         // A bit for each line that is an output now.

static uint32_t get32(const uint8_t *at) { return at[0] | at[1] << 8 | at[2] << 16 | (uint32_t)at[3] << 24; }

static uint8_t *put(uint8_t *at, uint32_t value, int size) {
    for (int i = 0; i < size; i++) *at++ = (uint8_t)(value >> 8 * i);
    return at;
}

static uint8_t *answer_hello(const board_t *board, uint8_t *at) {
    *at++ = OK;
    *at++ = MINOR;
    *at++ = board->kind;
    memcpy(at, board->id, BOARD_ID_SIZE);
    at += BOARD_ID_SIZE;
    at = put(at, FEATURE_I2C | FEATURE_STRIKES | (board->inputs > 0 ? FEATURE_INPUTS : 0) |
                     (board->outputs != 0 ? FEATURE_OUTPUTS : 0), 2);
    *at++ = I2C_MAX_MESSAGES;
    at = put(at, I2C_MAX_BYTES, 2);
    at = put(at, I2C_HZ, 4);
    at = put(at, SESSION_TIMEOUT, 2);
    // Since minor version 1. Not 0 on a board that passes on one address only.
    *at++ = 0;
    return at;
}

// The status that refuses the transfer, or OK.
static uint8_t parse_transfer(const uint8_t *at, size_t length, i2c_message_t *messages, uint8_t *count) {
    if (length < 1) return MALFORMED;
    const uint8_t *end = at + length;
    size_t bytes = 0;
    *count = *at++;
    if (*count == 0) return MALFORMED;
    if (*count > I2C_MAX_MESSAGES) return I2C_UNSUPPORTED;
    for (int i = 0; i < *count; i++) {
        if (end - at < 4 || at[0] > 0x7F || at[1] > 1) return MALFORMED;
        i2c_message_t *message = &messages[i];
        *message = (i2c_message_t){.address = at[0], .is_read = at[1], .length = at[2] | at[3] << 8, .data = at + 4};
        at += 4;
        bytes += message->length;
        if (message->is_read) continue;
        if (end - at < message->length) return MALFORMED;
        at += message->length;
    }
    if (at != end) return MALFORMED;
    return bytes > I2C_MAX_BYTES ? I2C_UNSUPPORTED : OK;
}

// For the LED: only what reached the bus.
static void show(i2c_status_t status, uint32_t now) {
    if (status != I2C_OK && (status < I2C_NO_ADDRESS || status > I2C_TIMED_OUT)) return;
    status_transfer(status == I2C_OK ? STATUS_SUCCEEDED : STATUS_PART_FAILED, now);
}

// What a fault of the Mac's did to a transfer: the kind, the part's address, and whether it
// was written to (1), read (2) or both. The board sees no transfer, or one that went well, so it
// is told, for its LED.
static uint8_t take_strike(const uint8_t *payload, size_t length, uint32_t now) {
    enum { NOT_SENT = 1, ALTERED = 2 };
    if (length != 3 || payload[0] < NOT_SENT || payload[0] > ALTERED || payload[1] > 0x7F || payload[2] < 1 || payload[2] > 3) {
        return MALFORMED;
    }
    status_transfer(payload[0] == NOT_SENT ? STATUS_NOT_SENT : STATUS_ALTERED, now);
    return OK;
}

// All lines, in the order of the board's pins. Whether any has changed since the last time.
static bool put_inputs(const board_t *board, uint8_t **at) {
    input_t inputs[MAX_INPUTS];
    const bool is_new = inputs_take(board->inputs, inputs);
    *(*at)++ = board->inputs;
    for (int i = 0; i < board->inputs; i++) {
        *(*at)++ = inputs[i].is_high;
        *at = put(*at, inputs[i].edges, 2);
    }
    return is_new;
}

// Lets go of a line (0), or drives it low (1) or high (2). The answer has the lines as they are
// then: another one may be wired to this one.
static uint8_t *answer_drive(const board_t *board, const uint8_t *payload, size_t length, uint8_t *at) {
    enum { RELEASE, LOW, HIGH };
    uint8_t status = OK;
    if (length != 2 || payload[1] > HIGH) {
        status = MALFORMED;
    } else if (payload[0] >= board->inputs || !(board->outputs >> payload[0] & 1)) {
        status = I2C_UNSUPPORTED;
    } else if (payload[1] == RELEASE) {
        line_pin_release(payload[0]);
        driven &= (uint8_t)~(1 << payload[0]);
    } else {
        line_pin_drive(payload[0], payload[1] == HIGH);
        driven |= (uint8_t)(1 << payload[0]);
    }
    *at++ = status;
    line_pins_settle();
    put_inputs(board, &at);
    return at;
}

static uint8_t *answer_transfer(const uint8_t *payload, size_t length, uint32_t now, uint8_t *at) {
    i2c_message_t messages[I2C_MAX_MESSAGES];
    uint8_t count;
    i2c_result_t result = {parse_transfer(payload, length, messages, &count), I2C_NO_MESSAGE, I2C_UNKNOWN_BYTE};
    uint8_t *read = at + 4;
    if (result.status == I2C_OK) {
        result = i2c_transfer(messages, count, read);
        show(result.status, now);
    }
    *at++ = result.status;
    *at++ = result.message;
    at = put(at, result.byte, 2);
    // What was read before the message that failed.
    const uint8_t done = result.status == I2C_OK ? count : result.message == I2C_NO_MESSAGE ? 0 : result.message;
    for (int i = 0; i < done; i++) at += messages[i].is_read ? messages[i].length : 0;
    return at;
}

// What a Mac asked for doesn't outlive its session.
static void let_go(void) {
    for (int i = 0; i < MAX_INPUTS; i++) {
        if (driven >> i & 1) line_pin_release(i);
    }
    driven = 0;
}

static void end_session(bool said_goodbye) {
    if (session == 0) return;
    session = 0;
    let_go();
    status_disconnected(said_goodbye);
}

void protocol_end_session(void) { end_session(false); }

void protocol_check_time(uint32_t now) {
    if (session != 0 && now - last_request >= SESSION_TIMEOUT) protocol_end_session();
}

size_t protocol_answer(const board_t *board, const uint8_t *request, size_t length, uint32_t now, uint8_t *reply) {
    if (length < HEADER_SIZE || request[0] != MAJOR) return 0;
    const uint8_t type = request[1], *payload = request + HEADER_SIZE;
    const uint32_t asked = get32(request + 2), sequence = get32(request + 6);
    const bool has_payload = type == I2C_TRANSFER || type == STRIKE || type == DRIVE;
    if (type != HELLO && type != PING && type != GOODBYE && !has_payload) return 0;
    if (!has_payload && length != HEADER_SIZE) return 0;

    memcpy(reply, request, HEADER_SIZE);
    reply[1] = type | REPLY;
    uint8_t *at = reply + HEADER_SIZE;
    protocol_check_time(now);
    if (type == HELLO && asked != session && asked != 0 && sequence != 0) {
        session = asked;
        last_sequence = 0;
        is_due = true;
        // The next Mac drives the lines anew.
        let_go();
        line_pins_settle();
        inputs_begin(board->inputs);
        status_connected();
    }
    if (asked != session || session == 0 || sequence <= last_sequence) {
        // Never carry out a request twice: it may write.
        *at++ = WRONG_SESSION;
        if (type == I2C_TRANSFER) {
            *at++ = I2C_NO_MESSAGE;
            at = put(at, I2C_UNKNOWN_BYTE, 2);
        }
        return (size_t)(at - reply);
    }
    last_sequence = sequence;
    last_request = now;
    switch (type) {
        case HELLO: at = answer_hello(board, at); break;
        case I2C_TRANSFER: at = answer_transfer(payload, length - HEADER_SIZE, now, at); break;
        case STRIKE: *at++ = take_strike(payload, length - HEADER_SIZE, now); break;
        case DRIVE: at = answer_drive(board, payload, length - HEADER_SIZE, at); break;
        // The levels again, in case the Mac missed a change.
        case PING: is_due = true; *at++ = OK; break;
        case GOODBYE: end_session(true);  // fall through
        default: *at++ = OK;
    }
    return (size_t)(at - reply);
}

size_t protocol_notice(const board_t *board, uint32_t now, uint8_t *notice) {
    if (session == 0 || board->inputs == 0 || (!is_due && now == last_notice)) return 0;
    uint8_t *at = notice;
    *at++ = MAJOR;
    *at++ = INPUTS | REPLY;
    at = put(at, session, 4);
    at = put(at, 0, 4);  // It answers no request.
    if (!put_inputs(board, &at) && !is_due) return 0;
    is_due = false;
    last_notice = now;
    return (size_t)(at - notice);
}
