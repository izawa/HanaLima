#include "i2c_pins.h"

#include "board.h"
#include "clock_line.h"
#include "driver/gpio.h"
#include "esp_cpu.h"
#include "esp_timer.h"
#include "soc/gpio_struct.h"

#define SDA (1u << BOARD_SDA_PIN)
#define SCL (1u << BOARD_SCL_PIN)

void i2c_pins_init(void) {
    // Open drain: a 1 lets go of the line.
    GPIO.out_w1ts = SDA | SCL;
    const gpio_config_t lines = {.pin_bit_mask = SDA | SCL, .mode = GPIO_MODE_INPUT_OUTPUT_OD, .pull_up_en = GPIO_PULLUP_ENABLE};
    ESP_ERROR_CHECK(gpio_config(&lines));
}

static void pull(uint32_t line, bool low) {
    if (low) {
        GPIO.out_w1tc = line;
    } else {
        GPIO.out_w1ts = line;
    }
}

void i2c_pull_sda(bool low) { pull(SDA, low); }
void i2c_pull_scl(bool low) {
    if (low) clock_line_ignore();
    pull(SCL, low);
}
bool i2c_sda_is_high(void) { return GPIO.in & SDA; }
bool i2c_scl_is_high(void) { return GPIO.in & SCL; }
// The caller stays on its core, so the count is always the same one's.
void i2c_wait(uint32_t microseconds) {
    const uint32_t from = esp_cpu_get_cycle_count();
    while (esp_cpu_get_cycle_count() - from < microseconds * CONFIG_ESP_DEFAULT_CPU_FREQ_MHZ) {}
}
uint32_t i2c_now(void) { return (uint32_t)esp_timer_get_time(); }
