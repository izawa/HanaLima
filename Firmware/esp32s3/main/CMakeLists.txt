set(common ../../common)
idf_component_register(
    SRCS main.c i2c_pins.c led_display.c line_pins.c usb.c
         ${common}/frame.c ${common}/i2c.c ${common}/inputs.c ${common}/led.c ${common}/protocol.c ${common}/status.c
    INCLUDE_DIRS . ${common}
    PRIV_REQUIRES esp_driver_gpio esp_driver_rmt esp_timer
)
target_compile_options(${COMPONENT_LIB} PRIVATE -Wall -Wextra -Werror)
# ESP-IDF does this for the folder of the project. The image has a hash of the paths in the debug information.
get_filename_component(common ${common} ABSOLUTE)
target_compile_options(${COMPONENT_LIB} PRIVATE -ffile-prefix-map=${common}=/HANALIMA)
