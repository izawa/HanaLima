#include "led.h"

static uint32_t duration(status_outcome_t outcome) {
    switch (outcome) {
        case STATUS_NO_TRANSFER: return 0;
        case STATUS_SUCCEEDED: return LED_SHORT;
        case STATUS_ALTERED: return LED_FIRST + LED_LONG;
        default: return LED_LONG;
    }
}

static void take(led_t *led, const status_t *status, uint32_t time) {
    if (status->version == led->version) return;
    led->version = status->version;
    led->link = status->link;
    const status_outcome_t outcome = status->outcome;
    if (outcome == STATUS_NO_TRANSFER) led->outcome = outcome;
    if (outcome == STATUS_NO_TRANSFER || status->is_old) return;
    // Many that go well would be a steady light: between two of them is as long a pause. And of
    // many answers that are changed each is shown to its end, not only its beginning.
    const uint32_t least = outcome == STATUS_SUCCEEDED ? 2 * LED_SHORT : outcome == STATUS_ALTERED ? duration(outcome) : 0;
    if (led->outcome == outcome && time - led->began < least) return;
    led->outcome = outcome;
    led->began = time;
}

static uint32_t color_of(led_t *led, uint32_t time) {
    const uint32_t passed = time - led->began;
    if (passed >= 2 * LED_LONG) led->outcome = STATUS_NO_TRANSFER;  // The clock may wrap round.
    if (passed < duration(led->outcome)) {
        switch (led->outcome) {
            case STATUS_PART_FAILED: return LED_RED;
            case STATUS_NOT_SENT: return LED_PURPLE;
            case STATUS_ALTERED: return passed < LED_FIRST ? LED_CYAN : LED_PURPLE;
            default: return LED_CYAN;
        }
    }
    if (led->link == STATUS_LOST) return time / LED_BLINK % 2 == 0 ? LED_RED : LED_OFF;
    return led->link == STATUS_IN_USE ? LED_GREEN : LED_BLUE;
}

uint32_t led_color(led_t *led, const status_t *status, uint32_t time) {
    take(led, status, time);
    const uint32_t color = color_of(led, time);
    // Each of the three is a multiple of 8.
    return time % LED_BEAT < LED_DIM ? color / 8 : color;
}
