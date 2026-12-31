#include "board.h"
#include "display.h"
#include "driver/rmt_tx.h"
#include "esp_timer.h"
#include "led.h"

#define FRAME_TIME 10

static rmt_channel_handle_t channel;
static rmt_encoder_handle_t encoder;
static const status_t *shown;

void display_show(const status_t *status) { shown = status; }

// The peripheral sends the color by itself, so the main loop has the time for this.
void display_beat(void) {
    static led_t led;
    static uint32_t last;
    static uint8_t bytes[3];
    const uint32_t now = (uint32_t)(esp_timer_get_time() / 1000);
    if (now - last < FRAME_TIME) return;
    last = now;
    const uint32_t color = led_color(&led, shown, now);
    bytes[0] = (uint8_t)(color >> 8);  // Green comes first.
    bytes[1] = (uint8_t)(color >> 16);
    bytes[2] = (uint8_t)color;
    const rmt_transmit_config_t once = {.flags.queue_nonblocking = true};
    rmt_transmit(channel, encoder, bytes, sizeof bytes, &once);
}

void display_start(void) {
    shown = status_get();
    // In tenths of a microsecond. A bit is high for 0.3 or 0.9 of its 1.2; the pause between two
    // colours makes the LED take them.
    const rmt_tx_channel_config_t to_led = {
        .gpio_num = BOARD_LED_PIN, .clk_src = RMT_CLK_SRC_DEFAULT, .resolution_hz = 10000000, .mem_block_symbols = 48, .trans_queue_depth = 1,
    };
    ESP_ERROR_CHECK(rmt_new_tx_channel(&to_led, &channel));
    const rmt_bytes_encoder_config_t bits = {
        .bit0 = {.level0 = 1, .duration0 = 3, .level1 = 0, .duration1 = 9},
        .bit1 = {.level0 = 1, .duration0 = 9, .level1 = 0, .duration1 = 3},
        .flags.msb_first = true,
    };
    ESP_ERROR_CHECK(rmt_new_bytes_encoder(&bits, &encoder));
    ESP_ERROR_CHECK(rmt_enable(channel));
}
