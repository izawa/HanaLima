// The device tree of a Virtualization.framework machine, from its ACPI tables: CPUs, interrupt
// controller, PCI windows and power button differ with the number of CPUs, the memory and the
// version of macOS. Whatever isn't found as expected is an error, never a guess.

enum { treeCapacity = 65536, headerSize = 56, structStart = 72, maxCPUs = 64 };

static u8 *tree;
static u32 at, stringsLength;
static char strings[768];

static void cell(u32 v) {
    tree[at] = v >> 24; tree[at + 1] = v >> 16; tree[at + 2] = v >> 8; tree[at + 3] = v;
    at += 4;
}
static u32 length(const char *s) { u32 n = 0; while (s[n]) n++; return n; }
static void bytes(const void *from, u32 n) {
    memcpy(tree + at, from, n);
    for (at += n; at & 3;) tree[at++] = 0;
}
static u32 stringOffset(const char *name) {
    u32 size = length(name) + 1;
    for (u32 i = 0; i < stringsLength; i += length(strings + i) + 1)
        if (equal(strings + i, name, size)) return i;
    u32 offset = stringsLength;
    memcpy(strings + offset, name, size);
    stringsLength += size;
    return offset;
}
static void begin(const char *name) { cell(1); bytes(name, length(name) + 1); }
static void beginAt(const char *name, u64 address) {
    char full[48];
    u32 n = length(name);
    memcpy(full, name, n);
    full[n++] = '@';
    int started = 0;
    for (int shift = 60; shift >= 0; shift -= 4) {
        u32 digit = address >> shift & 15;
        if (digit || started || !shift) { started = 1; full[n++] = "0123456789abcdef"[digit]; }
    }
    full[n] = 0;
    begin(full);
}
static void end(void) { cell(2); }
static void property(const char *name, const void *value, u32 size) {
    cell(3); cell(size); cell(stringOffset(name)); bytes(value, size);
}
static void flag(const char *name) { property(name, "", 0); }
static void text(const char *name, const char *value) { property(name, value, length(value) + 1); }
#define cells(name, ...) do { \
        u32 values_[] = {__VA_ARGS__}; \
        cell(3); cell(sizeof values_); cell(stringOffset(name)); \
        for (u32 i_ = 0; i_ < sizeof values_ / 4; i_++) cell(values_[i_]); \
    } while (0)
#define PAIR(v) (u32)((v) >> 32), (u32)(v)

static u32 get16(const u8 *p) { return p[0] | p[1] << 8; }
static u32 get32(const u8 *p) { return get16(p) | get16(p + 2) << 16; }
static u64 get64(const u8 *p) { return get32(p) | (u64)get32(p + 4) << 32; }

typedef struct {
    u64 cpu[maxCPUs]; u32 cpus;
    u64 distributor, redistributors, messages; u32 redistributorsSize, firstMessage, messageCount;
    u64 config; u32 firstBus, lastBus;
    u64 low, lowSize, high, highSize, ports, portsSize, portsAt;
    u64 gpio; u32 gpioInterrupt;
} Machine;

static u8 readInterrupts(const u8 *table, Machine *m) {
    const u8 *limit = table + get32(table + 4);
    for (const u8 *p = table + 44; p + 2 <= limit; p += p[1]) {
        // What is read of each, below.
        u32 needed = p[0] == 11 ? 76 : p[0] == 12 || p[0] == 14 ? 16 : p[0] == 13 ? 24 : 2;
        if (p[1] < needed || p + p[1] > limit) return BadInterruptTable;
        if (p[0] == 11 && get32(p + 12) & 1) {
            if (m->cpus == maxCPUs) return BadInterruptTable;
            m->cpu[m->cpus++] = get64(p + 68);
        } else if (p[0] == 12) {
            m->distributor = get64(p + 8);
        } else if (p[0] == 13) {
            if (m->messages) return BadInterruptTable;
            m->messages = get64(p + 8);
            // Without the flag the numbers are to be read from the hardware, as Linux then does.
            if (get32(p + 16) & 1) { m->messageCount = get16(p + 20); m->firstMessage = get16(p + 22); }
        } else if (p[0] == 14) {
            if (m->redistributors) return BadInterruptTable;
            m->redistributors = get64(p + 4); m->redistributorsSize = get32(p + 12);
        }
    }
    return m->cpus && m->distributor && m->redistributors && m->messages ? 0 : IncompleteInterruptTable;
}

// The DSDT is code, but the resources in it are plain descriptors: found by their first bytes.
static u8 readResources(const u8 *table, Machine *m) {
    const u8 *limit = table + get32(table + 4);
    int gpio = 0;  // 1: inside its device, 2: address found, 3: interrupt found
    for (const u8 *p = table + 36; p + 12 <= limit; p++) {
        u64 left = limit - p;
        if (left >= 26 && get32(p) == 0x00001787) { if (m->lowSize) return NoPCIWindows; m->low = get32(p + 10); m->lowSize = get32(p + 22); p += 25; }
        else if (left >= 26 && get32(p) == 0x01001787) { if (m->portsSize) return NoPCIWindows; m->ports = get32(p + 10); m->portsAt = get32(p + 18) + m->ports; m->portsSize = get32(p + 22); p += 25; }
        else if (left >= 46 && get32(p) == 0x00002b8a) { if (m->highSize) return NoPCIWindows; m->high = get64(p + 14); m->highSize = get64(p + 38); p += 45; }
        else if (equal(p, "ARMH0061", 8)) gpio = 1;
        else if (gpio == 1 && p[0] == 0x86 && get16(p + 1) == 9) { m->gpio = get32(p + 4); gpio = 2; p += 11; }
        else if (gpio == 2 && p[0] == 0x89 && p[4] == 1) { m->gpioInterrupt = get32(p + 5); gpio = 3; }
    }
    if (!m->lowSize || !m->highSize || !m->portsSize) return NoPCIWindows;
    return gpio == 3 && m->gpioInterrupt >= 32 ? 0 : NoPowerButton;
}

// The table, if it has the name and is long enough for what is read of it.
static const u8 *checked(const u8 *table, const char *name, u32 needed) {
    return equal(table, name, 4) && get32(table + 4) >= needed ? table : 0;
}

static u8 buildTree(u8 *out, const u8 *rsdp, u32 divisor) {
    static Machine m;
    if (rsdp[15] < 2 || !get64(rsdp + 24)) return MissingTable;
    const u8 *root = (const u8 *)get64(rsdp + 24), *interrupts = 0, *pci = 0, *timer = 0, *fixed = 0;
    for (const u8 *p = root + 36; p + 8 <= root + get32(root + 4); p += 8) {
        const u8 *table = (const u8 *)get64(p);
        if (!interrupts) interrupts = checked(table, "APIC", 44);
        if (!pci) pci = checked(table, "MCFG", 60);
        if (!timer) timer = checked(table, "GTDT", 68);
        if (!fixed) fixed = checked(table, "FACP", 148);
    }
    const u8 *code = fixed ? (const u8 *)get64(fixed + 140) : 0;
    if (fixed && !code) code = (const u8 *)(u64)get32(fixed + 40);
    if (!interrupts || !pci || !timer || !code || !checked(code, "DSDT", 36)) return MissingTable;
    u8 problem = readInterrupts(interrupts, &m);
    if (!problem) problem = readResources(code, &m);
    if (problem) return problem;
    m.config = get64(pci + 44); m.firstBus = pci[54]; m.lastBus = pci[55];
    u32 physical = get32(timer + 56), virtual = get32(timer + 64);
    if (physical < 16 || physical > 31 || virtual < 16 || virtual > 31) return BadTimer;
    u32 psci = get16(fixed + 129);
    if (!(psci & 1)) return NoPSCI;
    u64 frequency;
    asm volatile("mrs %0, cntfrq_el0" : "=r"(frequency));
    frequency *= divisor;
    if (frequency >> 32) return ClockTooFast;

    tree = out; at = structStart;
    memset(out, 0, structStart);
    enum { gic = 1, msi, clock, gpio, level = 4 };
    begin("");
    text("compatible", "linux,dummy-virt");
    text("model", "HanaLima slow clock");  // the boot script looks for it
    cells("#address-cells", 2); cells("#size-cells", 2); cells("interrupt-parent", gic);
    begin("chosen"); end();
    begin("psci");
    property("compatible", "arm,psci-1.0\0arm,psci-0.2", 26);
    text("method", psci & 2 ? "hvc" : "smc");
    end();
    begin("cpus");
    cells("#address-cells", 2); cells("#size-cells", 0);
    for (u32 i = 0; i < m.cpus; i++) {
        beginAt("cpu", m.cpu[i]);
        text("device_type", "cpu"); text("compatible", "arm,armv8"); cells("reg", PAIR(m.cpu[i])); text("enable-method", "psci");
        end();
    }
    end();
    begin("timer");
    text("compatible", "arm,armv8-timer");
    flag("always-on");
    cells("clock-frequency", (u32)frequency);
    // Secure, physical, virtual, hypervisor; Linux uses the virtual one here.
    cells("interrupts", 1, 13, level, 1, physical - 16, level, 1, virtual - 16, level, 1, 10, level);
    end();
    beginAt("interrupt-controller", m.distributor);
    text("compatible", "arm,gic-v3");
    cells("#interrupt-cells", 3); flag("interrupt-controller"); cells("#address-cells", 2); cells("#size-cells", 2); flag("ranges");
    cells("reg", PAIR(m.distributor), 0, 0x10000, PAIR(m.redistributors), 0, m.redistributorsSize);
    cells("phandle", gic);
    beginAt("v2m", m.messages);
    text("compatible", "arm,gic-v2m-frame");
    flag("msi-controller"); cells("reg", PAIR(m.messages), 0, 0x1000);
    if (m.messageCount) { cells("arm,msi-base-spi", m.firstMessage); cells("arm,msi-num-spis", m.messageCount); }
    cells("phandle", msi);
    end();
    end();
    beginAt("pcie", m.config);
    text("compatible", "pci-host-ecam-generic"); text("device_type", "pci");
    cells("#address-cells", 3); cells("#size-cells", 2);
    cells("bus-range", m.firstBus, m.lastBus); cells("linux,pci-domain", 0); flag("dma-coherent");
    cells("reg", PAIR(m.config), 0, (m.lastBus - m.firstBus + 1) << 20); cells("msi-parent", msi);
    cells("ranges", 0x01000000, PAIR(m.ports), PAIR(m.portsAt), PAIR(m.portsSize),
          0x02000000, PAIR(m.low), PAIR(m.low), PAIR(m.lowSize),
          0x03000000, PAIR(m.high), PAIR(m.high), PAIR(m.highSize));
    end();
    begin("apb-pclk");
    text("compatible", "fixed-clock"); cells("#clock-cells", 0); cells("clock-frequency", 24000000); cells("phandle", clock);
    end();
    beginAt("gpio", m.gpio);
    property("compatible", "arm,pl061\0arm,primecell", 24);
    cells("reg", PAIR(m.gpio), 0, 0x1000); cells("interrupts", 0, m.gpioInterrupt - 32, level);
    cells("clocks", clock); text("clock-names", "apb_pclk"); cells("arm,primecell-periphid", 0x00041061);
    flag("gpio-controller"); cells("#gpio-cells", 2); flag("interrupt-controller"); cells("#interrupt-cells", 2); cells("phandle", gpio);
    end();
    begin("gpio-keys");
    text("compatible", "gpio-keys");
    begin("poweroff");
    text("label", "Power Button"); cells("linux,code", 116); cells("gpios", gpio, 6, 0);
    end();
    end();
    end();
    cell(9);

    u32 stringsStart = at, structSize = at - structStart;
    memcpy(tree + at, strings, stringsLength);
    u32 total = at + stringsLength;
    at = 0;
    cell(0xd00dfeed); cell(total); cell(structStart); cell(stringsStart); cell(headerSize);
    cell(17); cell(16); cell((u32)m.cpu[0]); cell(stringsLength); cell(structSize);
    return 0;
}
