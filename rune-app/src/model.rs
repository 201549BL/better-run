use serde::{Deserialize, Serialize};

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(super) struct Snapshot {
    pub record: Recording,
    pub history: History,
    pub account: Account,
    pub detail: Option<Detail>,
    pub android_tab: Option<AndroidTab>,
    pub surface: Option<IosSurface>,
    pub record_stats: Option<RecordStats>,
    pub recent_splits: Vec<ExpandedSplit>,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum AndroidTab {
    Record,
    History,
    Account,
}

#[derive(Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) enum IosSurface {
    Account,
    RecordCompact,
    RecordSplits,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct RecordStats {
    pub active_time: String,
    pub pace: String,
    pub distance: String,
    pub label_size: f32,
    pub value_size: f32,
    pub value_sizes: [f32; 3],
    pub label_line_height: f32,
    pub value_line_height: f32,
}

#[derive(Deserialize)]
pub(super) struct ExpandedSplit {
    pub ordinal: i32,
    pub pace: String,
    pub progress: f32,
    pub partial: bool,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(super) struct Recording {
    pub state: Option<String>,
    pub state_label: Option<String>,
    pub state_title: Option<String>,
    pub state_explanation: Option<String>,
    pub busy: bool,
    pub active_time: String,
    pub distance: String,
    pub pace: String,
    pub split_pace: Option<String>,
    pub gps_status: String,
    pub gps_accuracy: Option<String>,
    pub belt_status: String,
    pub belt_name: Option<String>,
    pub heart_rate: Option<String>,
    pub belt_issue: Option<String>,
    pub candidates: Vec<Belt>,
    /// Shown even when the drawer is closed, because the runner may need to act.
    pub alert: Option<String>,
    pub notices: Vec<String>,
    pub actions: Vec<Button>,
    pub splits: Vec<Metric>,
}

#[derive(Deserialize)]
pub(super) struct Belt {
    pub id: String,
    pub name: String,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(super) struct History {
    pub local: bool,
    pub signed_in: bool,
    pub loading: bool,
    pub loaded: bool,
    pub has_more: bool,
    pub issue: Option<String>,
    /// Something to know about older runs that trying again can't change.
    pub note: Option<String>,
    pub pending_issue: Option<String>,
    pub runs: Vec<Activity>,
    pub pending: Vec<Pending>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Activity {
    pub id: String,
    pub date: String,
    pub distance: String,
    pub pace: String,
    pub active_time: String,
    #[serde(default)]
    pub route: Vec<Vec<Coordinate>>,
}

#[derive(Deserialize)]
pub(super) struct Pending {
    pub id: String,
    pub date: String,
    pub issue: Option<String>,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(super) struct Account {
    pub configured: bool,
    pub signed_in: bool,
    pub busy: bool,
    pub issue: Option<String>,
    pub note: Option<String>,
    pub unassigned: Vec<Pending>,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub(super) struct Detail {
    pub id: String,
    pub title: String,
    pub date: String,
    pub distance: String,
    pub pace: String,
    pub active_time: String,
    pub elapsed_time: String,
    pub is_review: bool,
    pub route: Vec<Vec<Coordinate>>,
    pub heart_rate: Vec<Metric>,
    pub splits: Vec<Metric>,
    pub notices: Vec<String>,
    pub issue: Option<String>,
    pub loading: bool,
    pub actions: Vec<Button>,
}

#[derive(Clone, Copy, Deserialize)]
pub(super) struct Coordinate {
    pub lat: f64,
    pub lon: f64,
}

#[derive(Deserialize)]
pub(super) struct Metric {
    pub label: String,
    pub value: String,
}

impl Metric {
    pub fn new(label: &str, value: impl Into<String>) -> Self {
        Self {
            label: label.into(),
            value: value.into(),
        }
    }
}

#[derive(Deserialize)]
pub(super) struct Button {
    pub kind: String,
    pub label: String,
    pub enabled: bool,
    pub style: Option<String>,
}

#[derive(Serialize)]
pub(super) struct Action {
    pub kind: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
}

impl Action {
    pub fn new(kind: impl Into<String>, id: Option<String>) -> Self {
        Self {
            kind: kind.into(),
            id,
        }
    }
}
