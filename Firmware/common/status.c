#include "status.h"

static status_t status;
static uint32_t shown_at;  // when the transfer that is shown was
// One that went well while another was there to read. It is shown after that.
static bool has_later;
static uint32_t later_at;

const status_t *status_get(void) { return &status; }

static void begin(status_link_t link) {
    status = (status_t){.link = link, .version = status.version + 1};
    has_later = false;
}

void status_connected(void) { begin(STATUS_IN_USE); }

void status_disconnected(bool said_goodbye) { begin(said_goodbye ? STATUS_WAITING : STATUS_LOST); }

static void show(status_outcome_t outcome, uint32_t at) {
    status.outcome = outcome;
    status.is_old = false;
    status.version++;
    shown_at = at;
    has_later = false;
}

// Times are compared only while a transfer is new, so the clock may wrap round.
void status_check_time(uint32_t now) {
    if (status.outcome == STATUS_NO_TRANSFER || status.is_old || now - shown_at < STATUS_HOLD) return;
    if (has_later) {
        show(STATUS_SUCCEEDED, later_at);
    } else {
        status.is_old = true;
        status.version++;
    }
}

void status_transfer(status_outcome_t outcome, uint32_t now) {
    status_check_time(now);
    if (outcome == STATUS_SUCCEEDED && status.outcome > STATUS_SUCCEEDED && !status.is_old) {
        has_later = true;
        later_at = now;
    } else {
        show(outcome, now);
    }
}
