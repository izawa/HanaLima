// The two lines and the time. Nothing here drives a line high.
#pragma once

#include <stdbool.h>
#include <stdint.h>

void i2c_pins_init(void);
void i2c_pull_sda(bool low);
void i2c_pull_scl(bool low);
bool i2c_sda_is_high(void);
bool i2c_scl_is_high(void);
// Waits at least this long.
void i2c_wait(uint32_t microseconds);
uint32_t i2c_now(void);
