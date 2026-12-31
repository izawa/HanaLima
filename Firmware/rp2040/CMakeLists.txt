cmake_minimum_required(VERSION 3.24)

# The firmware of the boards that connect a VM's virtual I2C and GPIO to real parts (docs/30).
# Built by scripts/build-firmware.sh, each board in a folder of its own. The Mac app
# carries the result from Resources/Firmware, so building the app doesn't need any of this.
if(NOT PICO_SDK_PATH)
    message(FATAL_ERROR "Pass the Pico SDK 2.3.1 with -DPICO_SDK_PATH=<folder>")
endif()
set(PICO_BOARD_HEADER_DIRS ${CMAKE_CURRENT_LIST_DIR}/boards)
if(NOT EXISTS ${PICO_BOARD_HEADER_DIRS}/${PICO_BOARD}.h)
    message(FATAL_ERROR "Pass one of the boards in Firmware/rp2040/boards with -DPICO_BOARD=<name>")
endif()

include(${PICO_SDK_PATH}/external/pico_sdk_import.cmake)
project(hanalima_board C CXX ASM)
set(CMAKE_C_STANDARD 11)
pico_sdk_init()

# Without the date, the same sources and tools give the same bytes: the release compares them.
add_compile_definitions(PICO_NO_BI_PROGRAM_BUILD_DATE=1)

add_executable(${PICO_BOARD}
    ../common/frame.c
    ../common/i2c.c
    src/i2c_pins.c
    ../common/inputs.c
    ../common/led.c
    src/led_display.c
    src/line_pins.c
    src/main.c
    ../common/protocol.c
    ../common/status.c
    src/usb.c
)
target_compile_definitions(${PICO_BOARD} PRIVATE USB_PRODUCT_NAME="HanaLima Board")
target_include_directories(${PICO_BOARD} PRIVATE src ../common)
target_compile_options(${PICO_BOARD} PRIVATE -Wall -Wextra -Werror)
target_link_libraries(${PICO_BOARD} PRIVATE
    hardware_clocks
    hardware_watchdog
    pico_bootrom
    pico_multicore
    pico_stdlib
    pico_unique_id
    tinyusb_device
)
# All of it runs from RAM. From the flash, the two cores share the little that is cached of it:
# with a busy second core, a transfer took a fifth longer.
pico_set_binary_type(${PICO_BOARD} copy_to_ram)
# The USB port speaks the protocol and nothing else.
pico_enable_stdio_usb(${PICO_BOARD} 0)
pico_enable_stdio_uart(${PICO_BOARD} 0)
pico_add_extra_outputs(${PICO_BOARD})

# A second RP2040-Zero as the part at the other end of the bus, for the tests only (docs/30,
# chapter 4). The app doesn't take it for a board: it has another product name.
if(PICO_BOARD STREQUAL hanalima_zero)
    add_executable(hanalima_test_part part/main.c part/part.c src/usb.c)
    target_compile_definitions(hanalima_test_part PRIVATE USB_PRODUCT_NAME="HanaLima Test Part")
    target_include_directories(hanalima_test_part PRIVATE src)
    target_compile_options(hanalima_test_part PRIVATE -Wall -Wextra -Werror)
    target_link_libraries(hanalima_test_part PRIVATE
        hardware_watchdog
        pico_bootrom
        pico_multicore
        pico_stdlib
        pico_unique_id
        tinyusb_device
    )
    pico_set_binary_type(hanalima_test_part copy_to_ram)
    pico_enable_stdio_usb(hanalima_test_part 0)
    pico_enable_stdio_uart(hanalima_test_part 0)
    pico_add_extra_outputs(hanalima_test_part)
endif()
