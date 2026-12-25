#include <stdatomic.h>

#include "display.h"
#include "hardware/clocks.h"
#include "hardware/sync.h"
#include "led.h"
#include "pico/critical_section.h"
#include "pico/multicore.h"
#include "pico/stdlib.h"

#define FRAME_TIME 10

static critical_section_t lock;
static status_t shown;  // under the lock
// How often the main loop came round. Only the main loop writes it.
static atomic_uint beats;

void display_show(const status_t *status) {
    critical_section_enter_blocking(&lock);
    shown = *status;
    critical_section_exit(&lock);
}

void display_beat(void) {
    atomic_store_explicit(&beats, atomic_load_explicit(&beats, memory_order_relaxed) + 1, memory_order_relaxed);
}

static uint32_t now_ms(void) { return to_ms_since_boot(get_absolute_time()); }

// A bit is high for 0.4 or 0.8 of its 1.25 microseconds; the LED takes 0.15 more or less. This
// core has nothing else to do, so it can count the time itself.
static void send(uint32_t color) {
    // Green comes first. (Some batches of the board are said to want red first.)
    const uint32_t bits = (color & 0xFF00) << 8 | (color >> 8 & 0xFF00) | (color & 0xFF);
    const uint32_t tenth = clock_get_hz(clk_sys) / 10000000;
    const uint32_t state = save_and_disable_interrupts();
    for (int bit = 23; bit >= 0; bit--) {
        const uint32_t high = bits >> bit & 1 ? 8 : 4;
        gpio_put(BOARD_LED_PIN, 1);
        busy_wait_at_least_cycles(high * tenth);
        gpio_put(BOARD_LED_PIN, 0);
        busy_wait_at_least_cycles((12 - high) * tenth);
    }
    restore_interrupts(state);
}

static void run(void) {
    led_t led = {0};
    for (uint32_t last = now_ms(), seen = 0, time = 0;;) {
        const absolute_time_t next = make_timeout_time_ms(FRAME_TIME);
        critical_section_enter_blocking(&lock);
        const status_t status = shown;
        critical_section_exit(&lock);
        const uint32_t now = now_ms(), beaten = atomic_load_explicit(&beats, memory_order_relaxed);
        // The time stands still while the main loop does, and catches up after a long transfer.
        if (beaten != seen) {
            time += now - last;
            seen = beaten;
            last = now;
        }
        send(led_color(&led, &status, time));
        sleep_until(next);
    }
}

void display_start(void) {
    gpio_init(BOARD_LED_PIN);
    gpio_set_dir(BOARD_LED_PIN, GPIO_OUT);
    critical_section_init(&lock);
    multicore_launch_core1(run);
}
