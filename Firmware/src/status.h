// What the board's LED tells (docs/30, chapter 5): whether a Mac uses the board, and what
// became of the last transfer.
#pragma once

#include <stdbool.h>
#include <stdint.h>

// How long a transfer is new, in milliseconds. One that failed, or that the Mac changed, is shown
// that long whatever succeeds meanwhile.
#define STATUS_HOLD 1000

typedef enum {
    STATUS_WAITING,  // No Mac uses the board.
    STATUS_IN_USE,
    STATUS_LOST,     // The Mac that used it is gone without a goodbye.
} status_link_t;

typedef enum {
    STATUS_NO_TRANSFER,
    STATUS_SUCCEEDED,
    STATUS_PART_FAILED,  // A part didn't answer, or a line of the bus is held.
    STATUS_NOT_SENT,     // The Mac made it fail; no part got it.
    STATUS_ALTERED,      // The part answered; the Mac gave the guest something else.
} status_outcome_t;

typedef struct {
    status_link_t link;
    // Of the transfer to show: the last, or one that failed or that the Mac changed while that is new.
    status_outcome_t outcome;
    bool is_old;
    // Another for each change, so that nobody need compare the rest.
    uint32_t version;
} status_t;

const status_t *status_get(void);

// A Mac has begun to use the board. What was before doesn't count any more.
void status_connected(void);

// It is done, or it is gone.
void status_disconnected(bool said_goodbye);

void status_transfer(status_outcome_t outcome, uint32_t now);

// Transfers get old. Call it often.
void status_check_time(uint32_t now);
