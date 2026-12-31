#include "display.h"
#include "hardware/watchdog.h"
#include "i2c_pins.h"
#include "line_pins.h"
#include "pico/stdlib.h"
#include "pico/unique_id.h"
#include "protocol.h"
#include "status.h"
#include "tusb.h"

_Static_assert(BOARD_ID_SIZE == PICO_UNIQUE_BOARD_ID_SIZE_BYTES, "the ID in HELLO is the flash's");
_Static_assert(FRAME_MAX_WIRE + NOTICE_MAX_WIRE <= CFG_TUD_CDC_TX_BUFSIZE, "a reply must fit the USB buffer, also after a notice");

void tud_cdc_line_state_cb(uint8_t port, bool dtr, bool rts) {
    (void)port;
    (void)rts;
    if (!dtr) protocol_end_session();
}

void tud_umount_cb(void) { protocol_end_session(); }
// After a reset of the USB there was no tud_umount_cb.
void tud_mount_cb(void) { protocol_end_session(); }

static uint32_t now_ms(void) { return to_ms_since_boot(get_absolute_time()); }

int main(void) {
    static frame_decoder_t decoder;
    static uint8_t reply[FRAME_MAX_BODY], wire[FRAME_MAX_WIRE];
    board_t board = {.kind = BOARD_KIND, .inputs = BOARD_INPUTS, .outputs = BOARD_OUTPUTS};
    pico_unique_board_id_t id;
    pico_get_unique_board_id(&id);
    memcpy(board.id, id.id, BOARD_ID_SIZE);

    i2c_pins_init();
    line_pins_init();
    tusb_init();
    display_start();
    // Longer than the longest transfer, with the attempt to free the bus before it. It watches
    // this loop only: without the LED the board still does its work, and can get a new firmware.
    watchdog_enable(500, true);
    for (uint32_t shown = 0;;) {
        watchdog_update();
        display_beat();
        tud_task();
        protocol_check_time(now_ms());
        status_check_time(now_ms());
        uint8_t byte;
        // A byte at a time: a frame's reply is made before the next byte overwrites it. One
        // request each time round: the USB and the watchdog can't wait for more.
        for (size_t length = 0; length == 0 && tud_cdc_read(&byte, 1) == 1;) {
            length = frame_receive(&decoder, byte);
            if (length > 0) length = protocol_answer(&board, decoder.bytes, length, now_ms(), reply);
            if (length == 0) continue;
            const size_t size = frame_encode(reply, length, wire);
            // Without room nobody reads: the Mac gives up on this one after a second.
            if (tud_cdc_write_available() >= size) tud_cdc_write(wire, size);
        }
        // One at a time, so that there is always room for a reply.
        if (tud_cdc_write_available() == CFG_TUD_CDC_TX_BUFSIZE) {
            const size_t length = protocol_notice(&board, now_ms(), reply);
            if (length > 0) tud_cdc_write(wire, frame_encode(reply, length, wire));
        }
        // Each time round: it does nothing while USB is suspended.
        tud_cdc_write_flush();
        if (status_get()->version != shown) {
            shown = status_get()->version;
            display_show(status_get());
        }
    }
}
