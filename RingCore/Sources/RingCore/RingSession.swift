import Foundation

public enum RingError: LocalizedError, Equatable {
    case unexpectedReply(String)
    case loginRefused(AuthResult)
    case keyDeclined
    case interrupted
    case clockRestarted

    public var errorDescription: String? {
        switch self {
        case .unexpectedReply(let what):
            return "The ring did not answer as expected (\(what))."
        case .loginRefused(.unclaimed):
            return "This ring has no key yet. Set it up first."
        case .loginRefused:
            return "This ring is registered to another app or phone. It needs a factory reset first."
        case .keyDeclined:
            return "The ring declined the key. It is probably still registered to the Oura app."
        case .interrupted:
            return "The connection dropped during sync. Saved progress is kept; try again."
        case .clockRestarted:
            return "The ring's internal clock restarted."
        }
    }
}

/// The Bluetooth link, or a simulated ring in tests.
public protocol RingTransport {
    /// Sends a request and collects packets until `isLast` matches one of them.
    /// Throws if that packet never arrives.
    func exchange(_ request: [UInt8], until isLast: @escaping (Packet) -> Bool) async throws -> [Packet]
}

public struct SyncProgress: Equatable, Sendable {
    public let newEvents: Int
    public let bytesLeft: Int
}

/// Protocol logic for one connection.
public struct RingSession {
    public typealias Cipher = (_ nonce: [UInt8], _ key: [UInt8]) throws -> [UInt8]

    /// Once the ring reports nothing left it can still add a few events per
    /// request forever. Later syncs pick those up.
    static let maxTailBatches = 3
    static let tailBatchSize = 32
    /// Corrupt frames can claim times years ahead and would strand the cursor.
    static let maxJump: UInt32 = 180 * 24 * 3600 * 10
    static let maxTick: UInt32 = 5 * 365 * 24 * 3600 * 10
    /// Replays normally reach back moments. Far more than that is a new counter.
    static let restartGap: UInt32 = 3600 * 10

    let transport: RingTransport
    let cipher: Cipher

    public init(transport: RingTransport, cipher: @escaping Cipher) {
        self.transport = transport
        self.cipher = cipher
    }

    private func reply(_ request: [UInt8], tag: UInt8) async throws -> Packet {
        let packets = try await transport.exchange(request) { $0.tag == tag }
        guard let packet = packets.first(where: { $0.tag == tag }) else {
            throw RingError.unexpectedReply(String(format: "0x%02x", tag))
        }
        return packet
    }

    private func extendedReply(_ request: [UInt8], tag: UInt8) async throws -> [UInt8] {
        let packets = try await transport.exchange(request) { $0.extendedTag == tag }
        guard let packet = packets.first(where: { $0.extendedTag == tag }) else {
            throw RingError.unexpectedReply(String(format: "0x2f/0x%02x", tag))
        }
        return packet.payload
    }

    /// Works before login.
    public func info() async throws -> RingInfo {
        guard let info = RingInfo(try await reply(Command.firmware, tag: 0x09)) else {
            throw RingError.unexpectedReply("firmware")
        }
        return info
    }

    public func logIn(key: [UInt8]) async throws -> AuthResult {
        let challenge = try await extendedReply(Command.authNonce, tag: 0x2c)
        let answer = try cipher(Array(challenge.dropFirst()), key)
        let verdict = try await extendedReply(Command.authenticate(answer), tag: 0x2e)
        guard verdict.count >= 2 else { throw RingError.unexpectedReply("login") }
        return AuthResult(code: verdict[1])
    }

    /// Claims an unregistered ring. Save the key before calling this: if the
    /// connection drops after the ring accepts, that copy is the only one.
    public func installKey(_ key: [UInt8]) async throws {
        guard try await reply(Command.installKey(key), tag: 0x25).payload.first == 0 else {
            throw RingError.keyDeclined
        }
        let result = try await logIn(key: key)
        guard result == .success else { throw RingError.loginRefused(result) }
    }

    public func battery() async throws -> Int {
        guard let percent = try await reply(Command.battery, tag: 0x0d).payload.first, percent <= 100 else {
            throw RingError.unexpectedReply("battery")
        }
        return Int(percent)
    }

    public func setTime(_ date: Date, utcOffsetSeconds: Int) async throws {
        _ = try await reply(
            Command.setTime(unix: UInt64(date.timeIntervalSince1970), utcOffsetSeconds: utcOffsetSeconds),
            tag: 0x13)
    }

    public func mode(of feature: RingFeature) async throws -> UInt8 {
        let payload = try await extendedReply(Command.featureStatus(feature), tag: 0x21)
        guard payload.count >= 3, payload[1] == feature.rawValue else {
            throw RingError.unexpectedReply(feature.name)
        }
        return payload[2]
    }

    public func setMode(_ mode: UInt8, of feature: RingFeature) async throws {
        let payload = try await extendedReply(Command.setFeature(feature, mode: mode), tag: 0x23)
        guard payload.count >= 3, payload[2] == 0 else {
            throw RingError.unexpectedReply("\(feature.name) is not available on this ring")
        }
    }

    /// Downloads everything recorded since `cursor`. `save` must store the batch
    /// and its cursor together, so an interrupted sync resumes without gaps.
    /// Nothing is deleted from the ring.
    public func syncEvents(
        from cursor: UInt32,
        save: (_ events: [RingEvent], _ nextCursor: UInt32) async throws -> Void,
        progress: (SyncProgress) -> Void = { _ in }
    ) async throws {
        var cursor = cursor, total = 0, tails = 0, flushNext = true
        while true {
            try Task.checkCancellation()
            if flushNext { _ = try await reply(Command.flush, tag: 0x29) }

            let packets = try await transport.exchange(Command.events(from: cursor)) { $0.tag == 0x11 }
            guard let summary = packets.lazy.compactMap(BatchSummary.init).last else {
                throw RingError.interrupted
            }
            let received = packets.compactMap(RingEvent.init)
            let events = Self.accept(received, from: cursor)
            flushNext = summary.bytesLeft == 0

            guard let newest = events.map(\.tick).max() else {
                if let replayed = received.map(\.tick).max(), cursor > Self.restartGap,
                   replayed < cursor - Self.restartGap {
                    throw RingError.clockRestarted
                }
                if summary.bytesLeft == 0 { return }
                throw RingError.unexpectedReply("history")
            }
            cursor = newest + 1
            try await save(events, cursor)
            total += events.count
            progress(SyncProgress(newEvents: total, bytesLeft: Int(summary.bytesLeft)))

            if summary.bytesLeft == 0, events.count < Self.tailBatchSize {
                tails += 1
                if tails == Self.maxTailBatches { return }
            } else {
                tails = 0
            }
        }
    }

    /// Drops replays from before the cursor and events with impossible times.
    static func accept(_ events: [RingEvent], from cursor: UInt32) -> [RingEvent] {
        var latest = cursor
        var earliest = cursor
        if cursor == 0 {
            // A ring can be years old, so judge the first batch by its own median.
            let ticks = events.map(\.tick).filter { $0 <= maxTick }.sorted()
            guard !ticks.isEmpty else { return [] }
            let median = ticks[ticks.count / 2]
            earliest = median > maxJump ? median - maxJump : 0
            latest = median
        }
        return events.filter { event in
            guard event.tick >= earliest, event.tick <= maxTick,
                  event.tick <= latest || event.tick - latest <= maxJump else { return false }
            latest = max(latest, event.tick)
            return true
        }
    }
}
