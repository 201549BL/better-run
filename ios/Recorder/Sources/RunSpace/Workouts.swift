import Foundation

/// Finds records of the same workout, by the shared format's rules. https://www.for-my.space/docs/conventions
enum Workouts {
    private struct Facts {
        let sport: String
        let start: Date?
        let isDay: Bool
        /// The runner's calendar day, counted from 1970.
        let day: Int?
        let elapsed: Double?
        let duration: Double?
        let metres: Double?

        init(_ activity: ActivityRecord) {
            sport = activity.sport
            start = activity.start
            isDay = activity.startedAtPrecision == "day"
            // A day-only start is noon UTC on the runner's own date, so it needs no offset.
            let offset = isDay ? 0 : Double(activity.utcOffsetMinutes ?? 0) * 60
            day = start.map { Int((($0.timeIntervalSince1970 + offset) / 86_400).rounded(.down)) }
            elapsed = activity.elapsedTime.flatMap { $0 > 0 ? Double($0) : nil }
            duration = elapsed ?? activity.movingTime.flatMap { $0 > 0 ? Double($0) : nil }
            metres = activity.distance.flatMap(Double.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        }
    }

    /// Whether times and totals say two records are one workout. Counts only if neither matches a third.
    private static func isAlike(_ first: Facts, _ second: Facts) -> Bool {
        func isClose(_ one: Double, _ other: Double, within share: Double) -> Bool { abs(one - other) <= share * max(one, other) }
        guard let firstStart = first.start, let secondStart = second.start else { return false }
        if first.isDay || second.isDay {
            guard first.sport == second.sport, first.day == second.day else { return false }
            let distances = first.metres.flatMap { one in second.metres.map { isClose(one, $0, within: 0.02) } }
            let times = first.elapsed.flatMap { one in second.elapsed.map { isClose(one, $0, within: 0.05) } }
            return (distances != nil || times != nil) && distances != false && times != false
        }
        let apart = abs(firstStart.timeIntervalSince(secondStart))
        guard let firstDuration = first.duration, let secondDuration = second.duration else {
            guard apart <= 60, first.sport == second.sport, let one = first.metres, let other = second.metres else { return false }
            return isClose(one, other, within: 0.02) || (one < 100 && other < 100)
        }
        let overlap = min(firstStart + firstDuration, secondStart + secondDuration).timeIntervalSince(max(firstStart, secondStart))
        guard overlap >= 0.85 * min(firstDuration, secondDuration) else { return false }
        return overlap >= 0.5 * max(firstDuration, secondDuration) || (first.sport == second.sport && apart <= 600)
    }

    /// Groups the runs by workout, newest first, with the record to show first in each group: a private one
    /// before a public one, and otherwise the oldest, which every app keeps.
    static func grouped(_ runs: [RunSpace.Run]) -> [[RunSpace.Run]] {
        var parent = Array(runs.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index { index = parent[index] }
            return index
        }
        var owners: [String: Int] = [:]
        for (index, run) in runs.enumerated() {
            var names = ["key " + run.key]
            for source in run.activity.sources ?? [] {
                if let hash = source.originalFileSha256?.lowercased(), hash.count == 64 { names.append("file " + hash) }
                if let id = source.id, !id.isEmpty { names.append("id \(source.service) \(id)") }
            }
            for name in names {
                if let owner = owners[name] { parent[root(index)] = root(owner) } else { owners[name] = index }
            }
        }

        let facts = runs.map { Facts($0.activity) }
        let byStart = runs.indices.filter { facts[$0].start != nil }.sorted { facts[$0].start! < facts[$1].start! }
        var alike: [Int: Set<Int>] = [:]
        for (position, first) in byStart.enumerated() {
            for second in byStart[(position + 1)...] {
                // Two records of one workout never start more than a day apart, or two if one has only a date.
                guard facts[second].start!.timeIntervalSince(facts[first].start!) < 2 * 86_400 else { break }
                let one = root(first), other = root(second)
                guard one != other, isAlike(facts[first], facts[second]) else { continue }
                alike[one, default: []].insert(other)
                alike[other, default: []].insert(one)
            }
        }
        for (one, others) in alike {
            guard let other = others.first, others.count == 1, alike[other] == [one] else { continue }
            parent[root(one)] = root(other)
        }

        let groups = Dictionary(grouping: runs.indices, by: root).values.map { members in
            members.map { (run: runs[$0], start: facts[$0].start) }.sorted {
                ($0.run.isPublic ? 1 : 0, $0.run.key) < ($1.run.isPublic ? 1 : 0, $1.run.key)
            }
        }
        return groups.sorted {
            ($0[0].start ?? .distantPast, $0[0].run.key) > ($1[0].start ?? .distantPast, $1[0].run.key)
        }.map { $0.map(\.run) }
    }
}
