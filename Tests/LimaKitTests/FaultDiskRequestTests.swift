import Foundation
import Testing
import LimaKit

struct FaultDiskRequestTests {
    private func header(_ type: UInt32, sector: UInt64 = 0) -> Data {
        var data = Data(count: 16)
        data.withUnsafeMutableBytes {
            $0.storeBytes(of: type.littleEndian, as: UInt32.self)
            $0.storeBytes(of: sector.littleEndian, toByteOffset: 8, as: UInt64.self)
        }
        return data
    }

    @Test func parsesLittleEndianAndAcceptsLastSector() throws {
        let sector: UInt64 = 0x102030405
        let read = try FaultDiskRequest(header: header(0, sector: sector), readableBytes: 0,
                                        writableBytes: 1025, capacitySectors: sector + 2)
        #expect(read.type == .read)
        #expect(read.sector == sector)
        #expect(read.offset == Int64(sector) * 512)
        #expect(read.length == 1024)
        let write = try FaultDiskRequest(header: header(1), readableBytes: 512, writableBytes: 1, capacitySectors: 1)
        #expect(write.type == .write)
        #expect(write.length == 512)
        let flush = try FaultDiskRequest(header: header(4), readableBytes: 0, writableBytes: 1, capacitySectors: 1)
        #expect(flush.type == .flush)
        #expect(flush.length == 0)
    }

    @Test func malformedRequests() {
        func rejected(_ data: Data, _ readable: Int, _ writable: Int, capacity: UInt64 = 2,
                      status: FaultDiskRequest.Status = .ioError) {
            do {
                _ = try FaultDiskRequest(header: data, readableBytes: readable, writableBytes: writable, capacitySectors: capacity)
                Issue.record("Accepted an invalid request")
            } catch {
                #expect(error.status == status)
            }
        }
        rejected(Data(count: 15), 0, 513)
        rejected(Data(count: 17), 0, 513)
        rejected(header(0), 0, 0)
        rejected(header(0), 0, 1)
        rejected(header(0), 0, 512)
        rejected(header(0), 512, 513)
        rejected(header(1), 0, 1)
        rejected(header(1), -512, 1)
        rejected(header(1), 513, 1)
        rejected(header(1), 512, 513)
        rejected(header(4), 512, 1)
        rejected(header(4), 0, 513)
        rejected(header(8), 1, 21)
        rejected(header(0, sector: 1), 0, 1025)
        rejected(header(1, sector: .max), 512, 1, capacity: .max)
        rejected(header(1, sector: 1 << 54), 512, 1, capacity: .max)
        rejected(header(256), 0, 1, status: .unsupported)
    }

    @Test func serialAndStatusPosition() throws {
        let id = try #require(UUID(uuidString: "84B7C590-C372-450D-8C38-22525DDD9E6E"))
        #expect(FaultDiskRequest.serial(for: id) == "hlfault-84b7c590c372")
        for writable in [1, 10, 21, 30] {
            let request = try FaultDiskRequest(header: header(8), readableBytes: 0, writableBytes: writable, capacitySectors: 1)
            #expect(request.type == .getID)
            #expect(request.length == min(20, writable - 1))
            #expect(FaultDiskRequest.statusPadding(writableBytes: writable - request.length) == writable - request.length - 1)
        }
        #expect(FaultDiskRequest.statusPadding(writableBytes: 513) == 512)
        #expect(FaultDiskRequest.statusPadding(writableBytes: 0) == nil)
        #expect(FaultDiskRequest.statusPadding(writableBytes: .min) == nil)
        #expect(FaultDiskRequest.Status.ok.rawValue == 0)
        #expect(FaultDiskRequest.Status.ioError.rawValue == 1)
        #expect(FaultDiskRequest.Status.unsupported.rawValue == 2)
    }
}
