use std::sync::Mutex;

use rune::{Env, Mods};
use serde_json::{Value, json};

use super::model::{Cover, Style};
use super::*;

const READY: &str = include_str!("../contract/android-ready.json");
const RECORDING: &str = include_str!("../contract/android-recording.json");
const HISTORY: &str = include_str!("../contract/android-history.json");
const REVIEW: &str = include_str!("../contract/android-review.json");

fn sample(text: &str) -> Value {
    serde_json::from_str(text).unwrap()
}

/// Draws what a host sent, and returns what a screen reader would read.
fn read(screen: &Value, layout: Layout) -> String {
    let mut runtime = preview::app().headless_runtime((402.0, 800.0), Env::default());
    runtime.state.screen = Some(Arc::new(serde_json::from_value(screen.clone()).unwrap()));
    runtime.state.layout = layout;
    runtime.frame(0.0);
    runtime.accessibility_json().to_string()
}

#[test]
fn every_sample_is_a_screen_and_draws() {
    let folder = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("contract");
    let mut count = 0;
    for file in std::fs::read_dir(folder).unwrap() {
        let path = file.unwrap().path();
        // What Rune sends back, and a run as Android exports it.
        if path.ends_with("android-actions.json") || path.ends_with("android-export.json") {
            continue;
        }
        let screen = sample(&std::fs::read_to_string(&path).unwrap());
        assert!(read(&screen, Layout::Map).len() > 100, "{path:?}");
        count += 1;
    }
    assert_eq!(count, 9);
}

#[test]
fn a_missing_or_unknown_field_is_an_error() {
    let samples = [
        (READY, vec!["distance"]),
        (RECORDING, vec!["distance", "pace", "splitPace", "alert"]),
        (HISTORY, vec!["issue", "note"]),
        (REVIEW, vec!["date", "issue"]),
        (include_str!("../contract/ios-record-stats.json"), vec![]),
    ];
    for (text, optional) in samples {
        let whole = sample(text);
        for field in whole.as_object().unwrap().keys() {
            let mut screen = whole.clone();
            screen.as_object_mut().unwrap().remove(field);
            assert_eq!(
                serde_json::from_value::<Screen>(screen).is_ok(),
                optional.contains(&field.as_str()),
                "{field}"
            );
        }
        let mut screen = whole;
        screen["surprise"] = json!(true);
        assert!(serde_json::from_value::<Screen>(screen).is_err());
    }
}

/// The Kotlin tests read the same file.
#[test]
fn actions_look_the_way_the_android_host_reads_them() {
    use Command::*;
    let run = |id: &str| Some(format!("00000000-0000-4000-8000-00000000000{id}"));
    let mut actions: Vec<Action> = [
        (Start, None),
        (StartWithoutHeartRate, None),
        (Pause, None),
        (Resume, None),
        (Review, None),
        (Save, run("1")),
        (Discard, run("1")),
        (RetrySave, None),
        (FindGps, None),
        (FindBelts, None),
        (ForgetBelt, None),
        (ShowDiagnostics, None),
        (Export, run("3")),
    ]
    .into_iter()
    .map(|(command, run)| Action::Press { command, run })
    .collect();
    actions.extend([
        Action::OpenTab { tab: Tab::History },
        Action::OpenTab { tab: Tab::Record },
        Action::OpenRun {
            run: run("3").unwrap(),
        },
        Action::CloseRun,
        Action::RefreshHistory,
        Action::SelectBelt {
            belt: "C8:9A:01:23:45:67".into(),
        },
    ]);
    actions
        .extend([Cover::Map, Cover::Drawer, Cover::Stats].map(|cover| Action::CoverMap { cover }));
    assert_eq!(
        serde_json::to_value(actions).unwrap(),
        sample(include_str!("../contract/android-actions.json"))
    );
}

#[test]
fn unknown_distance_is_not_shown_as_zero() {
    let mut screen = sample(RECORDING);
    screen["distance"] = Value::Null;
    screen["splitPace"] = Value::Null;
    let compact = read(&screen, Layout::Map);
    assert!(compact.contains("Unavailable"));
    let expanded = read(&screen, Layout::Stats);
    assert!(expanded.contains("–:––"));
    for text in [compact, expanded] {
        assert!(!text.contains("0.00"));
    }
    assert!(read(&sample(READY), Layout::Map).contains("0.00 km"));
}

#[test]
fn a_history_that_failed_to_load_is_not_shown_as_empty() {
    let history = |issue: Value, note: Value, runs: &Value| {
        read(
            &json!({ "screen": "history", "issue": issue, "note": note, "runs": runs }),
            Layout::Map,
        )
    };
    let none = json!([]);
    let runs = &sample(HISTORY)["runs"];

    let failed = history(json!("The runs couldn’t be read."), Value::Null, &none);
    assert!(failed.contains("The runs couldn’t be read."));
    assert!(failed.contains("Try again"));
    assert!(!failed.contains("No saved runs yet"));

    let partly = history(json!("One run couldn’t be read."), Value::Null, runs);
    assert!(partly.contains("One run couldn’t be read."));
    assert!(partly.contains("2.60 km"));

    let damaged = history(
        Value::Null,
        json!("Older runs are in a damaged file."),
        &none,
    );
    assert!(damaged.contains("Older runs are in a damaged file."));
    assert!(!damaged.contains("No saved runs yet"));

    assert!(history(Value::Null, Value::Null, &none).contains("No saved runs yet"));
}

#[test]
fn the_storage_alert_shows_with_the_drawer_closed() {
    for (layout, open) in [
        (Layout::Map, false),
        (Layout::Stats, false),
        (Layout::Drawer, true),
        (Layout::StatsDrawer, true),
    ] {
        let text = read(&sample(RECORDING), layout);
        assert!(text.contains("Your run is still being recorded."));
        assert_eq!(text.contains("The run isn’t paused."), open);
        assert!(text.contains("Pause"));
    }
}

static SENT: Mutex<Vec<Action>> = Mutex::new(Vec::new());

/// One test, because the actions it collects are shared.
#[test]
fn presses_and_escape_reach_the_host() {
    let mut runtime = preview::app().headless_runtime((402.0, 800.0), Env::default());
    runtime.state.send = |_, action| SENT.lock().unwrap().push(action);
    let sent = || std::mem::take(&mut *SENT.lock().unwrap());
    let escape = KeyEvent {
        key: Key::Escape,
        mods: Mods::default(),
    };
    let review = "00000000-0000-4000-8000-000000000001";
    let press = |command, run: Option<&str>| Action::Press {
        command,
        run: run.map(String::from),
    };
    let screen = |text: &str| Arc::new(serde_json::from_str::<Screen>(text).unwrap());

    runtime.frame(0.0);
    runtime.click(&format!("run-{review}"));
    assert_eq!(sent(), [Action::OpenRun { run: review.into() }]);

    runtime.state.show(screen(REVIEW));
    runtime.frame(0.1);
    runtime.key(escape.clone());
    runtime.click("run-Save");
    assert_eq!(
        sent(),
        [Action::CloseRun, press(Command::Save, Some(review))]
    );

    runtime.state.show(screen(RECORDING));
    runtime.frame(0.2);
    runtime.click("record-Pause");
    runtime.click("record-drawer-handle");
    assert_eq!(
        sent(),
        [
            press(Command::Pause, None),
            Action::CoverMap {
                cover: Cover::Drawer
            }
        ]
    );

    // Diagnostics open on top of the drawer, and closing them goes back to it.
    runtime.state.show(screen(REVIEW));
    runtime.state.show(screen(RECORDING));
    assert_eq!(sent(), []);
    runtime.frame(0.3);
    for time in [0.4, 0.5] {
        runtime.key(escape.clone());
        runtime.frame(time);
    }
    assert_eq!(
        sent(),
        [
            Action::CoverMap { cover: Cover::Map },
            Action::OpenTab { tab: Tab::History }
        ]
    );

    // Another tab, or a new run, starts with the drawer closed.
    for next in [HISTORY, READY] {
        runtime.state.show(screen(RECORDING));
        runtime.state.set_layout(Layout::Drawer);
        sent();
        runtime.state.show(screen(next));
        assert_eq!(sent(), [Action::CoverMap { cover: Cover::Map }]);
    }

    let Screen::Record(run) = &*screen(READY) else {
        panic!()
    };
    assert!(
        run.controls
            .iter()
            .all(|button| !button.enabled && button.style == Style::Primary)
    );
    runtime.frame(0.6);
    runtime.click("record-StartWithoutHeartRate");
    assert_eq!(sent(), []);
}
