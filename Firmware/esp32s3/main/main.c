#include "board.h"
#include "clock_line.h"
#include "display.h"
#include "esp_mac.h"
#include "esp_task_wdt.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "i2c_pins.h"
#include "line_pins.h"
#include "protocol.h"
#include "status.h"
#include "tinyusb.h"
#include "usb.h"

_Static_assert(FRAME_MAX_WIRE + NOTICE_MAX_WIRE <= CFG_TUD_CDC_TX_BUFSIZE, "a reply must fit the USB buffer, also after a notice");

// "AS", then the chip's own number. The USB serial number says the same.
static board_t board = {.kind = BOARD_KIND, .id = {'A', 'S'}, .inputs = BOARD_INPUTS, .outputs = BOARD_OUTPUTS};

static uint32_t now_ms(void) { return (uint32_t)(esp_timer_get_time() / 1000); }

static void send(const uint8_t *body, size_t length) {
    static uint8_t wire[FRAME_MAX_WIRE];
    const size_t size = frame_encode(body, length, wire);
    // Without room nobody reads: the Mac gives up on this one after a second.
    if (tud_cdc_write_available() >= size) tud_cdc_write(wire, size);
}

static void receive(const uint8_t *bytes, size_t count) {
    static frame_decoder_t decoder;
    static uint8_t reply[FRAME_MAX_BODY];
    // A byte at a time: a frame's reply is made before the next byte overwrites it.
    for (size_t i = 0; i < count; i++) {
        size_t length = frame_receive(&decoder, bytes[i]);
        if (length == 0) continue;
        length = protocol_answer(&board, decoder.bytes, length, now_ms(), reply);
        clock_line_watch();
        if (length > 0) send(reply, length);
        esp_task_wdt_reset();
    }
}

// The protocol, the bus and the lines are this task's alone, on a core of their own.
static void run(void *unused) {
    (void)unused;
    static uint8_t notice[FRAME_MAX_BODY];
    i2c_pins_init();
    line_pins_init();
    display_start();
    // Longer than the longest transfer, with the attempt to free the bus before it.
    const esp_task_wdt_config_t watchdog = {.timeout_ms = 500, .trigger_panic = true};
    ESP_ERROR_CHECK(esp_task_wdt_init(&watchdog));
    ESP_ERROR_CHECK(esp_task_wdt_add(NULL));
    for (;;) {
        esp_task_wdt_reset();
        display_beat();
        usb_event_t event;
        const bool has_event = xQueueReceive(usb_events, &event, 1);
        protocol_check_time(now_ms());
        status_check_time(now_ms());
        // Before the event: a Mac that asks again has had the last reply, so there is room for this,
        // and for the next reply after it.
        if (tud_cdc_write_available() >= FRAME_MAX_WIRE + NOTICE_MAX_WIRE) {
            const size_t length = protocol_notice(&board, now_ms(), notice);
            if (length > 0) send(notice, length);
        }
        if (has_event) {
            switch (event.kind) {
                case USB_RECEIVED: receive(event.bytes, event.length); break;
                case USB_CLOSED: protocol_end_session(); break;
                case USB_WANTS_FIRMWARE:
                    protocol_end_session();
                    usb_wait_for_firmware();
            }
        }
        // Each time round: it does nothing while USB is suspended.
        tud_cdc_write_flush();
    }
}

void app_main(void) {
    ESP_ERROR_CHECK(esp_efuse_mac_get_default(board.id + 2));
    usb_start(board.id);
    xTaskCreatePinnedToCore(run, "board", 8192, NULL, 10, NULL, 1);
}
