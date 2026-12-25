#include "hardware/watchdog.h"
#include "part.h"
#include "pico/multicore.h"
#include "pico/stdlib.h"
#include "tusb.h"

#define SDA (1u << PICO_DEFAULT_I2C_SDA_PIN)
#define SCL (1u << PICO_DEFAULT_I2C_SCL_PIN)

static volatile uint32_t steps;

// The bus has this core for itself, without interrupts: the board doesn't wait for a late answer.
static void run_part(void) {
    static part_t part;
    part_init(&part);
    for (;;) {
        steps++;
        const uint32_t lines = gpio_get_all();
        part_step(&part, lines & SDA, lines & SCL, time_us_32());
        // Outputs are always 0, so that the direction pulls a line low or lets go of it.
        gpio_set_dir_masked(SDA | SCL, (part.pulls_sda ? SDA : 0) | (part.pulls_scl ? SCL : 0));
    }
}

int main(void) {
    gpio_init_mask(SDA | SCL);
    gpio_pull_up(PICO_DEFAULT_I2C_SDA_PIN);
    gpio_pull_up(PICO_DEFAULT_I2C_SCL_PIN);
    // For a bus that isn't watched any more: the restart lets go of its lines.
    watchdog_enable(500, true);
    multicore_launch_core1(run_part);
    // Only for the next firmware; wired to the board there is no USB.
    tusb_init();
    for (uint32_t seen = 0;;) {
        // Only here: the restart for a new firmware is the watchdog's too, and an update from the
        // other core would put it off for ever.
        if (steps != seen) watchdog_update();
        seen = steps;
        tud_task();
    }
}
