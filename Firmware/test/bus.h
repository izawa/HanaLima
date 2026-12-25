// A bus for the Mac's tests, with one part on it: 256 registers at 0x6B, the first of them 5.
#pragma once

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    int refuse_byte;        // The byte of data the part doesn't acknowledge, from 1. 0: none.
    int hold_byte;          // The byte (0 for the address) after which it holds the clock,
    uint32_t hold_time;     // and how long. 0: not at all.
    int sda_stuck_clocks;   // How many clocks SDA stays low for.
    bool scl_stuck;
    int sda_low_from_byte;  // From when the part acknowledged this byte of data, SDA stays low.
    int spoiled_byte;       // SDA is low during all of this byte of data.
} bus_fault_t;

extern bus_fault_t bus_fault;
extern uint8_t bus_registers[256];
// What went over the bus: S, P, and the bytes with + or - for their acknowledgement.
extern char bus_log[8192];

void bus_reset(bus_fault_t fault);
bool bus_is_free(void);
