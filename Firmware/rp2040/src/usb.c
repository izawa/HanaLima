// One serial port (CDC).
#include <string.h>

#include "hardware/watchdog.h"
#include "pico/bootrom.h"
#include "pico/unique_id.h"
#include "tusb.h"

// Raspberry Pi's ID for an RP2040 with a serial port. Other firmwares have it too: the Mac tells a
// HanaLima board by its product name (docs/30).
#define VENDOR_ID 0x2E8A
#define PRODUCT_ID 0x000A

enum { LANGUAGE, MANUFACTURER, PRODUCT, SERIAL };
enum { CDC_CONTROL, CDC_DATA, INTERFACE_COUNT };

// Setting the port to 1200 baud restarts the board for a new firmware, without its BOOT button.
// Not as a disk too: macOS would mount it, and complain when the board restarts after the writing.
void tud_cdc_line_coding_cb(uint8_t port, const cdc_line_coding_t *coding) {
    (void)port;
    if (coding->bit_rate != 1200) return;
    watchdog_disable();
    reset_usb_boot(0, 1);
}

static const tusb_desc_device_t device = {
    .bLength = sizeof(tusb_desc_device_t),
    .bDescriptorType = TUSB_DESC_DEVICE,
    .bcdUSB = 0x0200,
    .bDeviceClass = TUSB_CLASS_MISC,
    .bDeviceSubClass = MISC_SUBCLASS_COMMON,
    .bDeviceProtocol = MISC_PROTOCOL_IAD,
    .bMaxPacketSize0 = CFG_TUD_ENDPOINT0_SIZE,
    .idVendor = VENDOR_ID,
    .idProduct = PRODUCT_ID,
    // The kind of the board, for scripts/flash-firmware.sh.
    .bcdDevice = BOARD_KIND << 8,
    .iManufacturer = MANUFACTURER,
    .iProduct = PRODUCT,
    .iSerialNumber = SERIAL,
    .bNumConfigurations = 1,
};

static const uint8_t configuration[] = {
    TUD_CONFIG_DESCRIPTOR(1, INTERFACE_COUNT, 0, TUD_CONFIG_DESC_LEN + TUD_CDC_DESC_LEN, 0, 100),
    TUD_CDC_DESCRIPTOR(CDC_CONTROL, 0, 0x81, 8, 0x02, 0x82, 64),
};

const uint8_t *tud_descriptor_device_cb(void) { return (const uint8_t *)&device; }

const uint8_t *tud_descriptor_configuration_cb(uint8_t index) {
    (void)index;
    return configuration;
}

const uint16_t *tud_descriptor_string_cb(uint8_t index, uint16_t language) {
    (void)language;
    static uint16_t descriptor[32];
    char serial[2 * PICO_UNIQUE_BOARD_ID_SIZE_BYTES + 1];
    const char *text;
    switch (index) {
        case LANGUAGE:
            descriptor[0] = TUSB_DESC_STRING << 8 | 4;
            descriptor[1] = 0x0409;
            return descriptor;
        case MANUFACTURER: text = "HanaLima"; break;
        case PRODUCT: text = USB_PRODUCT_NAME; break;
        case SERIAL:
            pico_get_unique_board_id_string(serial, sizeof serial);
            text = serial;
            break;
        default: return NULL;
    }
    const size_t length = strlen(text);
    for (size_t i = 0; i < length; i++) descriptor[1 + i] = (uint8_t)text[i];
    descriptor[0] = (uint16_t)(TUSB_DESC_STRING << 8 | (2 * length + 2));
    return descriptor;
}
