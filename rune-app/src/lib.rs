#![cfg(target_os = "android")]

mod app;

rune::android_main!(app::start_native);
