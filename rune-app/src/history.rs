use serde::Deserialize;

#[derive(Debug, Deserialize)]
#[cfg_attr(test, derive(serde::Serialize, PartialEq))]
#[serde(rename_all = "camelCase")]
pub(crate) struct SampleRun {
    #[serde(rename = "runID")]
    pub run_id: String,
    pub revision: u32,
    pub date: String,
    pub source: String,
    pub summary: Summary,
    pub heart_rate: HeartRate,
    pub issues: Vec<String>,
}

#[derive(Debug, Deserialize)]
#[cfg_attr(test, derive(serde::Serialize, PartialEq))]
#[serde(rename_all = "camelCase")]
pub(crate) struct Summary {
    pub active_seconds: Option<f64>,
    pub elapsed_seconds: Option<f64>,
    pub distance_metres: Option<f64>,
    pub seconds_per_kilometre: Option<f64>,
}

#[derive(Debug, Deserialize)]
#[cfg_attr(test, derive(serde::Serialize, PartialEq))]
#[serde(rename_all = "camelCase")]
pub(crate) struct HeartRate {
    #[serde(rename = "averageBPM")]
    pub average_bpm: Option<f64>,
    #[serde(rename = "maximumBPM")]
    pub maximum_bpm: Option<f64>,
    pub covered_active_seconds: f64,
}

pub(crate) fn sample_runs() -> Vec<SampleRun> {
    serde_json::from_str(include_str!("../samples/history.json"))
        .expect("invalid Better Run sample history")
}

const UNAVAILABLE: &str = "Unavailable";

fn rounded_seconds(seconds: Option<f64>) -> Option<u64> {
    seconds
        .filter(|seconds| seconds.is_finite() && *seconds >= 0.0 && *seconds < i64::MAX as f64)
        .map(|seconds| seconds.round() as u64)
}

pub(crate) fn duration(seconds: Option<f64>) -> String {
    rounded_seconds(seconds).map_or_else(
        || UNAVAILABLE.to_owned(),
        |total| format!("{}:{:02}:{:02}", total / 3600, total / 60 % 60, total % 60),
    )
}

pub(crate) fn pace(seconds: Option<f64>) -> String {
    rounded_seconds(seconds).map_or_else(
        || UNAVAILABLE.to_owned(),
        |total| format!("{}:{:02} /km", total / 60, total % 60),
    )
}

pub(crate) fn distance(metres: Option<f64>) -> String {
    metres.filter(|metres| metres.is_finite()).map_or_else(
        || UNAVAILABLE.to_owned(),
        |metres| format!("{:.2} km", metres / 1000.0),
    )
}

pub(crate) fn bpm(value: Option<f64>) -> String {
    value.map_or_else(|| UNAVAILABLE.to_owned(), |value| format!("{value:.0} bpm"))
}

pub(crate) fn issue_label(issue: &str) -> &str {
    match issue {
        "ambiguousClock" => {
            "Some sensor timestamps are ambiguous. Affected intervals have no coverage."
        }
        "invalidTiming" => {
            "Timing evidence is inconsistent. Time-dependent results are unavailable."
        }
        "invalidEvidence" => "Some raw observations could not support results.",
        "rejectedGPS" => "Some GPS fixes were excluded from the route and distance.",
        "locationGap" => "GPS has gaps. Missing distance is not estimated.",
        "insufficientDistance" => "Pace needs at least 100 metres of supported distance.",
        "heartRateGap" => "Heart rate has gaps. The average uses covered active time.",
        "noHeartRate" => "No supported heart-rate duration is available.",
        _ => issue,
    }
}

#[cfg(test)]
mod tests {

    use std::{collections::BTreeMap, fs, path::Path};

    use time::{OffsetDateTime, UtcOffset};

    use super::*;

    macro_rules! fixture {
        ($name:literal) => {
            include_str!(concat!(
                "../../ios/Recorder/Tests/RunSyncTests/Fixtures/",
                $name
            ))
        };
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct IndexEntry {
        file: String,
        #[serde(rename = "runID")]
        run_id: String,
        revision: u32,
        summary: Summary,
        heart_rate: HeartRate,
        issues: Vec<String>,
    }

    #[derive(Deserialize)]
    struct Archive {
        run: ArchiveRun,
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct ArchiveRun {
        started_at: f64,
        local_offset_seconds: i32,
        heart_rate: ArchiveHeartRate,
    }

    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    enum ArchiveHeartRate {
        GpsOnly {},
        Source {
            #[serde(rename = "_0")]
            value: ArchiveSource,
        },
    }

    #[derive(Deserialize)]
    struct ArchiveSource {
        name: String,
    }

    fn project_swift_fixtures() -> Vec<SampleRun> {
        // The Swift fixture generator computes these metrics with the production recorder code.
        let entries: Vec<IndexEntry> =
            serde_json::from_str(fixture!("index.json")).expect("invalid Better Run fixture index");
        let mut latest = BTreeMap::<String, IndexEntry>::new();
        for entry in entries {
            if latest
                .get(&entry.run_id)
                .is_none_or(|previous| previous.revision < entry.revision)
            {
                latest.insert(entry.run_id.clone(), entry);
            }
        }

        let mut runs: Vec<_> = latest
            .into_values()
            .map(|entry| {
                let data = match entry.file.as_str() {
                    "legacy-gps.json" => fixture!("legacy-gps.json"),
                    "legacy-healthkit.json" => fixture!("legacy-healthkit.json"),
                    "bluetooth-r10.json" => fixture!("bluetooth-r10.json"),
                    "bluetooth-r11.json" => fixture!("bluetooth-r11.json"),
                    "empty.json" => fixture!("empty.json"),
                    name => panic!("Better Run fixture is not bundled: {name}"),
                };
                let Archive { run } =
                    serde_json::from_str(data).expect("invalid Better Run archive");
                let date = local_date(run.started_at, run.local_offset_seconds);
                let source = match run.heart_rate {
                    ArchiveHeartRate::GpsOnly {} => "GPS only".to_owned(),
                    ArchiveHeartRate::Source { value } => value.name,
                };
                (
                    run.started_at,
                    SampleRun {
                        run_id: entry.run_id,
                        revision: entry.revision,
                        date,
                        source,
                        summary: entry.summary,
                        heart_rate: entry.heart_rate,
                        issues: entry.issues,
                    },
                )
            })
            .collect();
        runs.sort_by(|(left, _), (right, _)| right.total_cmp(left));
        runs.into_iter().map(|(_, run)| run).collect()
    }

    fn local_date(seconds: f64, offset_seconds: i32) -> String {
        let offset =
            UtcOffset::from_whole_seconds(offset_seconds).expect("invalid fixture UTC offset");
        let date = OffsetDateTime::from_unix_timestamp(seconds.floor() as i64)
            .expect("invalid fixture date")
            .to_offset(offset);
        format!(
            "{} {}, {} · {:02}:{:02}",
            date.month(),
            date.day(),
            date.year(),
            date.hour(),
            date.minute()
        )
    }

    #[test]
    fn packaged_samples_match_the_swift_fixtures() {
        assert_eq!(sample_runs(), project_swift_fixtures());
    }

    #[test]
    #[ignore = "rewrites samples/history.json"]
    fn regenerate_history_samples() {
        let samples = project_swift_fixtures();
        let json = serde_json::to_string_pretty(&samples).unwrap() + "\n";
        let path = Path::new(file!())
            .parent()
            .unwrap()
            .join("../samples/history.json");
        fs::write(path, json).unwrap();
    }

    #[test]
    fn shows_only_the_latest_revision_for_each_run() {
        let runs = sample_runs();
        assert_eq!(runs.len(), 4);
        let bluetooth_runs: Vec<_> = runs
            .iter()
            .filter(|run| run.run_id.ends_with("0003"))
            .collect();
        assert_eq!(bluetooth_runs.len(), 1);
        assert_eq!(bluetooth_runs[0].revision, 11);
    }

    #[test]
    fn preserves_zero_and_unavailable_distance() {
        let runs = sample_runs();
        let gps = runs
            .iter()
            .find(|run| run.run_id.ends_with("0001"))
            .unwrap();
        let empty = runs
            .iter()
            .find(|run| run.run_id.ends_with("0004"))
            .unwrap();
        assert_eq!(distance(gps.summary.distance_metres), "0.00 km");
        assert_eq!(distance(empty.summary.distance_metres), "Unavailable");
        assert_eq!(pace(gps.summary.seconds_per_kilometre), "Unavailable");
        assert_eq!(bpm(gps.heart_rate.average_bpm), "Unavailable");
    }

    #[test]
    fn displays_fixture_values_and_original_local_time() {
        let runs = sample_runs();
        let belt = runs
            .iter()
            .find(|run| run.source == "Synthetic HRM")
            .unwrap();
        assert_eq!(belt.date, "November 14, 2023 · 23:13");
        assert_eq!(duration(belt.summary.active_seconds), "0:00:15");
        assert_eq!(duration(belt.summary.elapsed_seconds), "0:00:20");
        assert_eq!(bpm(belt.heart_rate.average_bpm), "109 bpm");
        assert_eq!(bpm(belt.heart_rate.maximum_bpm), "120 bpm");
        assert_eq!(belt.heart_rate.covered_active_seconds, 10.5);
        assert!(belt.issues.iter().any(|issue| issue == "rejectedGPS"));
        assert_eq!(
            issue_label("rejectedGPS"),
            "Some GPS fixes were excluded from the route and distance."
        );
    }
}
