import Foundation

/// The app and its Live Activity both write distances with this.
nonisolated enum DistanceFormat {
    /// Kilometres with two decimals and the region's decimal mark, without a unit.
    static func kilometres(_ metres: Double) -> String {
        (metres / 1_000).formatted(.number.precision(.fractionLength(2)))
    }
}
