#include "part.h"

enum {
    TEMPERATURE = 0x00, CONFIGURATION = 0x01, HIGH_LIMIT = 0x02, LOW_LIMIT = 0x03, OFFSET = 0x07, DEVICE_ID = 0x0F,
    IDENTITY = 0xF0, MEASURED = 0xF1, FAILURE = 0xF2,
};
enum { NO_ANSWER = 1, REFUSES_BYTE = 2, HOLDS_CLOCK = 3, HOLDS_SDA = 4 };
#define FAILURE_MARK 0xA5
// From the STOP until SDA is held: the board still looks at the lines after it.
#define AFTER_STOP 50

static void reset_registers(part_t *part) {
    part->pointer = TEMPERATURE;
    part->configuration = 0x0220;
    part->high_limit = 0x6000;
    part->low_limit = 0x8000;
    part->offset = 0;
}

void part_init(part_t *part) {
    *part = (part_t){.sda = true, .scl = true, .measured = 25 * 128};
    reset_registers(part);
}

static bool has_register(uint8_t number) {
    return number <= LOW_LIMIT || number == OFFSET || number == DEVICE_ID || (number >= IDENTITY && number <= FAILURE);
}

static uint16_t load(const part_t *part) {
    switch (part->pointer) {
        case TEMPERATURE: {
            const int sum = part->measured + (int16_t)part->offset;
            return (uint16_t)(sum > INT16_MAX ? INT16_MAX : sum < INT16_MIN ? INT16_MIN : sum);
        }
        case CONFIGURATION: return part->configuration | 1 << 13;  // Data_Ready
        case HIGH_LIMIT: return part->high_limit;
        case LOW_LIMIT: return part->low_limit;
        case OFFSET: return part->offset;
        case DEVICE_ID: return 0x0117;
        case IDENTITY: return PART_IDENTITY;
        case MEASURED: return (uint16_t)part->measured;
        default: return 0;
    }
}

static void configure(part_t *part, uint16_t value) {
    if (value & 1 << 1) return reset_registers(part);
    part->configuration = value & 0x0FFC;                      // The rest are flags and unused bits.
    const int mode = value >> 10 & 3;
    if (mode == 2) part->configuration &= (uint16_t)~(3 << 10);  // Continuous, reads back as 00.
    if (mode == 3) part->configuration &= (uint16_t)~(1 << 11);  // One-shot, already done: shut down (01).
}

// Whether it takes the value.
static bool store(part_t *part, uint16_t value) {
    switch (part->pointer) {
        case CONFIGURATION: configure(part, value); break;
        case HIGH_LIMIT: part->high_limit = value; break;
        case LOW_LIMIT: part->low_limit = value; break;
        case OFFSET: part->offset = value; break;
        case MEASURED: part->measured = (int16_t)value; break;
        case FAILURE: {
            const int kind = value & 0x0F, byte = value >> 4 & 0x0F;
            if (value >> 8 != FAILURE_MARK || kind < NO_ANSWER || kind > HOLDS_SDA) return false;
            // The fourth byte is always refused.
            if (kind == REFUSES_BYTE ? byte < 1 || byte > 3 : byte != 0) return false;
            part->next_failure = (uint8_t)value;
            break;
        }
        default: break;  // Read-only: acknowledged and ignored.
    }
    return true;
}

// Whether the failure is this one. It strikes once.
static bool fails(part_t *part, uint8_t failure) {
    if (part->failure != failure) return false;
    part->failure = 0;
    return true;
}

// The whole byte is there: whether to acknowledge it.
static bool take(part_t *part) {
    if (part->state == PART_ADDRESSED) return part->shift >> 1 == PART_ADDRESS && !fails(part, NO_ANSWER);
    const int number = part->length + 1;
    if (number <= 3 && fails(part, (uint8_t)(number << 4 | REFUSES_BYTE))) return false;
    if (number == 1) {
        if (!has_register(part->shift)) return false;
        part->pointer = part->shift;
        return true;
    }
    if (number == 2) {
        part->high = part->shift;
        return true;
    }
    return number == 3 && store(part, (uint16_t)(part->high << 8 | part->shift));
}

static void clock_rose(part_t *part, bool sda) {
    if (part->bits < 8) part->shift = (uint8_t)(part->shift << 1 | sda);
    else if (part->state == PART_READ) part->acknowledges = !sda;  // The board's, for one more byte.
    part->bits++;
}

static void clock_fell(part_t *part, uint32_t now) {
    if (part->bits == 8) {
        if (part->state != PART_READ) part->acknowledges = take(part);
        part->pulls_sda = part->state != PART_READ && part->acknowledges;
        return;
    }
    part->pulls_sda = false;
    if (part->bits == 9) {
        part->bits = 0;
        if (!part->acknowledges) {
            part->state = PART_IDLE;
            return;
        }
        if (part->state == PART_ADDRESSED) {
            part->state = part->shift & 1 ? PART_READ : PART_WRITTEN;
            part->length = 0;
            part->value = load(part);
            if (fails(part, HOLDS_CLOCK)) {
                // The board gives up meanwhile, so what follows is another transfer.
                part->state = PART_IDLE;
                part->pulls_scl = true;
                part->held = now;
                return;
            }
        } else {
            part->length++;
        }
    }
    if (part->state != PART_READ) return;
    // Its two bytes, over and over.
    const int bit = 15 - (part->length % 2 * 8 + part->bits);
    part->pulls_sda = !(part->value >> bit & 1);
}

static void sda_changed(part_t *part, bool sda, uint32_t now) {
    part->pulls_sda = false;
    part->bits = 0;
    part->state = sda ? PART_IDLE : PART_ADDRESSED;
    if (!sda || part->next_failure == 0) return;
    part->failure = part->next_failure;
    part->next_failure = 0;
    part->stopped = now;
}

void part_step(part_t *part, bool sda, bool scl, uint32_t now) {
    if (part->failure != 0 && now - part->stopped >= PART_PATIENCE) {
        if (part->failure == HOLDS_SDA && part->state == PART_IDLE) part->pulls_sda = false;
        part->failure = 0;
    }
    if (part->pulls_scl && now - part->held >= PART_HOLD) part->pulls_scl = false;
    const bool had_sda = part->sda, had_scl = part->scl;
    part->sda = sda;
    part->scl = scl;
    if (part->failure == HOLDS_SDA) {
        // Whatever the board does with the clock. A transfer that has begun meanwhile comes first.
        if (part->state == PART_IDLE && now - part->stopped >= AFTER_STOP) part->pulls_sda = true;
        if (part->pulls_sda && part->state == PART_IDLE) return;
    }
    if (had_scl && scl && had_sda != sda) return sda_changed(part, sda, now);
    if (part->state == PART_IDLE || had_scl == scl) return;
    if (scl) clock_rose(part, sda); else clock_fell(part, now);
}
