//! Shows the Android screens on a computer, with the samples that both sides check.

use std::sync::Arc;

use rune::{App, AppSpec};

use super::model::{Action, Command, Screen, Tab};
use super::{Layout, State, spec};

const READY: &str = include_str!("../contract/android-ready.json");
const RECORDING: &str = include_str!("../contract/android-recording.json");
const RECOVERY: &str = include_str!("../contract/android-recovery.json");
const HISTORY: &str = include_str!("../contract/android-history.json");
const ACCOUNT: &str = include_str!("../contract/android-account.json");
const RUN: &str = include_str!("../contract/android-run.json");
const REVIEW: &str = include_str!("../contract/android-review.json");

pub(super) fn app() -> App<State> {
    App::new(AppSpec {
        scenes: &[
            ("ready", |state| state.show(screen(READY))),
            ("recording", |state| state.show(screen(RECORDING))),
            ("recovery", |state| state.show(screen(RECOVERY))),
            ("account", |state| state.show(screen(ACCOUNT))),
            ("run", |state| state.show(screen(RUN))),
            ("review", |state| state.show(screen(REVIEW))),
        ],
        ..spec(|| State {
            screen: Some(screen(HISTORY)),
            layout: Layout::Map,
            send: answer,
        })
    })
}

fn screen(sample: &str) -> Arc<Screen> {
    Arc::new(serde_json::from_str(sample).expect("the samples match the screens"))
}

/// Stands in for the Android host.
fn answer(state: &mut State, action: Action) {
    let sample = match action {
        Action::OpenTab { tab: Tab::Record } => READY,
        Action::OpenTab { tab: Tab::History } | Action::CloseRun => HISTORY,
        Action::OpenRun { .. } => RUN,
        Action::Press { command, .. } => match command {
            Command::Start | Command::StartWithoutHeartRate | Command::Resume => RECORDING,
            Command::Review => REVIEW,
            Command::Save | Command::Discard => READY,
            _ => return,
        },
        Action::RefreshHistory | Action::SelectBelt { .. } | Action::CoverMap { .. } => return,
    };
    state.show(screen(sample));
}
