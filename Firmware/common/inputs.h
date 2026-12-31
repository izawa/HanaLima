// The lines between the parts and the guest: what happened on them since the Mac was last told,
// also on those that the guest drives.
#pragma once

#include <stdbool.h>
#include <stdint.h>

#define MAX_INPUTS 4

typedef struct {
    bool is_high;
    // How often the line changed. Stops at the largest number.
    uint16_t edges;
} input_t;

// The line rose, fell or both since the last call, and now is high or low. For the interrupt.
void inputs_changed(int line, bool rose, bool fell, bool is_high);

// Forgets the changes so far.
void inputs_begin(int count);

// Takes the changes since the last call. False when there are none.
bool inputs_take(int count, input_t *inputs);
