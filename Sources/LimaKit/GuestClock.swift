import Foundation

/// A guest with a clock of its own (docs/36), on HanaLima's driver only. Slower than the Mac's:
/// Linux is told that its timer ticks `divisor` times faster than it does. At another date: the
/// machine's clock, which Linux starts from, is set before the guest boots.
///
/// The firmware first starts a small program (`Driver/ClockBoot`) from a disk image that the
/// driver attaches, and that program starts the guest's own boot loader. The guest's disk and its
/// `vz-efi` stay as they are: the boot runs on a variable store of its own.
public enum GuestClock {
    public struct Setting: Equatable, Sendable {
        /// How many times slower than the Mac's.
        public var divisor: Int
        /// The date each start of the VM begins at; nil: the Mac's.
        public var start: Date?

        public init(divisor: Int = 1, start: Date? = nil) {
            self.divisor = divisor
            self.start = start
        }

        public var isTheMacs: Bool { self == Setting() }
    }

    /// `vmOpts.hanalima.clockStart`: a UTC date such as "2038-01-19T03:10:00Z". Absent or empty: the Mac's.
    public static let startExpression = ".vmOpts.hanalima.clockStart"
    /// 2038-01-19 03:10:00 UTC, four minutes before a signed 32-bit count of seconds overflows (after 03:14:07).
    public static let before2038 = Date(timeIntervalSince1970: 2_147_483_400)
    /// The machine's clock ends in 2106. The guest's systemd takes less: 15 years from when it was made.
    public static let latestStart = Date(timeIntervalSince1970: 4_102_444_799)

    /// The setting's value: nil when absent or empty, an error for what isn't a date in range.
    public static func start(_ value: JSONValue?) throws -> Date? {
        guard let value, value != .string("") else { return nil }
        // Foundation takes February 30, fractions and text after the date: hence the way back.
        guard let text = value.stringValue, let date = try? Date(text, strategy: .iso8601), self.text(date) == text,
              (0...latestStart.timeIntervalSince1970).contains(date.timeIntervalSince1970) else {
            throw ExternalDisk.Failure(message: "clockStart must be a UTC date before 2100, such as \(text(before2038))")
        }
        return date
    }

    /// The settings in lima.yaml's `vmOpts.hanalima`; nil for ones the driver refuses.
    public static func setting(_ options: JSONValue?) -> Setting? {
        guard let divisor = divisor(options?["clockDivisor"]) else { return nil }
        do { return Setting(divisor: divisor, start: try start(options?["clockStart"])) } catch { return nil }
    }

    public static func text(_ start: Date?) -> String { start?.formatted(.iso8601) ?? "" }

    /// `vmOpts.hanalima.clockDivisor` in lima.yaml. Absent or 1: the Mac's speed.
    public static let setExpression = ".vmOpts.hanalima.clockDivisor"
    /// Half, a quarter, a fifth and a tenth of the Mac's speed: the ones tried. No slower ones: at a
    /// tenth a VM without NIC 0 already takes most of the 10 minutes Lima waits for a start.
    public static let divisors = [2, 4, 5, 10]
    /// What the guest sees as its machine model; the boot script looks for it.
    public static let model = "HanaLima slow clock"

    /// Names ending in ".tmp" are skipped by `limactl clone` (see `Disposable`).
    static let imageName = "hanalima-clock.img.tmp"
    static let storeName = "vz-efi.hanalima-clock.tmp"

    /// The setting's value, 1 when absent; nil for one that means nothing.
    public static func divisor(_ value: JSONValue?) -> Int? {
        guard let value else { return 1 }
        guard let number = value.intValue, number == 1 || divisors.contains(number) else { return nil }
        return number
    }

    /// One boot's files, deleted when it ends unless a later boot has made its own by then.
    public struct Files: Sendable {
        public let image: URL
        public let store: URL
        let inodes: [UInt64]
    }

    /// `disk`: what the guest boots from. `createStore` makes an empty variable store at the URL (Virtualization's, so the driver's).
    public static func prepare(instanceDir: URL, disk: URL, clock: Setting, createStore: (URL) throws -> Void) throws -> Files {
        removeLeftovers(instanceDir: instanceDir)
        let image = instanceDir.appending(path: imageName), store = instanceDir.appending(path: storeName)
        do {
            guard let program = Data(base64Encoded: ClockBootProgram.base64, options: .ignoreUnknownCharacters) else {
                throw ExternalDisk.Failure(message: "the boot program for the guest's clock is damaged")
            }
            guard let partition = try ClockBootDisk.efiPartition(of: disk) else {
                throw ExternalDisk.Failure(message: "\(failurePrefix)no EFI partition was found on \(disk.path)")
            }
            try ClockBootDisk.image(program: program, clock: clock, partition: partition.id).write(to: image)
            try createStore(store)
            var variables = try EFIVariableStore(Data(contentsOf: store))
            try variables.append("Boot0000", ClockBootDisk.bootEntry)
            try variables.append("BootOrder", Data([0, 0]))
            try variables.data.write(to: store)
            return Files(image: image, store: store, inodes: try [image, store].map {
                guard let inode = Disposable.inode($0) else { throw ExternalDisk.Failure(message: "\($0.lastPathComponent) vanished") }
                return inode
            })
        } catch {
            removeLeftovers(instanceDir: instanceDir)
            throw error
        }
    }

    public static func discard(_ files: Files) {
        for (url, inode) in zip([files.image, files.store], files.inodes) {
            Disposable.removeIfSame(url, inode: inode)
        }
    }

    public static func removeLeftovers(instanceDir: URL) {
        for name in [imageName, storeName] { try? FileManager.default.removeItem(at: instanceDir.appending(path: name)) }
    }

    /// Why the boot program gave up and powered the VM off, or nil if it didn't.
    public static func failure(_ files: Files) -> String? {
        guard let data = try? Data(contentsOf: files.store), let store = try? EFIVariableStore(data),
              let code = store.value(failureVariable, vendor: EFIVariableStore.ownID)?.first else { return nil }
        return "\(failurePrefix)\(reason(code: Int(code)))"
    }

    /// What the guest sees as the serial number of the boot program's disk.
    public static let diskID = "hanalima-clock"
    static let failureVariable = "HanaLimaClock"
    /// The same as the guest sees it, under /sys/firmware/efi/efivars.
    public static let failureFile = "\(failureVariable)-6f1c7a52-3d0e-4b8a-9c41-7e25d80b63f4"
    public static let failurePrefix = "the guest's clock can't be set: "

    /// The numbers are those in `Driver/ClockBoot/clockboot.c`.
    static func reason(code: Int) -> String {
        let reasons = [
            "its settings are missing from the boot disk", "the firmware gave no ACPI tables", "an ACPI table is missing",
            "the interrupt table is unlike the known ones", "the interrupt table is incomplete",
            "the PCI windows weren't found", "the power button wasn't found", "the timer table is unlike the known ones",
            "the firmware has no PSCI", "the timer would be too fast", "no memory", "the firmware refused the device tree",
            "no boot loader was found on the guest's disk, or it returned",
            "the firmware didn't take the date",
            // Told by the boot script (`BootScripts.guestClock`).
            "the guest changed its date. Its systemd takes no date more than 15 years after it was made; otherwise something else in the guest set it",
            "a time service in the guest is still running",
            "the guest started without the boot program",
        ]
        return reasons.indices.contains(code - 1) ? reasons[code - 1] : "error \(code)"
    }
}

/// The disk the firmware starts first: an MBR and one FAT12 partition.
enum ClockBootDisk {
    /// The GUID and place of the EFI partition on a raw disk with a GPT, as Linux images have.
    static func efiPartition(of disk: URL) throws -> (id: Data, start: UInt64, end: UInt64)? {
        let file = try FileHandle(forReadingFrom: disk)
        defer { try? file.close() }
        func read(_ sector: UInt64, _ count: Int) throws -> [UInt8] {
            try file.seek(toOffset: sector * 512)
            return [UInt8](try file.read(upToCount: count) ?? Data())
        }
        func number(_ bytes: ArraySlice<UInt8>) -> UInt64 { bytes.reversed().reduce(0) { $0 << 8 | UInt64($1) } }
        let header = try read(1, 512)
        guard header.count == 512, header.starts(with: "EFI PART".utf8) else { return nil }
        let first = number(header[72..<80]), count = Int(number(header[80..<84])), size = Int(number(header[84..<88]))
        guard first < 1 << 40, (1...1024).contains(count), (128...1024).contains(size) else { return nil }
        let entries = try read(first, count * size)
        let type: [UInt8] = [0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11, 0xBA, 0x4B, 0, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B]
        for at in stride(from: 0, to: entries.count - size + 1, by: size) where Array(entries[at..<at + 16]) == type {
            return (Data(entries[at + 16..<at + 32]), number(entries[at + 32..<at + 40]), number(entries[at + 40..<at + 48]))
        }
        return nil
    }

    private static let sector = 512, start = 64, sectors = 2048, fatSectors = 6, rootEntries = 64
    private static let signature = Array("HLCK".utf8)
    private static let loader = "\\EFI\\BOOT\\BOOTAA64.EFI"

    static func image(program: Data, clock: GuestClock.Setting, partition: Data) -> Data {
        // Clusters are one sector long and numbered from 2.
        let dataStart = 1 + 2 * fatSectors + rootEntries * 32 / sector
        var volume = [UInt8](repeating: 0, count: sectors * sector)
        var table: [Int] = [0xFF8, 0xFFF]
        func put(_ bytes: [UInt8], at offset: Int) { volume.replaceSubrange(offset..<offset + bytes.count, with: bytes) }
        /// Stores the bytes in new clusters in a row; returns the first.
        func store(_ bytes: [UInt8]) -> Int {
            let first = table.count, count = max(1, (bytes.count + sector - 1) / sector)
            put(bytes, at: (dataStart + first - 2) * sector)
            table += (1..<count).map { first + $0 } + [0xFFF]
            return first
        }
        func entry(_ name: String, attributes: UInt8, cluster: Int, size: Int = 0) -> [UInt8] {
            Array(name.utf8) + [attributes] + [UInt8](repeating: 0, count: 14) + le(UInt16(cluster)) + le(UInt32(size))
        }
        let directory: UInt8 = 0x10, file: UInt8 = 0x20
        let efi = store([UInt8](repeating: 0, count: sector)), boot = store([UInt8](repeating: 0, count: sector))
        let programAt = store(Array(program)), settings = le(UInt32(clock.divisor)) + [UInt8](partition) + le(UInt32(clock.start?.timeIntervalSince1970 ?? 0)), settingsAt = store(settings)
        put(entry(".          ", attributes: directory, cluster: efi) + entry("..         ", attributes: directory, cluster: 0)
            + entry("BOOT       ", attributes: directory, cluster: boot), at: (dataStart + efi - 2) * sector)
        put(entry(".          ", attributes: directory, cluster: boot) + entry("..         ", attributes: directory, cluster: efi)
            + entry("BOOTAA64EFI", attributes: file, cluster: programAt, size: program.count), at: (dataStart + boot - 2) * sector)
        put(entry("EFI        ", attributes: directory, cluster: efi) + entry("CLOCK   BIN", attributes: file, cluster: settingsAt, size: settings.count),
            at: (1 + 2 * fatSectors) * sector)

        put([0xEB, 0x3C, 0x90] + Array("HANALIMA".utf8) + le(UInt16(sector)) + [1] + le(UInt16(1)) + [2] + le(UInt16(rootEntries))
            + le(UInt16(sectors)) + [0xF8] + le(UInt16(fatSectors)) + le(UInt16(32)) + le(UInt16(2)) + le(UInt32(start)) + le(UInt32(0))
            + [0x80, 0, 0x29] + signature + Array("HANALIMA   FAT12   ".utf8), at: 0)
        put([0x55, 0xAA], at: 510)
        var fat = [UInt8](repeating: 0, count: fatSectors * sector)
        for (i, value) in table.enumerated() {
            let at = i * 3 / 2
            if i % 2 == 0 { fat[at] = UInt8(value & 0xFF); fat[at + 1] |= UInt8(value >> 8) }
            else { fat[at] |= UInt8(value & 0xF) << 4; fat[at + 1] = UInt8(value >> 4) }
        }
        put(fat, at: sector)
        put(fat, at: (1 + fatSectors) * sector)

        var disk = [UInt8](repeating: 0, count: start * sector)
        disk.replaceSubrange(440..<444, with: signature)
        disk.replaceSubrange(446..<462, with: [0, 0xFE, 0xFF, 0xFF, 0xEF, 0xFE, 0xFF, 0xFF] + le(UInt32(start)) + le(UInt32(sectors)))
        disk.replaceSubrange(510..<512, with: [0x55, 0xAA])
        return Data(disk + volume)
    }

    /// An EFI_LOAD_OPTION naming the partition by the disk's signature, whatever bus it is on.
    static var bootEntry: Data {
        let name = utf16(loader)
        let partition: [UInt8] = [4, 1, 42, 0] + le(UInt32(1)) + le(UInt64(start)) + le(UInt64(sectors)) + signature + [UInt8](repeating: 0, count: 12) + [1, 1]
        let path = partition + [4, 4] + le(UInt16(4 + name.count)) + name + [0x7F, 0xFF, 4, 0]
        return Data(le(UInt32(1)) + le(UInt16(path.count)) + utf16("HanaLima") + path)
    }
}

/// The variable store Virtualization keeps for the firmware: EDK2's authenticated format. It is
/// not documented for macOS, so anything unexpected is an error.
struct EFIVariableStore {
    private(set) var data: Data
    /// Where the next variable goes, and the end of the space for them.
    private var next: Int
    private let end: Int
    private var values: [Name: Data] = [:]
    private struct Name: Hashable { var text: String, vendor: [UInt8] }

    private static let header = 0x48, first = 0x64, variableHeader = 60, added: UInt8 = 0x3F
    private static let storeID: [UInt8] = [0x78, 0x2C, 0xF3, 0xAA, 0x7B, 0x94, 0x9A, 0x43, 0xA1, 0x80, 0x2E, 0x14, 0x4E, 0xC3, 0x77, 0x92]
    /// `ownID` in clockboot.c.
    static let ownID: [UInt8] = [0x52, 0x7A, 0x1C, 0x6F, 0x0E, 0x3D, 0x8A, 0x4B, 0x9C, 0x41, 0x7E, 0x25, 0xD8, 0x0B, 0x63, 0xF4]
    static let globalID: [UInt8] = [0x61, 0xDF, 0xE4, 0x8B, 0xCA, 0x93, 0xD2, 0x11, 0xAA, 0x0D, 0, 0xE0, 0x98, 3, 0x2B, 0x8C]
    private static let unknown = ExternalDisk.Failure(message: "\(GuestClock.failurePrefix)this version of macOS keeps its EFI variables in a format that HanaLima doesn't know")

    init(_ data: Data) throws {
        let bytes = [UInt8](data)
        func number(_ at: Int) -> Int { (0..<4).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }
        guard bytes.count > Self.first, Array(bytes[Self.header..<Self.header + 16]) == Self.storeID,
              bytes[0x5C] == 0x5A, bytes[0x5D] == 0xFE else { throw Self.unknown }
        end = Self.header + number(0x58)
        guard end > Self.first, end <= bytes.count else { throw Self.unknown }
        var at = Self.first
        while at + Self.variableHeader <= end, bytes[at] == 0xAA, bytes[at + 1] == 0x55 {
            let nameSize = number(at + 36), size = number(at + 40), name = at + Self.variableHeader
            guard nameSize <= end, size <= end, name + nameSize + size <= end else { throw Self.unknown }
            if bytes[at + 2] == Self.added {
                let text = fromUTF16(bytes[name..<name + nameSize])
                values[Name(text: text, vendor: Array(bytes[at + 44..<name]))] = Data(bytes[name + nameSize..<name + nameSize + size])
            }
            at = (name + nameSize + size + 3) & ~3
        }
        guard at < end, bytes[at] == 0xFF else { throw Self.unknown }
        next = at
        self.data = Data(bytes)
    }

    func value(_ name: String, vendor: [UInt8] = globalID) -> Data? { values[Name(text: name, vendor: vendor)] }

    /// Adds a variable that isn't there yet.
    mutating func append(_ name: String, vendor: [UInt8] = globalID, _ value: Data) throws {
        guard self.value(name, vendor: vendor) == nil else { throw Self.unknown }
        let text = utf16(name)
        let variable: [UInt8] = [0xAA, 0x55, Self.added, 0] + le(UInt32(7)) + [UInt8](repeating: 0, count: 28)
            + le(UInt32(text.count)) + le(UInt32(value.count)) + vendor + text + [UInt8](value)
        guard next + variable.count + 3 < end else { throw Self.unknown }
        data.replaceSubrange(next..<next + variable.count, with: variable)
        next = (next + variable.count + 3) & ~3
        values[Name(text: name, vendor: vendor)] = value
    }
}

private func le<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.littleEndian, Array.init) }
/// Little-endian, with the NUL at the end.
private func utf16(_ text: String) -> [UInt8] { (Array(text.utf16) + [0]).flatMap { le($0) } }
private func fromUTF16(_ bytes: ArraySlice<UInt8>) -> String {
    let units = stride(from: bytes.startIndex, to: bytes.endIndex - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
    return String(decoding: units.prefix { $0 != 0 }, as: UTF16.self)
}
