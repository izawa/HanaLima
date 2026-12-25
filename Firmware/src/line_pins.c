#include "line_pins.h"

#include "hardware/sync.h"
#include "inputs.h"
#include "pico/stdlib.h"

static const uint pins[MAX_INPUTS] = {BOARD_INPUT_PINS};

_Static_assert(count_of(((uint[]){BOARD_INPUT_PINS})) == BOARD_INPUTS && BOARD_INPUTS <= MAX_INPUTS, "one pin for each line");

static void on_change(uint pin, uint32_t events) {
    for (int i = 0; i < BOARD_INPUTS; i++) {
        if (pins[i] == pin) inputs_changed(i, events & GPIO_IRQ_EDGE_RISE, events & GPIO_IRQ_EDGE_FALL, gpio_get(pin));
    }
}

void line_pins_init(void) {
    for (int i = 0; i < BOARD_INPUTS; i++) {
        gpio_init(pins[i]);
        // Nothing may drive the line: a part needn't before it has been set up.
        gpio_pull_down(pins[i]);
        gpio_set_irq_enabled_with_callback(pins[i], GPIO_IRQ_EDGE_RISE | GPIO_IRQ_EDGE_FALL, true, on_change);
    }
}

bool line_pin_is_high(int line) { return gpio_get(pins[line]); }

void line_pin_drive(int line, bool high) {
    // First the value, so that the line never has the other one.
    gpio_put(pins[line], high);
    gpio_set_dir(pins[line], GPIO_OUT);
}

void line_pin_release(int line) { gpio_set_dir(pins[line], GPIO_IN); }
// The pull-down takes some microseconds for the capacity of a wire and two pins.
void line_pins_settle(void) { busy_wait_us(20); }
uint32_t line_pins_lock(void) { return save_and_disable_interrupts(); }
void line_pins_unlock(uint32_t state) { restore_interrupts(state); }
