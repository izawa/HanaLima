// Waveshare RP2040-Zero, for parts that are wired to it, after its schematic (docs/30, chapter 4).
//
// Also included by the assembler: preprocessor directives only.
#ifndef _BOARDS_HANALIMA_ZERO_H
#define _BOARDS_HANALIMA_ZERO_H

pico_board_cmake_set(PICO_PLATFORM, rp2040)

#define BOARD_KIND 2

#define PICO_DEFAULT_I2C 0
#define PICO_DEFAULT_I2C_SDA_PIN 4
#define PICO_DEFAULT_I2C_SCL_PIN 5

// The colour LED (WS2812B).
#define BOARD_LED_PIN 16

// Not GPIO 9 to 13: in a breadboard, the pins at the short edge would be connected to each other.
// GPIO 0 to 3 are kept for a SPI bus.
#define BOARD_INPUTS 4
#define BOARD_INPUT_PINS 14, 15, 26, 27
// GPIO 14 and 26: a bit for each of the lines above that the guest may drive.
#define BOARD_OUTPUTS 0x5

#define PICO_BOOT_STAGE2_CHOOSE_W25Q080 1
#ifndef PICO_FLASH_SPI_CLKDIV
#define PICO_FLASH_SPI_CLKDIV 4
#endif

pico_board_cmake_set_default(PICO_FLASH_SIZE_BYTES, (2 * 1024 * 1024))
#ifndef PICO_FLASH_SIZE_BYTES
#define PICO_FLASH_SIZE_BYTES (2 * 1024 * 1024)
#endif

#ifndef PICO_RP2040_B0_SUPPORTED
#define PICO_RP2040_B0_SUPPORTED 0
#endif

#endif
