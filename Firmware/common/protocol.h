// The messages between the Mac and the board (docs/30, chapter 5).
#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include "frame.h"

#define BOARD_ID_SIZE 8
// How long the board waits for a request before it takes the Mac for gone, in milliseconds.
#define SESSION_TIMEOUT 1000
// What protocol_notice says takes no more than this over USB.
#define NOTICE_MAX_WIRE 32

typedef struct {
    uint8_t kind;          // 2: RP2040-Zero. 1 is taken by a development board.
    uint8_t id[BOARD_ID_SIZE];
    uint8_t inputs;        // How many lines there are between the parts and the guest.
    uint8_t outputs;       // A bit for each of them that the guest may drive.
} board_t;

// Carries out a request and writes the body of the reply, which has room for FRAME_MAX_BODY.
// Returns its length, or 0 when there is nothing to say. `now` is in milliseconds.
size_t protocol_answer(const board_t *board, const uint8_t *request, size_t length, uint32_t now, uint8_t *reply);

// Writes the body of what the Mac should know without having asked, if there is anything: the
// lines after HELLO and PING, and their changes, at most once a millisecond. Returns its length, or 0.
size_t protocol_notice(const board_t *board, uint32_t now, uint8_t *notice);

// Ends the session, and lets go of all lines, when the Mac hasn't asked for anything for too long.
// Call it often.
void protocol_check_time(uint32_t now);

// The Mac closed the port or is gone, without a GOODBYE.
void protocol_end_session(void);
