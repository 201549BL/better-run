#![cfg(any(target_os = "android", target_os = "ios"))]

mod app;

rune::android_main!(app::start_native);
