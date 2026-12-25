#include "i2c_pins.h"

#include "hardware/clocks.h"
#include "pico/stdlib.h"

#define SDA PICO_DEFAULT_I2C_SDA_PIN
#define SCL PICO_DEFAULT_I2C_SCL_PIN

void i2c_pins_init(void) {
    // Inputs whose output is 0: turning a pin into an output pulls it low.
    gpio_init(SDA);
    gpio_init(SCL);
    gpio_pull_up(SDA);
    gpio_pull_up(SCL);
}

void i2c_pull_sda(bool low) { gpio_set_dir(SDA, low); }
void i2c_pull_scl(bool low) { gpio_set_dir(SCL, low); }
bool i2c_sda_is_high(void) { return gpio_get(SDA); }
bool i2c_scl_is_high(void) { return gpio_get(SCL); }
// Not busy_wait_us: that counts ticks of a microsecond, so the first may be nearly over.
void i2c_wait(uint32_t microseconds) { busy_wait_at_least_cycles(microseconds * (clock_get_hz(clk_sys) / 1000000)); }
uint32_t i2c_now(void) { return time_us_32(); }
