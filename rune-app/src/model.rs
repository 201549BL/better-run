use serde::{Deserialize, Serialize};

/// What a host asks Rune to draw. The iPhone sends the first two, and Android sends the rest.
///
/// A missing or unknown field is an error, so a host and this app can't quietly disagree. The samples in
/// `contract/` are checked on both sides.
#[derive(Deserialize)]
#[serde(
    tag = "screen",
    rename_all = "camelCase",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub(super) enum Screen {
    RecordStats { stats: RecordStats },
    RecordSplits { splits: Vec<Split> },
    Record(Box<Record>),
    Recovery(Recovery),
    History(History),
    Account(Account),
    Run(Box<Run>),
}

// ── iPhone ────────────────────────────────────────────────────────────────────

/// Sizes are in points, measured with the fonts SwiftUI would use.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct RecordStats {
    pub active_time: Fitted,
    pub pace: Fitted,
    pub distance: Fitted,
    pub label_size: f32,
    pub label_line_height: f32,
    pub value_size: f32,
    pub value_line_height: f32,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Fitted {
    pub text: String,
    /// Smaller than `value_size` when the text is too wide for its column.
    pub size: f32,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Split {
    pub ordinal: i32,
    pub pace: String,
    /// How much of the kilometre is covered, from 0 to 1.
    pub progress: f32,
    /// The kilometre the runner is on.
    pub partial: bool,
}

// ── Android ───────────────────────────────────────────────────────────────────

/// Before and during a run. The map behind it belongs to Android.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Record {
    pub state: RecordState,
    pub active_time: String,
    /// Kilometres, without the unit. Missing when it isn't known, which isn't the same as zero.
    pub distance: Option<String>,
    /// Minutes per kilometre, without the unit.
    pub pace: Option<String>,
    /// The pace of the kilometre the runner is on.
    pub split_pace: Option<String>,
    pub splits: Vec<Metric>,
    pub gps: Gps,
    pub belt: Belt,
    /// Shown even when the drawer is closed, because the runner may need to act.
    pub alert: Option<String>,
    pub notices: Vec<String>,
    /// The big buttons.
    pub controls: Vec<Button>,
    /// Shown at the end of the drawer.
    pub more: Vec<Button>,
}

#[derive(Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum RecordState {
    Ready,
    Recording,
    Paused,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Gps {
    pub status: String,
    pub accuracy: Option<String>,
    pub action: Option<Button>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Belt {
    pub status: String,
    pub heart_rate: Option<String>,
    pub issue: Option<String>,
    pub nearby: Vec<NearbyBelt>,
    pub actions: Vec<Button>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct NearbyBelt {
    pub id: String,
    pub name: String,
}

/// A run that stopped before it was saved.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Recovery {
    pub title: String,
    pub active_time: String,
    pub distance: String,
    pub notices: Vec<String>,
    pub actions: Vec<Button>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct History {
    /// Why some runs are missing. Trying again may help.
    pub issue: Option<String>,
    /// Something to know about older runs that trying again can't change.
    pub note: Option<String>,
    pub runs: Vec<Activity>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Activity {
    pub id: String,
    pub date: String,
    pub distance: String,
    pub pace: String,
    pub time: Metric,
    pub route: Vec<Vec<Coordinate>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Account {
    pub note: String,
}

/// A saved run, a review, or what's recorded so far.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Run {
    pub id: String,
    pub title: String,
    pub date: Option<String>,
    pub distance: String,
    pub pace: String,
    /// Moving time once the run is finished, and active time until then.
    pub time: Metric,
    pub elapsed_time: String,
    pub route: Vec<Vec<Coordinate>>,
    pub heart_rate: Vec<Metric>,
    pub splits: Vec<Metric>,
    pub notices: Vec<String>,
    pub issue: Option<String>,
    pub actions: Vec<Button>,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Coordinate {
    pub lat: f64,
    pub lon: f64,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Metric {
    pub label: String,
    pub value: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Button {
    pub command: Command,
    pub label: String,
    pub enabled: bool,
    pub style: Style,
}

#[derive(Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Style {
    Primary,
    Secondary,
    Destructive,
}

// ── Actions ───────────────────────────────────────────────────────────────────

/// What a button from the host does. Rune only sends it back.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Command {
    Start,
    StartWithoutHeartRate,
    Pause,
    Resume,
    Review,
    Save,
    Discard,
    RetrySave,
    FindGps,
    FindBelts,
    ForgetBelt,
    ShowDiagnostics,
    Export,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Tab {
    History,
    Record,
}

/// How much of the record screen Rune covers. Android sizes the map around it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum Cover {
    Map,
    Drawer,
    Stats,
}

/// What Rune tells an Android host.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "action", rename_all = "camelCase")]
pub(super) enum Action {
    Press {
        command: Command,
        /// The run whose page it was on, so a late press can't change another one.
        run: Option<String>,
    },
    OpenTab {
        tab: Tab,
    },
    OpenRun {
        run: String,
    },
    CloseRun,
    RefreshHistory,
    SelectBelt {
        belt: String,
    },
    CoverMap {
        cover: Cover,
    },
}
