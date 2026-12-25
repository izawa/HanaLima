#include "bus.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "i2c_pins.h"

#define ADDRESS 0x6B

uint8_t bus_registers[256];
char bus_log[8192];

bus_fault_t bus_fault;
static bool sda_is_dead;
static bool board_sda, board_scl;  // pulled low
static bool part_sda;
static bool sda = true, scl = true;
static uint32_t now, held_until;
// Only what i2c_wait adds: what the board can count on.
static uint32_t waited, scl_changed, sda_changed, stopped;

static enum { IDLE, ADDRESSED, WRITTEN, READ } state;
static int bits, byte_number;
static uint8_t shift, pointer;
static bool has_pointer, acknowledges;

static void must(bool condition, const char *what) {
    if (condition) return;
    fprintf(stderr, "The bus: %s, after \"%s\"\n", what, bus_log);
    exit(1);
}

static void note(const char *text) {
    must(strlen(bus_log) + strlen(text) < sizeof bus_log, "the log is full");
    strcat(bus_log, text);
}

static void rose(void) {
    must(waited - scl_changed >= 5, "the clock's low is too short");
    must(waited - sda_changed >= 1, "SDA changes just before the clock rises");
    if (state == IDLE) return;
    if (bits < 8) {
        shift = (uint8_t)(shift << 1 | sda);
    } else {
        char text[8];
        snprintf(text, sizeof text, "%02x%c", shift, sda ? '-' : '+');
        note(text);
        // In a read the board acknowledges, and without that there is no next byte.
        if (state == READ && byte_number > 0) acknowledges = !sda;
    }
    bits++;
}

static void fell(void) {
    must(waited - scl_changed >= 4, "the clock's high is too short");
    must(waited - sda_changed >= 4, "the clock falls too soon after a START");
    part_sda = false;
    if (bus_fault.sda_stuck_clocks > 0) bus_fault.sda_stuck_clocks--;
    if (state == IDLE) return;
    if (bits == 8) {
        if (state == ADDRESSED) {
            acknowledges = shift >> 1 == ADDRESS;
        } else if (state == WRITTEN) {
            acknowledges = byte_number != bus_fault.refuse_byte;
            if (!has_pointer) pointer = shift;
            else if (acknowledges) bus_registers[pointer++] = shift;
            has_pointer = true;
        }
        if (state != READ) part_sda = acknowledges;
        if (bus_fault.sda_low_from_byte > 0 && byte_number == bus_fault.sda_low_from_byte) sda_is_dead = true;
        return;
    }
    if (bits == 9) {
        if (bus_fault.hold_time > 0 && byte_number == bus_fault.hold_byte) held_until = now + bus_fault.hold_time;
        if (state == ADDRESSED) state = shift & 1 ? READ : WRITTEN;
        byte_number++;
        bits = 0;
        if (!acknowledges) state = IDLE;
    }
    if (state == READ) {
        if (bits == 0) shift = 0;
        part_sda = !(bus_registers[pointer] >> (7 - bits) & 1);
        if (bits == 7) pointer++;
    }
}

static void update(void) {
    const bool new_scl = !board_scl && !bus_fault.scl_stuck && now >= held_until;
    if (new_scl != scl) {
        scl = new_scl;
        if (scl) rose(); else fell();
        scl_changed = waited;
    }
    const bool is_spoiled = bus_fault.spoiled_byte > 0 && state == WRITTEN && byte_number == bus_fault.spoiled_byte && bits < 8;
    const bool new_sda = !board_sda && !part_sda && !sda_is_dead && !is_spoiled && bus_fault.sda_stuck_clocks == 0;
    if (new_sda == sda) return;
    sda = new_sda;
    sda_changed = waited;
    if (!scl) return;
    must(waited - scl_changed >= 4, "a STOP too soon after the clock rose");
    if (sda) {
        note("P");
        state = IDLE;
        stopped = waited;
    } else {
        must(waited - scl_changed >= 5, "a START too soon after the clock rose");
        must(waited - stopped >= 5, "a START too soon after the STOP");
        note("S");
        state = ADDRESSED;
        bits = byte_number = 0;
        has_pointer = false;
    }
}

void bus_reset(bus_fault_t fault) {
    bus_fault = fault;
    sda_is_dead = false;
    board_sda = board_scl = part_sda = false;
    held_until = 0;
    state = IDLE;
    waited += 100;
    sda = bus_fault.sda_stuck_clocks == 0;
    scl = !bus_fault.scl_stuck;
    memset(bus_registers, 0, sizeof bus_registers);
    bus_registers[0] = 5;
    bus_log[0] = 0;
}

bool bus_is_free(void) { return !board_sda && !board_scl; }

void i2c_pull_sda(bool low) { board_sda = low; update(); }
void i2c_pull_scl(bool low) { board_scl = low; update(); }
bool i2c_sda_is_high(void) { return sda; }
bool i2c_scl_is_high(void) { return scl; }
void i2c_wait(uint32_t microseconds) { now += microseconds; waited += microseconds; update(); }
uint32_t i2c_now(void) { now++; update(); return now; }
