import RecorderCore
import RunSpace
import SwiftUI

struct RunSplitRow {
    /// Nil if none was measured, as in a rest between intervals.
    let metres: Double?
    let seconds: Double
    var pace: Double?
    var gain: Double?
    var loss: Double?
    var bpm: Double?

    var isKilometre: Bool { metres.map { abs($0 - 1_000) <= 10 } ?? false }

    /// Splits as the record lists them. These can be any length, including rests with no distance.
    static func rows(_ laps: some Collection<ActivityRecord.Lap>, track: TrackMetrics? = nil) -> [RunSplitRow] {
        var rows = laps.map { lap in
            let metres = ActivityRecord.number(lap.distance).flatMap { $0 > 0 ? $0 : nil }
            return RunSplitRow(metres: metres, seconds: lap.seconds, pace: ActivityRecord.pace(metres: metres, seconds: lap.seconds),
                               gain: ActivityRecord.number(lap.elevationGain), bpm: lap.avgHeartRate.map(Double.init))
        }
        // Laps that are plain kilometres line up with the track's own splits, which know more about each one.
        if let track, track.splits.count == rows.count,
           zip(track.splits, rows).allSatisfy({ abs($0.distanceMetres - ($1.metres ?? 0)) <= 10 }) {
            for (index, detail) in Self.rows(track).enumerated() {
                rows[index].gain = detail.gain ?? rows[index].gain
                rows[index].loss = detail.loss
            }
        }
        return rows
    }

    /// Kilometre splits worked out from a track, or none if it measured no distance.
    static func rows(_ track: TrackMetrics) -> [RunSplitRow] {
        guard track.splits.contains(where: { $0.distanceMetres > 0 }) else { return [] }
        return track.splits.map { split in
            let elevation = track.elevation?.splits[split.ordinal]
            return RunSplitRow(metres: split.distanceMetres > 0 ? split.distanceMetres : nil, seconds: split.activeSeconds,
                               pace: split.secondsPerKilometre,
                               gain: elevation?.gainMetres, loss: elevation?.lossMetres,
                               bpm: track.splitHeartRates[split.ordinal]?.averageBPM)
        }
    }

    /// The rows a track of this run should give, sized like the real ones. Only their distances are meant to be read.
    static func placeholders(_ activity: ActivityRecord) -> [RunSplitRow] {
        // Any app can write any distance.
        guard let metres = activity.metres, metres > 0, metres < 1_000_000 else { return [] }
        let whole = Int(metres / 1_000), rest = metres - Double(whole) * 1_000
        let distances = Array(repeating: 1_000.0, count: whole) + (rest > 0 ? [rest] : [])
        let climb = activity.elevationGain.map { _ in 10.0 }
        return distances.map { metres in
            RunSplitRow(metres: metres, seconds: 300, pace: 300, gain: climb,
                        bpm: activity.metrics?.avgHeartRate.map { _ in 100 })
        }
    }
}

/// One line for each split: how long it was, its pace as a number and a bar, and its elevation and heart rate if measured.
struct RunSplits: View {
    let rows: [RunSplitRow]
    /// The colours of the pace diagram. Nil if the run has none.
    let pace: RunScale?
    var stage = RunLoadStage.done
    /// The record knows only the climb. The descent comes with the track, which can arrive after everything else.
    var elevationStage: RunLoadStage?
    var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Splits").font(.title3.bold())
                Spacer()
                if stage == .slow { Text("Still downloading…").font(.caption).foregroundStyle(.secondary) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stage == .done ? "Splits" : "Splits, loading")
            .accessibilityAddTraits(.isHeader)
            // Numbers are never cut off. The bars give way first, then the columns.
            ViewThatFits(in: .horizontal) {
                table(showsBars: true)
                table(showsBars: false)
                list
            }
            if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.splits")
    }

    private struct Column {
        let title: String
        var stage: RunLoadStage
        let text: (RunSplitRow) -> String?
    }

    /// A kilometre's time is its pace, so time gets a column only when the splits have other lengths.
    private var areKilometres: Bool {
        rows.dropLast().allSatisfy(\.isKilometre) && rows.last?.metres.map { $0 <= 1_010 } == true
    }

    private func measured(_ columns: [Column]) -> [Column] {
        columns.filter { column in rows.contains { column.text($0) != nil } }
    }

    private var paceColumns: [Column] {
        measured([
            Column(title: "Time", stage: stage) { [areKilometres] in areKilometres ? nil : RunFormatting.duration($0.seconds) },
            Column(title: "Pace", stage: stage) { $0.pace.map { RunFormatting.pace($0, includeUnit: false) } }
        ])
    }

    private var bodyColumns: [Column] {
        let elevationStage = elevationStage ?? stage
        // Without the descent, a climb isn't the change in elevation and must not look like it.
        let showsChange = elevationStage != .done || rows.contains { $0.loss != nil }
        func whole(_ value: Double) -> String { Int(value.rounded()).formatted() }
        return measured([
            Column(title: showsChange ? "Elev" : "Climb", stage: elevationStage) { row in
                row.gain.map { whole($0 - (row.loss ?? 0)) }
            },
            Column(title: "HR", stage: stage) { $0.bpm.map(whole) }
        ])
    }

    private func table(showsBars: Bool) -> some View {
        let paceColumns = paceColumns, bodyColumns = bodyColumns, areKilometres = areKilometres
        let paces = rows.compactMap(\.pace), fastest = paces.min() ?? 0, slowest = paces.max() ?? 0
        return Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text("Km").fixedSize().gridColumnAlignment(.leading)
                ForEach(paceColumns, id: \.title) { Text($0.title).fixedSize().gridColumnAlignment(.leading) }
                Spacer(minLength: 0).gridCellUnsizedAxes(.vertical)
                ForEach(bodyColumns, id: \.title) { Text($0.title).fixedSize() }
            }
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityHidden(true)
            Divider().padding(.vertical, 4).gridCellUnsizedAxes(.horizontal)
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                GridRow {
                    // Modifiers on a GridRow reach every cell, so the first one speaks for the whole line.
                    Text(areKilometres && row.isKilometre ? "\(index + 1)" : row.metres.map(DistanceFormat.kilometres) ?? "–")
                        .fixedSize()
                        .accessibilityLabel(spoken(index))
                    cells(paceColumns, row)
                    if showsBars, let pace = row.pace {
                        PaceBar(share: Self.share(pace, fastest: fastest, slowest: slowest),
                                colour: self.pace?.colour(pace) ?? RunStyle.accent, stage: stage)
                            .frame(minWidth: 40, idealWidth: 40, maxWidth: .infinity)
                            .gridCellUnsizedAxes(.vertical)
                    } else {
                        Spacer(minLength: 0).gridCellUnsizedAxes(.vertical)
                    }
                    cells(bodyColumns, row)
                }
            }
        }
        .font(.footnote)
        .monospacedDigit()
    }

    /// The fastest split fills the width. Paces less than 90 seconds apart don't use all of it, so an even run looks even.
    private static func share(_ pace: Double, fastest: Double, slowest: Double) -> Double {
        1 - 0.75 * (pace - fastest) / max(90, slowest - fastest)
    }

    /// A grid shares its width evenly and would cut a number off beside empty space, so every text keeps its full width.
    private func cells(_ columns: [Column], _ row: RunSplitRow) -> some View {
        ForEach(columns, id: \.title) { value($0.text(row) ?? "", stage: $0.stage).fixedSize().accessibilityHidden(true) }
    }

    /// For large text, which leaves no room for columns.
    private var list: some View {
        let columns = paceColumns + bodyColumns
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(rows.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    Text(rows[index].metres.map(RunFormatting.distance) ?? "No distance").fontWeight(.semibold)
                    ForEach(columns, id: \.title) { column in
                        if let text = column.text(rows[index]) { LabeledContent(column.title) { value(text, stage: column.stage) } }
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spoken(index))
                if index != rows.indices.last { Divider() }
            }
        }
        .font(.subheadline)
    }

    private func spoken(_ index: Int) -> String {
        let row = rows[index]
        let split = ["Split \(index + 1)", row.metres.map(RunFormatting.distance) ?? "No distance"]
        let measured = stage != .done ? [] : [
            RunFormatting.duration(row.seconds),
            row.pace.map { RunFormatting.pace($0) },
            row.gain.map { "Climb \(RunFormatting.elevation($0))" },
            row.loss.map { "Descent \(RunFormatting.elevation($0))" },
            row.bpm.map { "Average heart rate \(RunFormatting.bpm($0))" }
        ]
        return (split + measured.compactMap(\.self)).joined(separator: ", ")
    }

    @ViewBuilder private func value(_ text: String, stage: RunLoadStage) -> some View {
        if stage == .done {
            Text(text)
        } else {
            LoadingValue(text: text).opacity(stage == .opening ? 0 : 1)
        }
    }
}

/// Longer is faster.
private struct PaceBar: View {
    let share: Double
    let colour: Color
    let stage: RunLoadStage

    var body: some View {
        GeometryReader { space in
            if stage == .done {
                Capsule().fill(colour).frame(width: space.size.width * share, height: 8).frame(maxHeight: .infinity)
            } else {
                LoadingChart().opacity(stage == .opening ? 0 : 1)
            }
        }
        .accessibilityHidden(true)
    }
}
