import Foundation

/// An atproto TID: a sortable key from the time it is made. A run gets one key and keeps it for
/// good, so a retry rewrites the same record. https://atproto.com/specs/tid
public enum RecordKey {
    private static let alphabet = Array("234567abcdefghijklmnopqrstuvwxyz")

    public static func make(now: Date = .now) -> String {
        encode(microseconds: UInt64(max(0, now.timeIntervalSince1970) * 1_000_000), clock: UInt64.random(in: 0..<1024))
    }

    static func encode(microseconds: UInt64, clock: UInt64) -> String {
        let value = (microseconds & (1 << 53 - 1)) << 10 | clock
        return String((0..<13).reversed().map { alphabet[Int(value >> (UInt64($0) * 5) & 31)] })
    }
}
