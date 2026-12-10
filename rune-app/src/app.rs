#[path = "android_pages.rs"]
mod android_pages;
#[path = "android_record.rs"]
mod android_record;
#[cfg(any(target_os = "ios", target_os = "android"))]
#[path = "bridge.rs"]
mod bridge;
#[path = "history.rs"]
mod history;
#[path = "ios_expanded.rs"]
mod ios_expanded;
#[path = "ios_metrics.rs"]
mod ios_metrics;
#[path = "ios_pages.rs"]
mod ios_pages;
#[path = "model.rs"]
mod model;
#[path = "view.rs"]
mod view;

use std::sync::Arc;

use history::{SampleRun, bpm, distance, duration, issue_label, pace, sample_runs};
use model::{Action, Activity, AndroidTab, Detail, History, Metric, Recording, Snapshot};
use rune::{App, AppSpec, Key, KeyEvent, Tx};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Tab {
    History,
    Record,
    Account,
}

impl From<AndroidTab> for Tab {
    fn from(tab: AndroidTab) -> Self {
        match tab {
            AndroidTab::History => Self::History,
            AndroidTab::Record => Self::Record,
            AndroidTab::Account => Self::Account,
        }
    }
}

impl Tab {
    fn title(self) -> &'static str {
        match self {
            Self::History => "History",
            Self::Record => "Record",
            Self::Account => "Account",
        }
    }
}

struct State {
    tab: Tab,
    snapshot: Arc<Snapshot>,
    samples: Option<Vec<SampleRun>>,
    record_layout: android_record::Layout,
}

impl State {
    fn demo() -> Self {
        let samples = sample_runs();
        let snapshot = Snapshot {
            record: Recording {
                state_title: Some("Ready to run".into()),
                active_time: "0:00:00".into(),
                distance: "0.00 km".into(),
                pace: "Unavailable".into(),
                gps_status: "Waiting for a GPS fix".into(),
                belt_status: "No belt selected".into(),
                ..Recording::default()
            },
            history: History {
                local: true,
                loaded: true,
                runs: samples
                    .iter()
                    .map(|run| Activity {
                        id: run.run_id.clone(),
                        date: run.date.clone(),
                        distance: distance(run.summary.distance_metres),
                        pace: pace(run.summary.seconds_per_kilometre),
                        active_time: duration(run.summary.active_seconds),
                        route: Vec::new(),
                    })
                    .collect(),
                ..History::default()
            },
            ..Snapshot::default()
        };
        Self {
            tab: Tab::History,
            snapshot: Arc::new(snapshot),
            samples: Some(samples),
            record_layout: android_record::Layout::Map,
        }
    }

    #[cfg(any(target_os = "ios", target_os = "android"))]
    fn native() -> Self {
        let snapshot = bridge::snapshot().unwrap_or_default();
        Self {
            tab: snapshot.android_tab.map_or(Tab::Record, Tab::from),
            snapshot,
            samples: None,
            record_layout: android_record::Layout::Map,
        }
    }

    fn select(&mut self, tab: Tab) {
        if self.tab == tab {
            return;
        }
        self.tab = tab;
        if tab != Tab::Record && self.snapshot.android_tab.is_some() {
            self.set_record_layout(android_record::Layout::Map);
        }
        self.dispatch(
            match tab {
                Tab::History => "openHistory",
                Tab::Record => "openRecord",
                Tab::Account => "openAccount",
            },
            None,
        );
    }

    fn set_record_layout(&mut self, layout: android_record::Layout) {
        if layout != self.record_layout {
            self.record_layout = layout;
            self.dispatch("recordLayout", Some(layout.id().into()));
        }
    }

    fn dispatch(&mut self, kind: impl Into<String>, id: Option<String>) {
        let action = Action::new(kind, id);
        if let Some(samples) = &self.samples {
            let snapshot = Arc::get_mut(&mut self.snapshot).expect("preview owns its snapshot");
            match action.kind.as_str() {
                "openRun" => {
                    snapshot.detail = samples
                        .iter()
                        .find(|run| Some(run.run_id.as_str()) == action.id.as_deref())
                        .map(sample_detail);
                }
                "closeDetail" => snapshot.detail = None,
                _ => {}
            }
            return;
        }
        #[cfg(any(target_os = "ios", target_os = "android"))]
        bridge::send(action);
    }
}

fn sample_detail(run: &SampleRun) -> Detail {
    Detail {
        id: run.run_id.clone(),
        title: "Outdoor run".into(),
        date: run.date.clone(),
        distance: distance(run.summary.distance_metres),
        pace: pace(run.summary.seconds_per_kilometre),
        active_time: duration(run.summary.active_seconds),
        elapsed_time: duration(run.summary.elapsed_seconds),
        heart_rate: vec![
            Metric::new("Average", bpm(run.heart_rate.average_bpm)),
            Metric::new("Maximum", bpm(run.heart_rate.maximum_bpm)),
            Metric::new(
                "Coverage",
                duration(Some(run.heart_rate.covered_active_seconds)),
            ),
            Metric::new("Source", &run.source),
        ],
        notices: run
            .issues
            .iter()
            .map(|issue| issue_label(issue).into())
            .collect(),
        ..Detail::default()
    }
}

fn on_key(state: &mut State, event: &KeyEvent, _: &mut Tx) -> bool {
    if event.key != Key::Escape {
        return false;
    }
    if state.snapshot.detail.is_some() {
        state.dispatch("closeDetail", None);
        return true;
    }
    if state.snapshot.android_tab.is_some() && state.tab == Tab::Record {
        if state.record_layout == android_record::Layout::Map {
            state.select(Tab::History);
        } else {
            state.set_record_layout(android_record::Layout::Map);
        }
        return true;
    }
    false
}

fn spec(init: fn() -> State) -> AppSpec<State> {
    AppSpec {
        min_size: Some((340.0, 500.0)),
        on_key: Some(on_key),
        ..AppSpec::new("Better Run", (402.0, 800.0), init, view::view)
    }
}

fn preview_app() -> App<State> {
    App::new(AppSpec {
        scenes: &[
            ("record", |state| state.tab = Tab::Record),
            ("account", |state| state.tab = Tab::Account),
            ("detail", |state| {
                let samples = state.samples.as_ref().expect("preview samples");
                Arc::get_mut(&mut state.snapshot)
                    .expect("preview owns its snapshot")
                    .detail = samples
                    .iter()
                    .find(|run| run.revision == 11)
                    .map(sample_detail);
            }),
        ],
        ..spec(State::demo)
    })
}

pub(crate) fn start() {
    preview_app().run();
}

#[cfg(any(target_os = "ios", target_os = "android"))]
fn native_app() -> App<State> {
    App::new(AppSpec {
        setup: Some(|_, wake| bridge::subscribe(wake)),
        poll: Some(|state, _, _| {
            let Some(snapshot) = bridge::snapshot() else {
                return false;
            };
            if Arc::ptr_eq(&snapshot, &state.snapshot) {
                return false;
            }
            if let Some(tab) = snapshot.android_tab.map(Tab::from) {
                let previous = state.snapshot.record.state.as_deref();
                let current = snapshot.record.state.as_deref();
                if tab != Tab::Record || (current == Some("ready") && previous != current) {
                    state.set_record_layout(android_record::Layout::Map);
                }
                state.tab = tab;
            }
            state.snapshot = snapshot;
            true
        }),
        ..spec(State::native)
    })
}

#[cfg(target_os = "ios")]
mod ios {
    use std::ffi::c_void;

    use super::{bridge, native_app};

    #[unsafe(no_mangle)]
    extern "C" fn better_run_rune_create_view() -> *mut c_void {
        rune::ios::view_app(native_app().font_smoothing(rune::FontSmoothing::Off))
    }

    #[unsafe(no_mangle)]
    unsafe extern "C" fn better_run_rune_set_snapshot(bytes: *const u8, len: usize) {
        if !bytes.is_null() && len > 0 {
            // The Swift caller owns the buffer for the duration of this synchronous call.
            bridge::publish(unsafe { std::slice::from_raw_parts(bytes, len) });
        }
    }

    #[unsafe(no_mangle)]
    extern "C" fn better_run_rune_set_action_handler(handler: Option<bridge::ActionHandler>) {
        bridge::set_handler(handler);
    }
}

#[cfg(target_os = "android")]
pub(crate) fn start_native() {
    native_app().run();
}

#[cfg(target_os = "android")]
mod android {
    use jni::JNIEnv;
    use jni::objects::{JObject, JString};
    use jni::sys::jstring;

    use super::bridge;

    #[unsafe(no_mangle)]
    extern "system" fn Java_dev_rune_BetterRunActivity_publishSnapshot(
        mut env: JNIEnv<'_>,
        _: JObject<'_>,
        input: JString<'_>,
    ) {
        if let Ok(input) = env.get_string(&input) {
            let json = String::from(input);
            bridge::publish(json.as_bytes());
        }
    }

    #[unsafe(no_mangle)]
    extern "system" fn Java_dev_rune_BetterRunActivity_takeActions(
        env: JNIEnv<'_>,
        _: JObject<'_>,
    ) -> jstring {
        env.new_string(bridge::drain_actions())
            .map(JString::into_raw)
            .unwrap_or(std::ptr::null_mut())
    }
}

#[cfg(test)]
mod tests {
    use rune::{Env, Mods};

    use super::*;

    #[test]
    fn navigates_between_record_history_and_the_selected_run() {
        let mut runtime = preview_app().headless_runtime((402.0, 800.0), Env::default());
        runtime.set_safe_area([62.0, 0.0, 34.0, 0.0]);
        runtime.frame(0.0);
        runtime.click("tab-record");
        assert!(runtime.find("record").is_some());
        runtime.click("tab-history");
        assert!(runtime.find("history").is_some());

        let bluetooth_id = "00000000-0000-4000-8000-000000000003";
        let activity = format!("run-{bluetooth_id}");
        runtime.click(&activity);
        assert_eq!(
            runtime.state.snapshot.detail.as_ref().unwrap().id,
            bluetooth_id
        );
        assert!(runtime.find("run-detail").is_some());

        runtime.click("back-to-history");
        assert!(runtime.state.snapshot.detail.is_none());
        runtime.click(&activity);
        runtime.key(KeyEvent {
            key: Key::Escape,
            mods: Mods::default(),
        });
        runtime.frame(1.0 / 60.0);
        assert!(runtime.state.snapshot.detail.is_none());
    }
}
