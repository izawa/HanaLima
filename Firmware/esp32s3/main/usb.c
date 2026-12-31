#include "usb.h"

#include <stdio.h>

#include "esp_system.h"
#include "freertos/task.h"
#include "protocol.h"
#include "soc/rtc_cntl_reg.h"
#include "tinyusb.h"
#include "tinyusb_cdc_acm.h"
#include "tinyusb_default_config.h"

QueueHandle_t usb_events;

// The queue is full only while the main loop is busy with a transfer: the Mac's next bytes can wait
// that long, and nothing gets lost.
static void tell(const usb_event_t *event) { xQueueSend(usb_events, event, portMAX_DELAY); }

static void received(int port, cdcacm_event_t *unused) {
    (void)unused;
    usb_event_t event = {.kind = USB_RECEIVED};
    size_t length;
    while (tinyusb_cdcacm_read(port, event.bytes, sizeof event.bytes, &length) == ESP_OK && length > 0) {
        event.length = (uint8_t)length;
        tell(&event);
    }
}

static void line_state_changed(int port, cdcacm_event_t *event) {
    (void)port;
    if (!event->line_state_changed_data.dtr) tell(&(usb_event_t){.kind = USB_CLOSED});
}

static void line_coding_changed(int port, cdcacm_event_t *event) {
    (void)port;
    if (event->line_coding_changed_data.p_line_coding->bit_rate == 1200) tell(&(usb_event_t){.kind = USB_WANTS_FIRMWARE});
}

// Also when it is attached: after a reset of the USB it wasn't told as detached.
static void device_changed(tinyusb_event_t *event, void *unused) {
    (void)unused;
    if (event->id == TINYUSB_EVENT_ATTACHED || event->id == TINYUSB_EVENT_DETACHED) tell(&(usb_event_t){.kind = USB_CLOSED});
}

void usb_start(const uint8_t *id) {
    static char serial[2 * BOARD_ID_SIZE + 1];
    for (int i = 0; i < BOARD_ID_SIZE; i++) sprintf(serial + 2 * i, "%02X", id[i]);
    static const char *strings[] = {"\x09\x04", "HanaLima", "HanaLima Board", serial, "HanaLima Board"};
    usb_events = xQueueCreate(16, sizeof(usb_event_t));
    assert(usb_events != NULL);
    tinyusb_config_t usb = TINYUSB_DEFAULT_CONFIG(device_changed);
    usb.task.xCoreID = 0;
    usb.descriptor.string = strings;
    usb.descriptor.string_count = sizeof strings / sizeof *strings;
    const tinyusb_config_cdcacm_t port = {
        .cdc_port = TINYUSB_CDC_ACM_0,
        .callback_rx = received,
        .callback_line_state_changed = line_state_changed,
        .callback_line_coding_changed = line_coding_changed,
    };
    ESP_ERROR_CHECK(tinyusb_driver_install(&usb));
    ESP_ERROR_CHECK(tinyusb_cdcacm_init(&port));
}

void usb_wait_for_firmware(void) {
    // The Mac's request is still being answered.
    vTaskDelay(pdMS_TO_TICKS(100));
    // Off the bus first, and the pins back to the USB of the ROM: a restart keeps these registers.
    tud_disconnect();
    vTaskDelay(pdMS_TO_TICKS(100));
    CLEAR_PERI_REG_MASK(RTC_CNTL_USB_CONF_REG, RTC_CNTL_SW_HW_USB_PHY_SEL | RTC_CNTL_SW_USB_PHY_SEL | RTC_CNTL_USB_PAD_ENABLE);
    REG_WRITE(RTC_CNTL_OPTION1_REG, RTC_CNTL_FORCE_DOWNLOAD_BOOT);
    esp_restart();
}
