import Darwin
import Foundation
import Testing
@testable import NetworkKit

struct DatagramHandoverTests {
    /// The receiver takes its end late while other Unix sockets are being closed, which is when
    /// macOS shuts down a passed socket nobody else holds (about 99 % of the rounds).
    @Test func aSocketReceivedLateWorksInBothDirections() throws {
        let path = "/tmp/hl-handover-\(getpid()).sock"
        let listener = try listen(at: path)
        defer { close(listener); unlink(path) }
        let churn = Churn()
        churn.start()
        defer { churn.stop() }

        var broken = 0
        let rounds = 100
        for _ in 0..<rounds {
            let handover = try DatagramHandover(toUnixSocketAt: path)
            defer { handover.close() }
            usleep(1000)
            let stream = accept(listener, nil, nil)
            try #require(stream >= 0)
            defer { close(stream) }
            let received = try receiveDescriptor(from: stream)
            defer { close(received) }
            let local = handover.local.fileDescriptor
            if !passes(from: local, to: received) || !passes(from: received, to: local) { broken += 1 }
        }
        #expect(broken == 0, "\(broken) of \(rounds) sockets arrived shut down")
    }

    /// Each end is checked from its peer: descriptor numbers are reused while tests run in parallel.
    @Test func closingReleasesAllThreeDescriptors() throws {
        let path = "/tmp/hl-handover-close-\(getpid()).sock"
        let listener = try listen(at: path)
        defer { close(listener); unlink(path) }
        var byte: UInt8 = 0

        for checksRemote in [false, true] {
            let handover = try DatagramHandover(toUnixSocketAt: path)
            let stream = accept(listener, nil, nil)
            try #require(stream >= 0)
            defer { close(stream) }
            let received = try receiveDescriptor(from: stream)
            let local = checksRemote ? dup(handover.local.fileDescriptor) : -1

            handover.close()
            #expect(recv(stream, &byte, 1, MSG_DONTWAIT) == 0)
            if checksRemote {
                close(received)
                #expect(send(local, &byte, 1, MSG_DONTWAIT) < 0)
                close(local)
            } else {
                #expect(send(received, &byte, 1, MSG_DONTWAIT) < 0)
                close(received)
            }
        }
    }

    private func passes(from sender: Int32, to receiver: Int32) -> Bool {
        var sent: UInt8 = 42, got: UInt8 = 0
        return send(sender, &sent, 1, MSG_DONTWAIT) == 1
            && recv(receiver, &got, 1, MSG_DONTWAIT) == 1 && got == sent
    }

    private func listen(at path: String) throws -> Int32 {
        unlink(path)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0)
        try #require(Darwin.listen(fd, 4) == 0)
        return fd
    }

    private func receiveDescriptor(from stream: Int32) throws -> Int32 {
        var payload: UInt8 = 0
        var control = [Int32](repeating: -1, count: 4)  // cmsghdr (12 bytes) + the descriptor
        let count = withUnsafeMutablePointer(to: &payload) { payload in
            var vector = iovec(iov_base: payload, iov_len: 1)
            return withUnsafeMutablePointer(to: &vector) { vector in
                control.withUnsafeMutableBytes { control in
                    var message = msghdr()
                    message.msg_iov = vector
                    message.msg_iovlen = 1
                    message.msg_control = control.baseAddress
                    message.msg_controllen = socklen_t(control.count)
                    return recvmsg(stream, &message, 0)
                }
            }
        }
        try #require(count == 1)
        try #require(control[2] == SCM_RIGHTS && control[3] >= 0)
        return control[3]
    }

    /// Closes unrelated Unix sockets, as other programs on the Mac do.
    private final class Churn: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private let done = DispatchSemaphore(value: 0)

        func start() {
            Thread.detachNewThread { [self] in
                while !lock.withLock({ stopped }) {
                    var pair: [Int32] = [-1, -1]
                    if socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 { close(pair[0]); close(pair[1]) }
                    usleep(500)
                }
                done.signal()
            }
        }

        func stop() {
            lock.withLock { stopped = true }
            done.wait()
        }
    }
}
