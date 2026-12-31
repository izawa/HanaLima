#include "line_pins.h"

#include "board.h"
#include "clock_line.h"
#include "driver/gpio.h"
#include "esp_rom_sys.h"
#include "freertos/FreeRTOS.h"
#include "inputs.h"
#include "soc/gpio_struct.h"

static const gpio_num_t pins[] = {BOARD_INPUT_PINS};

_Static_assert(sizeof pins / sizeof *pins == BOARD_INPUTS && BOARD_INPUTS <= MAX_INPUTS, "one pin for each line");

static portMUX_TYPE lock = portMUX_INITIALIZER_UNLOCKED;

// Whether the pin has changed since `forget`.
static bool has_changed(gpio_num_t pin) { return (pin < 32 ? GPIO.status >> pin : GPIO.status1.val >> (pin - 32)) & 1; }

static void forget(gpio_num_t pin) {
    if (pin < 32) {
        GPIO.status_w1tc = 1u << pin;
    } else {
        GPIO.status1_w1tc.val = 1u << (pin - 32);
    }
}

// The level, with every change before it forgotten. One between the two would be told of again,
// and look like a pulse. A line that never rests isn't worth more than a few tries.
static bool take_level(gpio_num_t pin) {
    bool is_high;
    int tries = 0;
    do {
        forget(pin);
        is_high = gpio_get_level(pin);
    } while (has_changed(pin) && ++tries < 10);
    return is_high;
}

static void on_change(void *unused) {
    (void)unused;
    portENTER_CRITICAL_ISR(&lock);
    for (int i = 0; i < BOARD_INPUTS; i++) {
        // It isn't told whether the line rose or fell. If it is as it was, it did both.
        if (GPIO.pin[pins[i]].int_ena && has_changed(pins[i])) inputs_changed(i, true, true, take_level(pins[i]));
    }
    portEXIT_CRITICAL_ISR(&lock);
}

void line_pins_init(void) {
    for (int i = 0; i < BOARD_INPUTS; i++) {
        // That one has been set up for the bus.
        if (pins[i] == BOARD_SCL_PIN) continue;
        const gpio_config_t line = {.pin_bit_mask = 1ull << pins[i], .mode = GPIO_MODE_INPUT, .pull_down_en = BOARD_PULL_DOWNS >> i & 1};
        ESP_ERROR_CHECK(gpio_config(&line));
    }
    ESP_ERROR_CHECK(gpio_isr_register(on_change, NULL, 0, NULL));
    for (int i = 0; i < BOARD_INPUTS; i++) {
        ESP_ERROR_CHECK(gpio_set_intr_type(pins[i], GPIO_INTR_ANYEDGE));
        ESP_ERROR_CHECK(gpio_intr_enable(pins[i]));
    }
}

static bool is_ignored;

void clock_line_ignore(void) {
    if (is_ignored) return;
    is_ignored = true;
    gpio_intr_disable(BOARD_SCL_PIN);
}

void clock_line_watch(void) {
    if (!is_ignored) return;
    is_ignored = false;
    // The clock may still be rising.
    line_pins_settle();
    portENTER_CRITICAL(&lock);
    // First this, as it forgets a change: one after the level was read would be lost.
    gpio_intr_enable(BOARD_SCL_PIN);
    inputs_changed(0, false, false, take_level(BOARD_SCL_PIN));
    portEXIT_CRITICAL(&lock);
}

// inputs_begin asks, with the lock.
bool line_pin_is_high(int line) { return take_level(pins[line]); }

void line_pin_drive(int line, bool high) {
    // First the value, so that the line never has the other one.
    gpio_set_level(pins[line], high);
    gpio_output_enable(pins[line]);
}

void line_pin_release(int line) { gpio_output_disable(pins[line]); }
// The pull-down takes some microseconds for the capacity of a wire and two pins.
void line_pins_settle(void) { esp_rom_delay_us(20); }
uint32_t line_pins_lock(void) {
    portENTER_CRITICAL(&lock);
    return 0;
}
void line_pins_unlock(uint32_t state) {
    (void)state;
    portEXIT_CRITICAL(&lock);
}
