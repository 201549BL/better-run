import Foundation

public struct ElevationChange: Sendable {
    public let gainMetres: Double
    public let lossMetres: Double
    public let coveredActiveSeconds: Double
    public let gradeAdjustedPace: GradeAdjustedPace?
}

public struct GradeAdjustedPace: Sendable {
    public let secondsPerKilometre: Double
    public let coveredActiveSeconds: Double
}

public struct ElevationPoint: Sendable {
    public let activeSeconds: Double
    public let altitudeMetres: Double
}

public struct RunElevation: Sendable {
    public let change: ElevationChange
    public let segments: [[ElevationPoint]]
    public let splits: [Int: ElevationChange]
}

struct ElevationFix {
    let altitude: Double
    let accuracy: Double

    init?(_ fix: GPSObservation, agreeingWith group: [GPSObservation]) {
        guard let altitude = fix.altitude, (-12_000...12_000).contains(altitude),
              let accuracy = fix.verticalAccuracy, accuracy > 0, accuracy <= 10,
              group.allSatisfy({ $0.altitude == altitude && $0.verticalAccuracy == accuracy }) else { return nil }
        self.altitude = altitude
        self.accuracy = accuracy
    }
}

struct ElevationEdge {
    let segment: Int
    let startSeconds: Double
    let endSeconds: Double
    let distanceMetres: Double
    let start: ElevationFix
    let end: ElevationFix
}

extension RunElevation {
    private struct Sample {
        let time: Double
        let distance: Double
        let fix: ElevationFix
    }

    private struct Window {
        let start: Double
        let end: Double
        let difference: Double
        let horizontalMetres: Double
        let gradeAdjustedMetres: Double?
    }

    private struct GradeWork {
        var seconds = 0.0
        var equivalentMetres = 0.0
        var horizontalMetres = 0.0

        func pace(for activeSeconds: Double) -> GradeAdjustedPace? {
            guard seconds >= activeSeconds * 0.9, horizontalMetres + 0.000001 >= 100, equivalentMetres > 0 else { return nil }
            return GradeAdjustedPace(secondsPerKilometre: seconds / equivalentMetres * 1000, coveredActiveSeconds: seconds)
        }
    }

    static func calculate(edges: [ElevationEdge], splits: [RunSplit]) -> RunElevation? {
        // Distance windows keep single GPS fixes and small vertical fluctuations out of the gain totals.
        let targetWindow = 60.0
        let minimumWindow = 30.0
        var segments: [[ElevationPoint]] = []
        var windows: [Window] = []
        var samples: [Sample] = []

        func appendSegment() {
            guard let last = samples.last, last.distance >= minimumWindow else { return }
            var anchors = [0]
            var anchorDistance = 0.0
            for index in samples.indices.dropFirst() {
                if samples[index].distance - anchorDistance >= targetWindow {
                    anchors.append(index)
                    anchorDistance = samples[index].distance
                }
            }
            let lastIndex = samples.count - 1
            if anchors.count == 1 || last.distance - anchorDistance >= minimumWindow {
                anchors.append(lastIndex)
            } else {
                anchors[anchors.count - 1] = lastIndex
            }
            let points = anchors.map { index in
                let neighbourIndices = max(0, index - 1)...min(lastIndex, index + 1)
                let altitudes = neighbourIndices.map { samples[$0].fix.altitude }.sorted()
                // With only two neighbours, keep the endpoint instead of shifting both ends towards the middle.
                let altitude = altitudes.count == 3 ? altitudes[1] : samples[index].fix.altitude
                return ElevationPoint(activeSeconds: samples[index].time, altitudeMetres: altitude)
            }
            segments.append(points)
            for index in 1..<points.count {
                let start = points[index - 1]
                let end = points[index]
                let difference = end.altitudeMetres - start.altitudeMetres
                let uncertainty = max(samples[anchors[index - 1]].fix.accuracy, samples[anchors[index]].fix.accuracy)
                let change = abs(difference) >= max(2, uncertainty) ? difference : 0
                let horizontal = samples[anchors[index]].distance - samples[anchors[index - 1]].distance
                windows.append(Window(start: start.activeSeconds, end: end.activeSeconds,
                                      difference: change, horizontalMetres: horizontal,
                                      gradeAdjustedMetres: adjustedMetres(horizontal, rise: change)))
            }
        }

        var segment: Int?
        for edge in edges where edge.endSeconds > edge.startSeconds {
            if segment != edge.segment || samples.last?.time != edge.startSeconds {
                appendSegment()
                samples = [Sample(time: edge.startSeconds, distance: 0, fix: edge.start)]
                segment = edge.segment
            }
            samples.append(Sample(time: edge.endSeconds,
                                  distance: (samples.last?.distance ?? 0) + edge.distanceMetres, fix: edge.end))
        }
        appendSegment()
        guard !windows.isEmpty else { return nil }

        var splitChanges: [Int: ElevationChange] = [:]
        var start = 0.0
        var firstWindow = 0
        var totalGain = 0.0
        var totalLoss = 0.0
        var totalCoverage = 0.0
        var runWork = GradeWork()
        for split in splits {
            let end = start + split.activeSeconds
            while firstWindow < windows.count, windows[firstWindow].end <= start { firstWindow += 1 }
            var gain = 0.0
            var loss = 0.0
            var coverage = 0.0
            var splitWork = GradeWork()
            for window in windows[firstWindow...] {
                guard window.start < end else { break }
                let seconds = max(0, min(end, window.end) - max(start, window.start))
                let fraction = seconds / (window.end - window.start)
                let change = window.difference * fraction
                gain += max(0, change)
                loss += max(0, -change)
                coverage += seconds
                if let equivalent = window.gradeAdjustedMetres {
                    splitWork.seconds += seconds
                    splitWork.equivalentMetres += equivalent * fraction
                    splitWork.horizontalMetres += window.horizontalMetres * fraction
                }
            }
            if coverage > 0 {
                splitChanges[split.ordinal] = ElevationChange(gainMetres: gain, lossMetres: loss, coveredActiveSeconds: coverage,
                                                              gradeAdjustedPace: splitWork.pace(for: split.activeSeconds))
                totalGain += gain
                totalLoss += loss
                totalCoverage += coverage
                runWork.seconds += splitWork.seconds
                runWork.equivalentMetres += splitWork.equivalentMetres
                runWork.horizontalMetres += splitWork.horizontalMetres
            }
            start = end
        }
        guard totalCoverage > 0 else { return nil }
        return RunElevation(change: ElevationChange(gainMetres: totalGain, lossMetres: totalLoss,
                                                    coveredActiveSeconds: totalCoverage, gradeAdjustedPace: runWork.pace(for: start)),
                            segments: segments, splits: splitChanges)
    }

    private static func adjustedMetres(_ horizontal: Double, rise: Double) -> Double? {
        let grade = rise / horizontal
        guard (-0.25...0.25).contains(grade) else { return nil }
        // Minetti et al. (2002), DOI 10.1152/japplphysiol.01177.2001.
        let cost = ((((155.4 * grade - 30.4) * grade - 43.3) * grade + 46.3) * grade + 19.5) * grade + 3.6
        return hypot(horizontal, rise) * (cost / 3.6)
    }
}
