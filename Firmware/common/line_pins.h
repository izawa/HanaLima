// The pins of the lines between the parts and the guest. Every one is an input until it is driven.
#pragma once

#include <stdbool.h>
#include <stdint.h>

void line_pins_init(void);
bool line_pin_is_high(int line);
// Makes the line an output, or changes what it is. The caller knows which lines may be one.
void line_pin_drive(int line, bool high);
// Makes the line an input again, if it isn't one.
void line_pin_release(int line);
// Long enough for the lines to follow a change of these, also down a resistor.
void line_pins_settle(void);
// Between the two, inputs_changed isn't called.
uint32_t line_pins_lock(void);
void line_pins_unlock(uint32_t state);
