import Foundation

public enum HeartRateMeasurement: Sendable, Equatable {
    public enum Contact: String, Sendable { case unknown, detected, notDetected }
    public enum Unavailable: String, Sendable {
        case missingFlags, missingHeartRate, missingEnergy, invalidRRTail, unexpectedTrailingBytes
        case contactNotDetected, zeroHeartRate
    }
    case reading(bpm: Int, contact: Contact, energy: UInt16?, rrIntervals: [UInt16])
    case unavailable(Unavailable)

    public var bpm: Int? {
        if case .reading(let bpm, _, _, _) = self { bpm } else { nil }
    }
    public var unavailableReason: Unavailable? {
        if case .unavailable(let reason) = self { reason } else { nil }
    }
    public static func decode(_ packet: Data) -> HeartRateMeasurement {
        let bytes = [UInt8](packet)
        guard let flags = bytes.first else { return .unavailable(.missingFlags) }
        let wide = flags & 0x01 != 0
        var offset = wide ? 3 : 2
        guard bytes.count >= offset else { return .unavailable(.missingHeartRate) }
        let bpm = wide ? Int(bytes[1]) | Int(bytes[2]) << 8 : Int(bytes[1])
        let contact: Contact = flags & 0x04 == 0 ? .unknown : (flags & 0x02 != 0 ? .detected : .notDetected)
        var energy: UInt16?
        if flags & 0x08 != 0 {
            guard bytes.count >= offset + 2 else { return .unavailable(.missingEnergy) }
            energy = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
            offset += 2
        }
        var rrIntervals: [UInt16] = []
        if flags & 0x10 != 0 {
            guard bytes.count > offset, (bytes.count - offset).isMultiple(of: 2) else { return .unavailable(.invalidRRTail) }
            while offset < bytes.count {
                rrIntervals.append(UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8)
                offset += 2
            }
        }
        guard offset == bytes.count else { return .unavailable(.unexpectedTrailingBytes) }
        guard contact != .notDetected else { return .unavailable(.contactNotDetected) }
        guard bpm > 0 else { return .unavailable(.zeroHeartRate) }
        return .reading(bpm: bpm, contact: contact, energy: energy, rrIntervals: rrIntervals)
    }
}
