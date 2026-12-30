// Boots a Linux guest with a clock of its own (docs/36). The firmware starts this from a small disk
// that the driver attaches. For a date, it sets the machine's clock. For a slow clock, it builds a device tree from this boot's own ACPI tables, whose
// timer is said to run `divisor` times faster than it does, and starts the guest's boot loader.
// Linux prefers the device tree to ACPI, and its timer frequency to the CPU's register.
//
// Nothing on the guest's disk is read here but its boot loader, and nothing is written.
// If the tables aren't as expected, it leaves the reason in a variable, which the driver reads,
// and powers off. Build: scripts/build-clockboot.sh.

typedef unsigned long long u64;
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;
typedef void *Handle;
typedef struct { u32 a; u16 b, c; u8 d[8]; } Guid;

static Guid loadedImageID = {0x5B1B31A1, 0x9562, 0x11d2, {0x8E, 0x3F, 0, 0xA0, 0xC9, 0x69, 0x72, 0x3B}};
static Guid fileSystemID = {0x964e5b22, 0x6459, 0x11d2, {0x8e, 0x39, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b}};
static Guid devicePathID = {0x09576e91, 0x6d3f, 0x11d2, {0x8e, 0x39, 0, 0xa0, 0xc9, 0x69, 0x72, 0x3b}};
static Guid deviceTreeID = {0xb1b621d5, 0xf19c, 0x41a5, {0x83, 0x0b, 0xd9, 0x15, 0x2c, 0x69, 0xaa, 0xe0}};
static Guid acpiID = {0x8868e871, 0xe4f1, 0x11d3, {0xbc, 0x22, 0, 0x80, 0xc7, 0x3c, 0x88, 0x81}};
// HanaLima's own: the firmware takes only the variables it knows under its global one.
static Guid ownID = {0x6f1c7a52, 0x3d0e, 0x4b8a, {0x9c, 0x41, 0x7e, 0x25, 0xd8, 0x0b, 0x63, 0xf4}};
static Guid globalID = {0x8BE4DF61, 0x93CA, 0x11d2, {0xAA, 0x0D, 0, 0xE0, 0x98, 0x03, 0x2B, 0x8C}};

typedef struct { u64 header[3]; void *call[45]; } Services;
enum { AllocatePool = 5, HandleProtocol = 16, InstallConfigurationTable = 21, LoadImage = 22, StartImage = 23, LocateHandleBuffer = 36 };
enum { GetTime = 0, SetTime = 1, GetVariable = 6, SetVariable = 8, ResetSystem = 10 };
typedef struct { Guid id; void *table; } Configuration;
typedef struct {
    u64 header[3];
    u16 *vendor; u32 revision;
    Handle inHandle; void *in; Handle outHandle; void *out; Handle errorHandle; void *error;
    Services *runtime, *boot;
    u64 configurations; Configuration *configuration;
} SystemTable;
typedef struct { u32 revision; Handle parent; SystemTable *system; Handle device; } LoadedImage;
typedef struct File {
    u64 revision;
    u64 (*open)(struct File *, struct File **, const u16 *, u64, u64);
    u64 (*close)(struct File *);
    u64 (*delete)(struct File *);
    u64 (*read)(struct File *, u64 *, void *);
} File;
typedef struct FileSystem { u64 revision; u64 (*openVolume)(struct FileSystem *, File **); } FileSystem;

static SystemTable *efi;
#define BOOT(n, ...) (((u64 (*)())efi->boot->call[n])(__VA_ARGS__))
#define RUNTIME(n, ...) (((u64 (*)())efi->runtime->call[n])(__VA_ARGS__))
#define NAME(s) ((const u16 *)L##s)

void *memcpy(void *to, const void *from, u64 n) {
    volatile u8 *t = to;
    for (const u8 *f = from; n--;) *t++ = *f++;
    return to;
}
void *memset(void *to, int value, u64 n) {
    for (volatile u8 *t = to; n--;) *t++ = value;
    return to;
}
static int equal(const void *a, const void *b, u64 n) {
    for (const u8 *x = a, *y = b; n--;) if (*x++ != *y++) return 0;
    return 1;
}

// Why it gave up; `GuestClock.reason(code:)` has the words.
enum {
    NoSettings = 1, NoACPI, MissingTable, BadInterruptTable, IncompleteInterruptTable, NoPCIWindows, NoPowerButton,
    BadTimer, NoPSCI, ClockTooFast, NoMemory, Refused, NoBootLoader, NoDate,
};

static void giveUp(u8 reason) {
    RUNTIME(SetVariable, NAME("HanaLimaClock"), &ownID, 7, 1, &reason);
    RUNTIME(ResetSystem, 2 /* shut down */, 0, 0, 0);
    for (;;) asm volatile("wfi");
}

#include "devicetree.h"

static File *openRoot(Handle volume) {
    FileSystem *system = 0;
    File *root = 0;
    if (BOOT(HandleProtocol, volume, &fileSystemID, &system) || system->openVolume(system, &root)) return 0;
    return root;
}

// What the driver asks for: `ClockBootDisk.settings`.
// `start`: the date to begin at, in seconds since 1970, or 0.
typedef struct { u32 divisor; u8 partition[16]; u32 start; } Settings;

static int readSettings(Handle volume, Settings *settings) {
    File *root = openRoot(volume), *file;
    u64 size = sizeof *settings;
    return root && !root->open(root, &file, NAME("\\CLOCK.BIN"), 1, 0) && !file->read(file, &size, settings)
        && size == sizeof *settings && settings->divisor;
}

// The volume's device path and its length without the end node, or 0. `isGuests`: whether the
// path names the partition with this GUID.
static u8 *volumePath(Handle volume, const u8 *partition, u64 *length, int *isGuests) {
    u8 *path = 0;
    if (BOOT(HandleProtocol, volume, &devicePathID, &path)) return 0;
    *length = 0;
    *isGuests = 0;
    for (u8 *node = path; node[0] != 0x7f; node = path + *length) {
        u32 size = node[2] | node[3] << 8;
        if (size < 4 || *length + size > 4096) return 0;
        if (node[0] == 4 && node[1] == 1 && size == 42 && node[41] == 2) *isGuests = equal(node + 24, partition, 16);
        *length += size;
    }
    return path;
}

// The volume's path followed by a node with the file's name.
static u8 *filePath(const u8 *path, u64 length, const u16 *name) {
    u8 *full = 0;
    u64 nameSize = 2;
    for (const u16 *p = name; *p; p++) nameSize += 2;
    if (BOOT(AllocatePool, 4, length + nameSize + 8, &full)) return 0;
    memcpy(full, path, length);
    u8 *node = full + length;
    node[0] = 4; node[1] = 4; node[2] = nameSize + 4; node[3] = (nameSize + 4) >> 8;
    memcpy(node + 4, name, nameSize);
    u8 *end = node + 4 + nameSize;
    end[0] = 0x7f; end[1] = 0xff; end[2] = 4; end[3] = 0;
    return full;
}

// Only from the VM's own disk: another one may have a boot loader too.
static void startGuest(Handle me, const u8 *partition) {
    // The distributions' own first: the fallback of the last one may write boot entries and reset.
    static const u16 *const loaders[] = {
        NAME("\\EFI\\ubuntu\\shimaa64.efi"), NAME("\\EFI\\fedora\\shimaa64.efi"), NAME("\\EFI\\BOOT\\BOOTAA64.EFI"),
    };
    u64 count = 0;
    Handle *volumes = 0;
    if (BOOT(LocateHandleBuffer, 2, &fileSystemID, 0, &count, &volumes)) return;
    for (u64 v = 0; v < count; v++) {
        u64 length;
        int isGuests;
        u8 *volume = volumePath(volumes[v], partition, &length, &isGuests);
        if (!volume || !isGuests) continue;
        File *root = openRoot(volumes[v]), *file;
        for (u64 l = 0; root && l < sizeof loaders / sizeof *loaders; l++) {
            if (root->open(root, &file, loaders[l], 1, 0)) continue;
            file->close(file);
            u8 *path = filePath(volume, length, loaders[l]);
            Handle image = 0;
            if (path && !BOOT(LoadImage, 0, me, path, 0, 0, &image)) BOOT(StartImage, image, 0, 0);
        }
        return;  // a copy of this disk, attached after it, has the same partition
    }
}

typedef struct { u16 year; u8 month, day, hour, minute, second, pad; u32 nanosecond; u16 zone; u8 daylight, pad2; } Time;

// Days to a date by the usual arithmetic on 400-year eras, whose years begin in March.
static void setDate(u32 start) {
    static const u16 *const done = NAME("HanaLimaDate");
    static Time time, now;
    u8 one = 1;
    u64 size = sizeof one;
    // A guest that restarts goes on from where it was: the machine's clock has run on.
    if (!RUNTIME(GetVariable, done, &ownID, 0, &size, &one)) return;
    if (RUNTIME(GetTime, &time, 0)) giveUp(NoDate);  // for its time zone
    u32 day = start / 86400 + 719468, era = day / 146097, inEra = day - era * 146097, second = start % 86400;
    u32 year = (inEra - inEra / 1460 + inEra / 36524 - inEra / 146096) / 365;
    u32 inYear = inEra - (365 * year + year / 4 - year / 100), month = (5 * inYear + 2) / 153;
    time.day = inYear - (153 * month + 2) / 5 + 1;
    time.month = month < 10 ? month + 3 : month - 9;
    time.year = year + era * 400 + (time.month <= 2);
    time.hour = second / 3600; time.minute = second / 60 % 60; time.second = second % 60;
    time.nanosecond = 0;
    if (RUNTIME(SetTime, &time) || RUNTIME(GetTime, &now, 0) || now.year != time.year || now.month != time.month
        || RUNTIME(SetVariable, done, &ownID, 7, sizeof one, &one)) giveUp(NoDate);
}

static void slowDown(u32 divisor) {
    u8 *rsdp = 0, *tree = 0;
    for (u64 i = 0; i < efi->configurations; i++)
        if (equal(&efi->configuration[i].id, &acpiID, 16)) rsdp = efi->configuration[i].table;
    if (!rsdp) giveUp(NoACPI);
    // ACPI reclaim memory: the kernel keeps it until it has read the tree.
    if (BOOT(AllocatePool, 9, treeCapacity, &tree)) giveUp(NoMemory);
    u8 reason = buildTree(tree, rsdp, divisor);
    if (reason) giveUp(reason);
    if (BOOT(InstallConfigurationTable, &deviceTreeID, tree)) giveUp(Refused);
}

u64 efi_main(Handle me, SystemTable *system) {
    efi = system;
    LoadedImage *own = 0;
    Settings settings;
    if (BOOT(HandleProtocol, me, &loadedImageID, &own) || !readSettings(own->device, &settings)) giveUp(NoSettings);
    if (settings.start) setDate(settings.start);
    if (settings.divisor > 1) slowDown(settings.divisor);
    // A guest that restarts comes back here, whatever its boot loader made of the boot order.
    u16 current;
    u64 size = sizeof current;
    if (!RUNTIME(GetVariable, NAME("BootCurrent"), &globalID, 0, &size, &current))
        RUNTIME(SetVariable, NAME("BootNext"), &globalID, 7, size, &current);
    startGuest(me, settings.partition);
    giveUp(NoBootLoader);
    return 1;
}
