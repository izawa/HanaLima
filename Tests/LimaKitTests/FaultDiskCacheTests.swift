import Foundation
import Testing
import LimaKit

struct FaultDiskCacheTests {
    private final class File: FaultDiskWriter {
        enum Failure: Error { case write, sync }
        var data = Data(repeating: 7, count: 3 * 4096)
        var writes = 0
        var syncs = 0
        var failWrite: Int?
        var failSync = false

        func write(_ bytes: Data, offset: Int64) throws {
            writes += 1
            if writes == failWrite { throw Failure.write }
            let start = Int(offset)
            data.replaceSubrange(start..<(start + bytes.count), with: bytes)
        }

        func sync() throws {
            syncs += 1
            if failSync { throw Failure.sync }
        }
    }

    @Test func partialWritesAcrossBlocksAndOverwrites() throws {
        let file = File()
        var cache = FaultDiskCache()
        #expect(FaultDiskCache.capacity == 64 * 1024 * 1024)
        try cache.write(Data(repeating: 1, count: 1024), offset: 3584, writer: file)
        let slice = Data(repeating: 2, count: 1024).suffix(512)
        try cache.write(slice, offset: 4096, writer: file)
        try cache.write(slice, offset: 5632, writer: file)
        #expect(cache.dirtyBytes == 1536)
        #expect(file.writes == 0)

        var expected = file.data
        expected.replaceSubrange(3584..<4096, with: Data(repeating: 1, count: 512))
        expected.replaceSubrange(4096..<4608, with: slice)
        expected.replaceSubrange(5632..<6144, with: slice)
        var read = file.data[3072..<6656]
        try cache.overlay(&read, offset: 3072)
        #expect(read == expected[3072..<6656])
        try cache.flush(to: file)
        #expect(file.data == expected)
        #expect(file.syncs == 1)
        #expect(cache.dirtyBytes == 0)
        try cache.flush(to: file)
        #expect(file.syncs == 2)
    }

    @Test func everyDirtyMaskPreservesUnwrittenSectors() throws {
        for mask in UInt8.min...UInt8.max {
            let file = File()
            var cache = FaultDiskCache()
            var expected = file.data
            for sector in 0..<8 where mask & (1 << sector) != 0 {
                let offset = sector * 512
                let bytes = Data(repeating: UInt8(10 + sector), count: 512)
                try cache.write(bytes, offset: Int64(offset), writer: file)
                expected.replaceSubrange(offset..<(offset + 512), with: bytes)
            }
            var read = file.data
            try cache.overlay(&read, offset: 0)
            #expect(read == expected)
            #expect(cache.dirtyBytes == mask.nonzeroBitCount * 512)
            try cache.flush(to: file)
            #expect(file.data == expected)
        }
    }

    @Test func pressureFlushesAllBeforeAcceptingAnyPartOfWrite() throws {
        let file = File()
        var cache = FaultDiskCache(capacity: 8192)
        let sector = Data(repeating: 3, count: 512)
        try cache.write(sector, offset: 0, writer: file)
        try cache.write(sector, offset: 7680, writer: file)
        try cache.write(sector, offset: 0, writer: file)
        #expect(file.syncs == 0)
        try cache.write(Data(repeating: 5, count: 1024), offset: 7680, writer: file)
        #expect(file.data.prefix(512) == sector)
        #expect(file.data[7680..<8192] == sector)
        #expect(file.data[8192] == 7)
        #expect(file.syncs == 1)
        #expect(cache.pressureFlushes == 1)
        #expect(cache.drop() == 1024)
        #expect(cache.drop() == 0)
        #expect(cache.pressureFlushes == 1)
        #expect(file.syncs == 1)
    }

    @Test func failedWriteOrSyncKeepsAllBlocksForRetry() throws {
        let file = File()
        var cache = FaultDiskCache(capacity: 8192)
        let data = Data(repeating: 4, count: 8192)
        try cache.write(data, offset: 0, writer: file)
        file.failWrite = 2
        #expect(throws: File.Failure.write) { try cache.flush(to: file) }
        #expect(file.syncs == 0)
        #expect(cache.dirtyBytes == data.count)
        file.failSync = true
        #expect(throws: File.Failure.sync) {
            try cache.write(Data(count: 512), offset: 8192, writer: file)
        }
        #expect(cache.pressureFlushes == 0)
        #expect(cache.dirtyBytes == data.count)
        var read = Data(count: data.count)
        try cache.overlay(&read, offset: 0)
        #expect(read == data)
        file.failSync = false
        try cache.flush(to: file)
        #expect(file.data.prefix(8192) == data)
        #expect(file.data[8192] == 7)
        #expect(cache.dirtyBytes == 0)
    }

    @Test func impossibleWriteDoesNotFlushOrChangeCache() throws {
        let file = File()
        var cache = FaultDiskCache(capacity: 4096)
        try cache.write(Data(count: 512), offset: 0, writer: file)
        for (offset, length) in [(3584, 1024), (0, 513), (-512, 512), (1, 512), (Int64.max - 511, 512)] {
            #expect(throws: FaultDiskRequest.Failure.self) {
                try cache.write(Data(count: length), offset: offset, writer: file)
            }
        }
        #expect(file.writes == 0)
        #expect(file.syncs == 0)
        #expect(cache.drop() == 512)
    }
}
