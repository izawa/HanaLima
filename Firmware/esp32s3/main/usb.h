// What happens on the USB, in its order. The USB has a task of its own, on the other core, which
// only passes this on.
#pragma once

#include <stdint.h>

#include "freertos/FreeRTOS.h"
#include "freertos/queue.h"

typedef struct {
    enum { USB_RECEIVED, USB_CLOSED, USB_WANTS_FIRMWARE } kind;
    // What was received.
    uint8_t length;
    uint8_t bytes[64];
} usb_event_t;

extern QueueHandle_t usb_events;

// `id` is told as the serial number, and must stay.
void usb_start(const uint8_t *id);

// Restarts the board for a new firmware, without its button.
_Noreturn void usb_wait_for_firmware(void);
