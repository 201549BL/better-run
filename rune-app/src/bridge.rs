use std::sync::{Arc, Mutex};

use rune::Waker;

use super::model::{Action, Snapshot};

#[cfg(target_os = "ios")]
pub(super) type ActionHandler = extern "C" fn(*const u8, usize);

struct Bridge {
    snapshot: Option<Arc<Snapshot>>,
    wake: Option<Waker>,
    #[cfg(target_os = "ios")]
    handler: Option<ActionHandler>,
    #[cfg(target_os = "android")]
    actions: Vec<Action>,
}

static BRIDGE: Mutex<Bridge> = Mutex::new(Bridge {
    snapshot: None,
    wake: None,
    #[cfg(target_os = "ios")]
    handler: None,
    #[cfg(target_os = "android")]
    actions: Vec::new(),
});

pub(super) fn subscribe(wake: Waker) {
    BRIDGE.lock().expect("Better Run bridge poisoned").wake = Some(wake);
}

pub(super) fn snapshot() -> Option<Arc<Snapshot>> {
    BRIDGE
        .lock()
        .expect("Better Run bridge poisoned")
        .snapshot
        .clone()
}

pub(super) fn publish(bytes: &[u8]) {
    let Ok(snapshot) = serde_json::from_slice::<Snapshot>(bytes) else {
        eprintln!("Better Run received an invalid native snapshot");
        return;
    };
    let wake = {
        let mut bridge = BRIDGE.lock().expect("Better Run bridge poisoned");
        bridge.snapshot = Some(Arc::new(snapshot));
        bridge.wake.clone()
    };
    if let Some(wake) = wake {
        wake();
    }
}

#[cfg(target_os = "ios")]
pub(super) fn set_handler(handler: Option<ActionHandler>) {
    BRIDGE.lock().expect("Better Run bridge poisoned").handler = handler;
}

#[cfg(target_os = "ios")]
pub(super) fn send(action: Action) {
    let handler = BRIDGE.lock().expect("Better Run bridge poisoned").handler;
    if let (Some(handler), Ok(json)) = (handler, serde_json::to_vec(&action)) {
        handler(json.as_ptr(), json.len());
    }
}

#[cfg(target_os = "android")]
pub(super) fn send(action: Action) {
    BRIDGE
        .lock()
        .expect("Better Run bridge poisoned")
        .actions
        .push(action);
}

#[cfg(target_os = "android")]
pub(super) fn drain_actions() -> String {
    let actions = std::mem::take(&mut BRIDGE.lock().expect("Better Run bridge poisoned").actions);
    serde_json::to_string(&actions).unwrap_or_else(|_| "[]".into())
}
