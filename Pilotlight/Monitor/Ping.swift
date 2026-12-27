import Darwin
import Foundation

/// Asks a machine whether it's on, without needing Pilotlight to be running there.
nonisolated enum Ping {
    /// True as soon as any of the hosts (names or IPv4 addresses) answers.
    static func anyAnswers(_ hosts: [String], tries: Int = 3) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            for host in Set(hosts) {
                group.addTask {
                    await withCheckedContinuation { continuation in
                        DispatchQueue.global(qos: .utility).async { continuation.resume(returning: answers(host, tries: tries)) }
                    }
                }
            }
            for await answered in group where answered { return true }
            return false
        }
    }

    /// ICMP echo over a datagram socket, which needs no special rights. Waits up to a second per try.
    static func answers(_ host: String, tries: Int = 3) -> Bool {
        var hints = addrinfo(), found: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        guard getaddrinfo(host, nil, &hints, &found) == 0, let target = found else { return false }
        defer { freeaddrinfo(found) }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard connect(fd, target.pointee.ai_addr, target.pointee.ai_addrlen) == 0 else { return false }

        // Random, so another program's replies aren't taken for ours.
        let token = (0..<16).map { _ in UInt8.random(in: 0...255) }
        for sequence in 0..<UInt8(clamping: tries) {
            var packet: [UInt8] = [8, 0, 0, 0, 0, 0, 0, sequence] + token
            let sum = checksum(packet)
            packet[2] = UInt8(sum >> 8)
            packet[3] = UInt8(sum & 0xff)
            let deadline = Date().addingTimeInterval(1)
            guard send(fd, packet, packet.count, 0) == packet.count else {
                Thread.sleep(forTimeInterval: 0.3)
                continue
            }
            while true {
                var waiting = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let left = Int32(deadline.timeIntervalSinceNow * 1_000)
                guard left > 0, poll(&waiting, 1, left) > 0 else { break }
                var reply = [UInt8](repeating: 0, count: 256)
                let count = recv(fd, &reply, reply.count, 0)
                guard count > 0 else { break }
                if isEchoReply(reply.prefix(count), token: token) { return true }
            }
        }
        return false
    }

    /// The reply comes with its IP header still on.
    static func isEchoReply(_ data: ArraySlice<UInt8>, token: [UInt8]) -> Bool {
        let bytes = Array(data)
        guard let first = bytes.first else { return false }
        let start = first >> 4 == 4 ? Int(first & 0x0f) * 4 : 0
        guard bytes.count >= start + 8 + token.count else { return false }
        return bytes[start] == 0 && Array(bytes[(start + 8)..<(start + 8 + token.count)]) == token
    }

    static func checksum(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for i in stride(from: 0, to: bytes.count, by: 2) {
            sum += UInt32(bytes[i]) << 8 + (i + 1 < bytes.count ? UInt32(bytes[i + 1]) : 0)
        }
        while sum >> 16 != 0 { sum = sum & 0xffff + sum >> 16 }
        return ~UInt16(sum)
    }
}
