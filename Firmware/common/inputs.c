#include "inputs.h"

#include "line_pins.h"

static volatile input_t lines[MAX_INPUTS];

static void change(int line) {
    lines[line].is_high = !lines[line].is_high;
    if (lines[line].edges < UINT16_MAX) lines[line].edges++;
}

void inputs_changed(int line, bool rose, bool fell, bool is_high) {
    // A pulse may be over before anyone looks: the level alone wouldn't tell.
    if (lines[line].is_high ? fell : rose) change(line);
    if (lines[line].is_high != is_high) change(line);
}

void inputs_begin(int count) {
    const uint32_t state = line_pins_lock();
    for (int i = 0; i < count; i++) {
        lines[i].is_high = line_pin_is_high(i);
        lines[i].edges = 0;
    }
    line_pins_unlock(state);
}

bool inputs_take(int count, input_t *inputs) {
    bool is_new = false;
    const uint32_t state = line_pins_lock();
    for (int i = 0; i < count; i++) {
        inputs[i] = lines[i];
        lines[i].edges = 0;
        is_new |= inputs[i].edges > 0;
    }
    line_pins_unlock(state);
    return is_new;
}
