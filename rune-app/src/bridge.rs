use std::sync::{Arc, Mutex, MutexGuard};

use rune::Waker;

use super::model::{Action, Screen};

struct Bridge {
    screen: Option<Arc<Screen>>,
    wake: Option<Waker>,
    /// Waiting for the Android host to take them. The iPhone's screens have no buttons.
    actions: Vec<Action>,
}

static BRIDGE: Mutex<Bridge> = Mutex::new(Bridge {
    screen: None,
    wake: None,
    actions: Vec::new(),
});

fn bridge() -> MutexGuard<'static, Bridge> {
    BRIDGE.lock().expect("Better Run bridge poisoned")
}

pub(super) fn subscribe(wake: Waker) {
    bridge().wake = Some(wake);
}

pub(super) fn screen() -> Option<Arc<Screen>> {
    bridge().screen.clone()
}

/// Shows the host's screen. If it can't be read, the last one stays.
pub(super) fn publish(json: &[u8]) -> Result<(), serde_json::Error> {
    let screen = serde_json::from_slice(json)?;
    let wake = {
        let mut bridge = bridge();
        bridge.screen = Some(Arc::new(screen));
        bridge.wake.clone()
    };
    if let Some(wake) = wake {
        wake();
    }
    Ok(())
}

pub(super) fn send(action: Action) {
    bridge().actions.push(action);
}

#[cfg(target_os = "android")]
pub(super) fn drain_actions() -> String {
    let actions = std::mem::take(&mut bridge().actions);
    serde_json::to_string(&actions).expect("actions are plain JSON")
}
