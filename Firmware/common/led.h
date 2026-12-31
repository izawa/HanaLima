// The colour LED: what it tells of status.h (docs/30, chapter 5).
#pragma once

#include <stdbool.h>
#include <stdint.h>

#include "status.h"

// Red, green and blue, 8 bits each. Far from as bright as the LED can be: that hurts. Cyan is
// brighter, to be told from the green around it.
enum { LED_OFF = 0, LED_RED = 0x200000, LED_GREEN = 0x002000, LED_BLUE = 0x000020, LED_CYAN = 0x003030, LED_PURPLE = 0x180020 };

// How long a transfer that went well, and any other, is shown, in milliseconds. An answer that was
// changed is cyan first, long enough to be seen before the purple.
#define LED_SHORT 100
#define LED_FIRST 250
#define LED_LONG 500
// On and off, while the Mac is lost.
#define LED_BLINK 250
// Once in a beat the LED is dim for a moment. It isn't when the firmware has stopped.
#define LED_BEAT 1000
#define LED_DIM 50

typedef struct {
    status_link_t link;
    status_outcome_t outcome;  // of the transfer that is shown
    uint32_t began;            // when that was
    uint32_t version;          // of the status that was seen last
} led_t;

// The colour at `time`, in milliseconds. Call it often, with the latest status.
uint32_t led_color(led_t *led, const status_t *status, uint32_t time);
