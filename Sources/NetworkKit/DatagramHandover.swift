import Foundation
import Darwin

/// A NIC's datagram socket pair, one end of which another process (usernet) was given.
///
/// Keep the whole value for as long as the VM runs, `remote` included, though this process
/// never reads it. Until the receiver has called recvmsg, a socket whose only reference is
/// the message in flight looks unreachable to XNU's Unix-socket garbage collector (`unp_gc`,
/// run whenever any process on the Mac closes a Unix socket), which then shuts down its
/// receiving side: the receiver gets a socket nothing can be written to, and the guest never
/// sends a frame. Our own copy keeps it reachable, and usernet sends no acknowledgement that
/// would tell us when it could go.
public struct DatagramHandover: Sendable {
    /// The VM's end.
    public let local: FileHandle
    /// Our copy of the receiver's end. Never read from it or shut it down: the socket is shared.
    let remote: FileHandle
    /// The stream it went over. Lima never closes its end; stay open too, in case the receiver
    /// treats the hang-up as the end of the connection it is reading the descriptor from.
    let stream: FileHandle

    /// Makes a pair and hands one end to the process listening on the Unix socket at `path`.
    public init(toUnixSocketAt path: String) throws {
        let pair = try makeDatagramSocketPair()
        local = pair.local
        remote = pair.remote
        stream = try sendFileDescriptor(pair.remote.fileDescriptor, toUnixSocketAt: path)
    }

    public func close() {
        for handle in [local, remote, stream] { try? handle.close() }
    }
}

private func fdError(_ operation: String, errno code: Int32 = errno) -> NSError {
    NSError(domain: "DatagramHandover", code: Int(code), userInfo: [
        NSLocalizedDescriptionKey: "\(operation): \(String(cString: strerror(code))) (errno \(code))"
    ])
}

private func fdAddress(_ path: String) throws -> sockaddr_un {
    var address = sockaddr_un()
    let bytes = Array(path.utf8) + [0]
    guard !path.utf8.contains(0), bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
        throw fdError("Invalid Unix socket path", errno: ENAMETOOLONG)
    }
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
    return address
}

public func makeDatagramSocketPair() throws -> (local: FileHandle, remote: FileHandle) {
    var descriptors: [Int32] = [-1, -1]
    guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &descriptors) == 0 else {
        throw fdError("socketpair")
    }
    // Lima's sizes: 1 MiB to send, 4 MiB to receive, on both ends.
    for descriptor in descriptors {
        var send: Int32 = 1 << 20
        var receive: Int32 = 4 << 20
        _ = setsockopt(descriptor, SOL_SOCKET, SO_SNDBUF, &send, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVBUF, &receive, socklen_t(MemoryLayout<Int32>.size))
    }
    return (FileHandle(fileDescriptor: descriptors[0], closeOnDealloc: true),
            FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true))
}

/// Returns the stream socket the descriptor went over.
private func sendFileDescriptor(_ fd: Int32, toUnixSocketAt path: String) throws -> FileHandle {
    var address = try fdAddress(path)
    let stream = socket(AF_UNIX, SOCK_STREAM, 0)
    guard stream >= 0 else { throw fdError("socket") }
    let streamHandle = FileHandle(fileDescriptor: stream, closeOnDealloc: true)
    var enabled: Int32 = 1
    guard setsockopt(stream, SOL_SOCKET, SO_NOSIGPIPE, &enabled, 4) == 0 else {
        throw fdError("setsockopt(SO_NOSIGPIPE)")
    }
    let connected = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.connect(stream, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { throw fdError("connect to \(path)") }

    // Darwin aligns ancillary data to four bytes: 12-byte header + 4-byte fd.
    let controlSize = (MemoryLayout<cmsghdr>.size + MemoryLayout<Int32>.size + 3) & ~3
    let control = UnsafeMutableRawPointer.allocate(byteCount: controlSize, alignment: 4)
    defer { control.deallocate() }
    control.initializeMemory(as: UInt8.self, repeating: 0, count: controlSize)
    var header = cmsghdr()
    header.cmsg_len = socklen_t(controlSize)
    header.cmsg_level = SOL_SOCKET
    header.cmsg_type = SCM_RIGHTS
    control.storeBytes(of: header, as: cmsghdr.self)
    control.storeBytes(of: fd, toByteOffset: 12, as: Int32.self)
    var payload: UInt8 = 0
    let sent = withUnsafeMutablePointer(to: &payload) { payloadPointer in
        var vector = iovec(iov_base: UnsafeMutableRawPointer(payloadPointer), iov_len: 1)
        return withUnsafeMutablePointer(to: &vector) { vectorPointer in
            var message = msghdr()
            message.msg_iov = vectorPointer
            message.msg_iovlen = 1
            message.msg_control = control
            message.msg_controllen = socklen_t(controlSize)
            var result: Int
            repeat { result = sendmsg(stream, &message, 0) } while result < 0 && errno == EINTR
            return result
        }
    }
    guard sent == 1 else { throw fdError("sendmsg(SCM_RIGHTS)", errno: sent < 0 ? errno : EIO) }
    return streamHandle
}
