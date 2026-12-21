import Foundation

/// Where a guest file lies on the fault disk, for picking bad sectors by path (docs/27 chapter 9,
/// stage 5B). The app runs `script` in the guest as the login user and parses its output here.
/// Only ext4 on the fault disk itself or on one of its partitions.
public struct GuestFileExtents: Equatable, Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case relativePath, notFound, notRegular, permission, noFaultDisk, notOnFaultDisk
        case unsupportedFilesystem(String)
        case noFilefrag
        /// The output was cut short or not in the expected form.
        case malformed
        case emptySelection
        /// Part of the selection has no usable sectors: a hole, or an extent `reason` names.
        case notAllocated(Extent.Problem?)
        case tooManyRanges
    }

    public struct Extent: Equatable, Sendable {
        public enum Problem: String, Equatable, Sendable {
            /// Not yet written to the disk (delalloc, unknown_loc): sync in the guest and look again.
            case notPlaced
            /// Allocated but never written: reads return zeros without touching the disk.
            case unwritten
            /// Shared, inline, compressed or encrypted extents: the sectors don't hold this file's bytes as they are.
            case notOwn
        }

        /// File sectors, from the start of the file.
        public let logical: UInt64
        /// Disk sectors, from the start of the fault disk (the partition start added).
        public let physical: UInt64
        public let count: UInt64
        public let problem: Problem?
    }

    /// The filesystem's device number, "major:minor".
    public let device: String
    public let partition: String?
    public let partitionStart: UInt64
    public let inode: UInt64
    public let size: UInt64
    /// `stat`'s `%y`, with nanoseconds: a rewrite within the same second still shows.
    public let mtime: String
    public let extents: [Extent]

    /// Larger positions are refused as malformed, so no sum below can overflow.
    static let limit: UInt64 = 1 << 48

    /// filefrag prints at most this many lines for the files we accept; more is refused.
    public static let maxLines = 4096

    /// Paths with a line break or NUL can't be passed through `sh -s` intact.
    public static func script(path: String, serial: String) -> String? {
        guard !path.unicodeScalars.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\0" }) else { return nil }
        return """
        LC_ALL=C; export LC_ALL
        PATH="$PATH:/usr/sbin:/sbin"
        p=\(FileTransfer.singleQuoted(path)); serial=\(FileTransfer.singleQuoted(serial))
        fail() { echo "error=$1"; exit 0; }
        case "$p" in /*) ;; *) fail relativePath ;; esac
        [ -e "$p" ] || fail notFound
        [ -f "$p" ] || fail notRegular
        [ -r "$p" ] || fail permission
        exec 3<"$p"
        disk=$(readlink -f "/dev/disk/by-id/virtio-$serial") && [ -b "$disk" ] || fail noFaultDisk
        name=${disk##*/}
        ddev=$(cat "/sys/class/block/$name/dev") || fail noFaultDisk
        # Every command inherits descriptor 3, so /proc/self/fdinfo/3 describes the file.
        mnt=$(awk '$1 == "mnt_id:" { print $2 }' /proc/self/fdinfo/3)
        info=$(awk -v id="$mnt" '$1 == id { print $3; for (i = 7; i <= NF; i++) if ($i == "-") { print $(i + 1); break } }' /proc/self/mountinfo)
        fsdev=$(echo "$info" | sed -n 1p); fstype=$(echo "$info" | sed -n 2p)
        [ -n "$fsdev" ] || fail notOnFaultDisk
        if [ "$fsdev" = "$ddev" ]; then
            part=; start=0
        else
            sys=$(readlink -f "/sys/dev/block/$fsdev")
            [ -f "$sys/partition" ] && [ "$(cat "$sys/../dev" 2>/dev/null)" = "$ddev" ] || fail notOnFaultDisk
            part=${sys##*/}; start=$(cat "$sys/start")
        fi
        [ "$fstype" = ext4 ] || fail "unsupportedFilesystem:$fstype"
        command -v filefrag >/dev/null 2>&1 || fail noFilefrag
        echo ok
        echo "device=$fsdev"
        echo "partition=$part"
        echo "start=$start"
        stat -L -c 'inode=%i
        size=%s
        mtime=%y' /proc/self/fd/3
        echo --filefrag
        filefrag -v -b512 /proc/self/fd/3 2>&1
        echo "status=$?"
        """
    }

    /// The script's stdout, line by line.
    public static func parse(_ lines: [String]) throws(Failure) -> GuestFileExtents {
        guard lines.count <= maxLines, let first = lines.first else { throw .malformed }
        if first.hasPrefix("error=") {
            let code = first.dropFirst(6)
            switch code {
            case "relativePath": throw .relativePath
            case "notFound": throw .notFound
            case "notRegular": throw .notRegular
            case "permission": throw .permission
            case "noFaultDisk": throw .noFaultDisk
            case "notOnFaultDisk": throw .notOnFaultDisk
            case "noFilefrag": throw .noFilefrag
            default:
                if code.hasPrefix("unsupportedFilesystem:") { throw .unsupportedFilesystem(String(code.dropFirst(22))) }
                throw .malformed
            }
        }
        guard first == "ok", let split = lines.firstIndex(of: "--filefrag"), lines.last == "status=0" else { throw .malformed }
        var fields: [String: String] = [:]
        for line in lines[1..<split] {
            guard let eq = line.firstIndex(of: "=") else { throw .malformed }
            fields[String(line[..<eq])] = String(line[line.index(after: eq)...])
        }
        guard let start = fields["start"].flatMap(UInt64.init), let inode = fields["inode"].flatMap(UInt64.init),
              let size = fields["size"].flatMap(UInt64.init), let mtime = fields["mtime"], !mtime.isEmpty,
              start < limit, size < limit * UInt64(FaultDiskRequest.sectorSize),
              let partition = fields["partition"], let device = fields["device"], !device.isEmpty else { throw .malformed }
        let extents = try parseFilefrag(lines[(split + 1)..<(lines.count - 1)], partitionStart: start)
        return GuestFileExtents(device: device, partition: partition.isEmpty ? nil : partition, partitionStart: start,
                                inode: inode, size: size, mtime: mtime, extents: extents)
    }

    /// `filefrag -v -b512`: positions and lengths in 512-byte units, relative to the filesystem.
    private static func parseFilefrag(_ lines: ArraySlice<String>, partitionStart: UInt64) throws(Failure) -> [Extent] {
        guard lines.contains(where: { $0.hasPrefix("File size of ") && ($0.hasSuffix(" blocks of 512 bytes)") || $0.hasSuffix(" block of 512 bytes)")) }),
              lines.contains(where: { $0.hasPrefix(" ext:") }) else { throw .malformed }
        var extents: [Extent] = []
        for line in lines {
            let columns = line.split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard columns.count >= 5, UInt64(columns[0]) != nil else { continue }
            // ext: logical a..b: physical c..d: length: [expected:] flags
            let logical = columns[1].components(separatedBy: "..").compactMap { UInt64($0.trimmingCharacters(in: .whitespaces)) }
            let physical = columns[2].components(separatedBy: "..").compactMap { UInt64($0.trimmingCharacters(in: .whitespaces)) }
            guard logical.count == 2, physical.count == 2, logical[1] >= logical[0], logical[1] < limit,
                  physical[0] < limit, physical[1] < limit, let length = UInt64(columns[3]) else {
                throw .malformed
            }
            let flags = Set(columns.last!.split(separator: ",").map(String.init))
            let problem = try problem(flags)
            // A placed extent's length matches its logical span; unplaced ones report 0.
            let count = logical[1] - logical[0] + 1
            guard problem == .notPlaced || (length == count && physical[1] >= physical[0] && physical[1] - physical[0] + 1 == count) else {
                throw .malformed
            }
            extents.append(Extent(logical: logical[0], physical: partitionStart + physical[0], count: count, problem: problem))
        }
        return extents
    }

    private static func problem(_ flags: Set<String>) throws(Failure) -> Extent.Problem? {
        let known: Set = ["last", "eof", "merged", "unknown_loc", "delalloc", "unwritten", "inline", "tail_packed",
                          "shared", "encoded", "encrypted", "not_aligned"]
        guard flags.isSubset(of: known) else { throw .malformed }
        if !flags.isDisjoint(with: ["unknown_loc", "delalloc"]) { return .notPlaced }
        if !flags.isDisjoint(with: ["inline", "tail_packed", "shared", "encoded", "encrypted", "not_aligned"]) { return .notOwn }
        if flags.contains("unwritten") { return .unwritten }
        return nil
    }

    /// Whether `other` is a fresh look at the same file, unchanged: a pick is checked again
    /// just before it is added, and dropped if the file moved or changed.
    public func sameFile(as other: GuestFileExtents) -> Bool {
        device == other.device && partitionStart == other.partitionStart && inode == other.inode
            && size == other.size && mtime == other.mtime
    }

    /// Disk sectors under bytes `offset..<offset + length` of the file, clipped to the file's
    /// size. Every sector must lie in a usable extent.
    public func ranges(offset: UInt64, length: UInt64) throws(Failure) -> [SectorRange] {
        let sector = UInt64(FaultDiskRequest.sectorSize)
        let end = min(size, offset.addingReportingOverflow(length).overflow ? .max : offset + length)
        guard offset < end else { throw .emptySelection }
        var next = offset / sector
        let last = (end + sector - 1) / sector
        var ranges: [SectorRange] = []
        for extent in extents where extent.logical + extent.count > next && extent.logical < last {
            guard extent.logical <= next else { throw .notAllocated(nil) }
            guard extent.problem == nil else { throw .notAllocated(extent.problem) }
            let stop = min(last, extent.logical + extent.count)
            let range = SectorRange(start: extent.physical + (next - extent.logical), count: stop - next)
            if let previous = ranges.last, previous.end == range.start {
                ranges[ranges.count - 1] = SectorRange(start: previous.start, count: previous.count + range.count)
            } else {
                ranges.append(range)
            }
            next = stop
            if next == last { break }
        }
        guard next == last else { throw .notAllocated(nil) }
        guard ranges.count <= BadSectorTable.maxRangesPerEntry else { throw .tooManyRanges }
        return ranges
    }
}
