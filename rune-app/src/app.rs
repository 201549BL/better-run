#[path = "android_pages.rs"]
mod android_pages;
#[path = "android_record.rs"]
mod android_record;
#[cfg(any(target_os = "ios", target_os = "android"))]
#[path = "bridge.rs"]
mod bridge;
#[path = "ios_expanded.rs"]
mod ios_expanded;
#[path = "ios_metrics.rs"]
mod ios_metrics;
#[path = "model.rs"]
mod model;
#[cfg(not(any(target_os = "ios", target_os = "android")))]
#[path = "preview.rs"]
mod preview;
#[path = "route.rs"]
mod route;
#[path = "view.rs"]
mod view;

use std::sync::Arc;

use android_record::Layout;
use model::{Action, Command, RecordState, Screen, Tab};
#[cfg(any(target_os = "ios", target_os = "android"))]
use rune::App;
use rune::{AppSpec, Key, KeyEvent, Tx};

/// The host decides which screen is shown. Rune only remembers how far its panels cover the map.
struct State {
    screen: Option<Arc<Screen>>,
    layout: Layout,
    send: fn(&mut State, Action),
}

impl State {
    fn show(&mut self, screen: Arc<Screen>) {
        let ready = |screen: &Screen| matches!(screen, Screen::Record(run) if run.state == RecordState::Ready);
        match screen.as_ref() {
            // A run can be opened from the drawer. Closing it goes back to the drawer.
            Screen::Run(_) => {}
            Screen::Record(_) => {
                if ready(&screen) && !self.screen.as_deref().is_some_and(ready) {
                    self.set_layout(Layout::Map);
                }
            }
            _ => self.set_layout(Layout::Map),
        }
        self.screen = Some(screen);
    }

    fn send(&mut self, action: Action) {
        (self.send)(self, action);
    }

    fn press(&mut self, command: Command, run: Option<String>) {
        self.send(Action::Press { command, run });
    }

    fn set_layout(&mut self, layout: Layout) {
        if layout == self.layout {
            return;
        }
        let cover = layout.cover();
        let changed = cover != self.layout.cover();
        self.layout = layout;
        if changed {
            self.send(Action::CoverMap { cover });
        }
    }
}

fn on_key(state: &mut State, event: &KeyEvent, _: &mut Tx) -> bool {
    if event.key != Key::Escape {
        return false;
    }
    match state.screen.as_deref() {
        Some(Screen::Run(_)) => state.send(Action::CloseRun),
        Some(Screen::Record(_)) if state.layout != Layout::Map => state.set_layout(Layout::Map),
        Some(Screen::Record(_) | Screen::Recovery(_)) => {
            state.send(Action::OpenTab { tab: Tab::History });
        }
        _ => return false,
    }
    true
}

fn spec(init: fn() -> State) -> AppSpec<State> {
    AppSpec {
        min_size: Some((340.0, 500.0)),
        on_key: Some(on_key),
        ..AppSpec::new("Better Run", (402.0, 800.0), init, view::view)
    }
}

#[cfg(not(any(target_os = "ios", target_os = "android")))]
pub(crate) fn start() {
    preview::app().run();
}

#[cfg(any(target_os = "ios", target_os = "android"))]
fn native_app() -> App<State> {
    App::new(AppSpec {
        setup: Some(|_, wake| bridge::subscribe(wake)),
        poll: Some(|state, _, _| {
            let Some(screen) = bridge::screen() else {
                return false;
            };
            if state
                .screen
                .as_ref()
                .is_some_and(|shown| Arc::ptr_eq(shown, &screen))
            {
                return false;
            }
            state.show(screen);
            true
        }),
        ..spec(|| State {
            screen: bridge::screen(),
            layout: Layout::Map,
            send: |_, action| bridge::send(action),
        })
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
        if bytes.is_null() {
            return;
        }
        // The Swift caller owns the buffer for the duration of this synchronous call.
        if let Err(error) = bridge::publish(unsafe { std::slice::from_raw_parts(bytes, len) }) {
            eprintln!("Rune can't read the screen from the app: {error}");
        }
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

    /// Returns what is wrong with the screen, or null.
    #[unsafe(no_mangle)]
    extern "system" fn Java_dev_rune_BetterRunActivity_publishScreen(
        mut env: JNIEnv<'_>,
        _: JObject<'_>,
        input: JString<'_>,
    ) -> jstring {
        let result = match env.get_string(&input) {
            Ok(json) => {
                bridge::publish(String::from(json).as_bytes()).map_err(|error| error.to_string())
            }
            Err(error) => Err(error.to_string()),
        };
        match result {
            Ok(()) => std::ptr::null_mut(),
            Err(error) => text(&env, error),
        }
    }

    #[unsafe(no_mangle)]
    extern "system" fn Java_dev_rune_BetterRunActivity_takeActions(
        env: JNIEnv<'_>,
        _: JObject<'_>,
    ) -> jstring {
        text(&env, bridge::drain_actions())
    }

    fn text(env: &JNIEnv<'_>, value: String) -> jstring {
        env.new_string(value)
            .map_or(std::ptr::null_mut(), JString::into_raw)
    }
}

#[cfg(test)]
#[path = "tests.rs"]
mod tests;
