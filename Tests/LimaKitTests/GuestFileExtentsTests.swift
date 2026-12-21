import Foundation
@testable import LimaKit
import Testing

/// Outputs captured from Alpine and Ubuntu 26.04 guests on 2026-12-21 (docs/27 chapter 9).
struct GuestFileExtentsTests {
    private func output(partition: String = "", start: UInt64 = 0, size: UInt64, rows: [String],
                        blocks: String = "2048 blocks") -> [String] {
        ["ok", "device=253:33", "partition=\(partition)", "start=\(start)", "inode=13", "size=\(size)", "mtime=2026-12-21 11:45:23.120985914 +0900", "--filefrag",
         "Filesystem type is: ef53",
         "File size of /proc/self/fd/3 is \(size) (\(blocks) of 512 bytes)",
         " ext:     logical_offset:        physical_offset: length:   expected: flags:"]
        + rows + ["/proc/self/fd/3: \(rows.count) extent found", "status=0"]
    }

    @Test func partitionAddsItsStart() throws {
        // Alpine: ext4 on vdc1, which starts at sector 2048.
        let lines = output(partition: "vdc1", start: 2048, size: 1_048_576,
                           rows: ["   0:        0..    2047:      32770..     34817:   2048:             last,eof"])
        let file = try GuestFileExtents.parse(lines)
        #expect(file.partition == "vdc1")
        #expect(file.extents == [.init(logical: 0, physical: 34818, count: 2048, problem: nil)])
        #expect(try file.ranges(offset: 0, length: 4096) == [SectorRange(start: 34818, count: 8)])
        // Bytes 1000..<1100 span sectors 1 and 2.
        #expect(try file.ranges(offset: 1000, length: 100) == [SectorRange(start: 34819, count: 2)])
        #expect(try file.ranges(offset: 0, length: .max) == [SectorRange(start: 34818, count: 2048)])
    }

    @Test func wholeDiskAndTheLastPartialSector() throws {
        // Ubuntu: 5000 bytes in one 4 KiB-block extent of 16 sectors; only 10 hold the file.
        let lines = output(size: 5000, rows: ["   0:        0..      15:     299008..    299023:     16:             last,eof"],
                           blocks: "16 blocks")
        let file = try GuestFileExtents.parse(lines)
        #expect(file.partition == nil)
        #expect(try file.ranges(offset: 0, length: 5000) == [SectorRange(start: 299008, count: 10)])
        #expect(throws: GuestFileExtents.Failure.emptySelection) { try file.ranges(offset: 5000, length: 10) }
    }

    @Test func unusableExtents() throws {
        let fresh = output(size: 100, rows: ["   0:        0..       7:          0..         0:      0:             last,unknown_loc,delalloc,eof"],
                           blocks: "8 block")
        #expect(throws: GuestFileExtents.Failure.notAllocated(.notPlaced)) { try GuestFileExtents.parse(fresh).ranges(offset: 0, length: 100) }
        let prealloc = output(size: 65536, rows: ["   0:        0..     127:      33368..     33495:    128:             last,unwritten,eof"],
                              blocks: "128 blocks")
        #expect(throws: GuestFileExtents.Failure.notAllocated(.unwritten)) { try GuestFileExtents.parse(prealloc).ranges(offset: 0, length: 10) }
    }

    @Test func holesAndSeveralExtents() throws {
        // Sectors 0..7 and 16..23 are written; 8..15 is a hole.
        let lines = output(size: 12288, rows: [
            "   0:        0..       7:       1000..      1007:      8:            ",
            "   1:       16..      23:       2000..      2007:      8:       1008: last,eof",
        ], blocks: "24 blocks")
        let file = try GuestFileExtents.parse(lines)
        #expect(try file.ranges(offset: 0, length: 4096) == [SectorRange(start: 1000, count: 8)])
        #expect(try file.ranges(offset: 8192, length: 4096) == [SectorRange(start: 2000, count: 8)])
        #expect(throws: GuestFileExtents.Failure.notAllocated(nil)) { try file.ranges(offset: 0, length: 12288) }
    }

    @Test func adjacentExtentsMerge() throws {
        let lines = output(size: 8192, rows: [
            "   0:        0..       7:       1000..      1007:      8:            ",
            "   1:        8..      15:       1008..      1015:      8:             last,eof",
        ], blocks: "16 blocks")
        #expect(try GuestFileExtents.parse(lines).ranges(offset: 0, length: 8192) == [SectorRange(start: 1000, count: 16)])
    }

    @Test func errorsAndMalformedOutput() {
        #expect(throws: GuestFileExtents.Failure.permission) { try GuestFileExtents.parse(["error=permission"]) }
        #expect(throws: GuestFileExtents.Failure.notOnFaultDisk) { try GuestFileExtents.parse(["error=notOnFaultDisk"]) }
        #expect(throws: GuestFileExtents.Failure.unsupportedFilesystem("xfs")) { try GuestFileExtents.parse(["error=unsupportedFilesystem:xfs"]) }
        #expect(throws: GuestFileExtents.Failure.malformed) { try GuestFileExtents.parse([]) }
        var cut = output(size: 4096, rows: ["   0:        0..       7:       1000..      1007:      8:             last,eof"])
        cut.removeLast()
        #expect(throws: GuestFileExtents.Failure.malformed) { try GuestFileExtents.parse(cut) }
        let unknown = output(size: 4096, rows: ["   0:        0..       7:       1000..      1007:      8:             last,sparkly"])
        #expect(throws: GuestFileExtents.Failure.malformed) { try GuestFileExtents.parse(unknown) }
        let huge = output(size: 4096, rows: ["   0:        0..18446744073709551615:       1000..      1007:      8:             last,eof"])
        #expect(throws: GuestFileExtents.Failure.malformed) { try GuestFileExtents.parse(huge) }
        let unplaced = output(size: 4096, rows: ["   0:        0..       7: 18446744073709551615..         0:      0:             last,delalloc,eof"])
        #expect(throws: GuestFileExtents.Failure.malformed) { try GuestFileExtents.parse(unplaced) }
        let short = output(size: 4096, rows: ["   0:        0..       7:       1000..      1003:      8:             last,eof"])
        #expect(throws: GuestFileExtents.Failure.malformed) { try GuestFileExtents.parse(short) }
        let fourK = output(size: 4096, rows: ["   0:        0..       0:       1000..      1000:      1:             last,eof"], blocks: "1 block of 4096 bytes)")
        #expect(throws: GuestFileExtents.Failure.malformed) { try GuestFileExtents.parse(fourK) }
    }

    @Test func sameFileComparesNanoseconds() throws {
        let row = ["   0:        0..       7:       1000..      1007:      8:             last,eof"]
        let a = try GuestFileExtents.parse(output(size: 4096, rows: row))
        var lines = output(size: 4096, rows: row)
        lines[6] = "mtime=2026-12-21 11:45:23.520985914 +0900"
        #expect(!a.sameFile(as: try GuestFileExtents.parse(lines)))
        #expect(a.sameFile(as: try GuestFileExtents.parse(output(size: 4096, rows: row))))
    }

    @Test func scriptQuotesThePath() throws {
        let script = try #require(GuestFileExtents.script(path: "/mnt/f/it's $(x)", serial: "hlfault-0123456789ab"))
        #expect(script.contains(#"p='/mnt/f/it'\''s $(x)'"#))
        #expect(GuestFileExtents.script(path: "/a\nb", serial: "s") == nil)
    }
}
