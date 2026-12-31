// M5Stack AtomS3 Lite, after its schematic (docs/32, chapter 2).
#pragma once

#define BOARD_KIND 3

// The Grove socket: yellow and white.
#define BOARD_SDA_PIN 2
#define BOARD_SCL_PIN 1

// The colour LED (WS2812C).
#define BOARD_LED_PIN 35

// The clock's pin, for a button in the socket, the board's own button, and two at the bottom.
#define BOARD_INPUTS 4
#define BOARD_INPUT_PINS BOARD_SCL_PIN, 41, 5, 6
// GPIO 5: a bit for each of the lines above that the guest may drive.
#define BOARD_OUTPUTS 0x4
// GPIO 5 and 6. The others have a pull-up.
#define BOARD_PULL_DOWNS 0xC
