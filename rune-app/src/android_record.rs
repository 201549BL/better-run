use std::sync::LazyLock;

use rune::{
    Align, Color, Cx, El, Phase, ScrollSpec, Shape, TextStyle, canvas_with, col, el, row, text,
    tok::Family,
};

use super::State;
use super::model::{Button, Recording};

const FONT: Family = Family::Named("Roboto");
const ALERT_GAP: f32 = 12.0;
static INSTRUMENT: LazyLock<Color> = LazyLock::new(|| color("#131d1f"));
static ACTION: LazyLock<Color> = LazyLock::new(|| color("#b8215e"));
static MUTED: LazyLock<Color> = LazyLock::new(|| color("#939798"));
static PAUSED: LazyLock<Color> = LazyLock::new(|| color("#ffc729"));
static SENSOR: LazyLock<Color> = LazyLock::new(|| color("#1c1c1e"));

fn color(hex: &str) -> Color {
    rune::color::hex(hex).expect("valid Android recorder color")
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Layout {
    Map,
    Drawer,
    Stats,
    StatsDrawer,
}

impl Layout {
    pub(super) fn id(self) -> &'static str {
        match self {
            Self::Map => "map",
            Self::Drawer => "drawer",
            Self::Stats | Self::StatsDrawer => "stats",
        }
    }

    fn stats(self) -> bool {
        matches!(self, Self::Stats | Self::StatsDrawer)
    }

    fn drawer(self) -> bool {
        matches!(self, Self::Drawer | Self::StatsDrawer)
    }

    fn with_drawer(self, expanded: bool) -> Self {
        match (self.stats(), expanded) {
            (false, false) => Self::Map,
            (false, true) => Self::Drawer,
            (true, false) => Self::Stats,
            (true, true) => Self::StatsDrawer,
        }
    }
}

pub(super) fn page(state: &State, cx: &mut Cx<State>) -> El {
    let run = &state.snapshot.record;
    if matches!(run.state.as_deref(), Some("interrupted" | "reviewing")) {
        return recovery(run, cx.system_dark());
    }
    let [top, right, bottom, left] = cx.safe_area();
    let layout = state.record_layout;
    let scale = cx.system_text_scale();
    let alert_height = run.alert.as_deref().map_or(0.0, |message| {
        let width = cx.window_size().0 - left - right - 32.0;
        rune::text::measure(message, &[], alert_style(scale), Some(width)).1 + ALERT_GAP
    });
    let drawer_details_height = if layout.stats() {
        ((cx.window_size().1 - top - bottom).max(0.0) * 0.49).min(410.0)
    } else {
        (cx.window_size().1 - bottom - 124.0 - alert_height).max(0.0)
    };
    let mut view = col().key("record").w_full().h_full().pl(left).pr(right);
    if layout.stats() {
        view = view
            .fill(*INSTRUMENT)
            .pt(top)
            .child(expanded_stats(run, cx.window_size().0, scale));
    } else {
        view = view.fill(color("#f2efe9")).child(el().grow(1.0));
        if !layout.drawer() {
            view = view.child(col().w_full().px(16.0).pb(10.0).child(compact_stats(
                run,
                cx.window_size().0 - left - right,
                scale,
            )));
        }
    }
    view.child(drawer(run, layout, bottom, drawer_details_height, scale))
}

fn alert(message: &str, scale: f32) -> El {
    col()
        .key("record-alert")
        .w_full()
        .px(16.0)
        .pb(ALERT_GAP)
        .child(
            text(message)
                .font(alert_style(scale))
                .color(*PAUSED)
                .role("alert")
                .wrap(),
        )
}

fn alert_style(scale: f32) -> TextStyle {
    TextStyle::new(14.0 * scale, 500.0).family(FONT)
}

fn compact_stats(run: &Recording, width: f32, scale: f32) -> El {
    let paused = run.state.as_deref() == Some("paused");
    let ink = if paused { Color::BLACK } else { Color::WHITE };
    let distance = if run.state.as_deref() == Some("ready") {
        "0.00 km"
    } else {
        present(&run.distance)
    };
    let column_width = ((width - 100.0) / 3.0).max(0.0);
    col()
        .key("record-stats-expand")
        .w_full()
        .radius(18.0)
        .clip_rounded(18.0)
        .fill(*INSTRUMENT)
        .role("button")
        .label("Expand run stats")
        .focusable(true)
        .press_on_return()
        .on_press(|state: &mut State| state.set_record_layout(Layout::Stats))
        .on_drag(|state: &mut State, drag, _| {
            if drag.phase == Phase::Up && !drag.cancelled() && -drag.dy > drag.dx.abs().max(40.0) {
                state.set_record_layout(Layout::Stats);
            }
        })
        .child(
            row()
                .w_full()
                .min_h(48.0)
                .items_center()
                .justify_between()
                .fill(if paused { *PAUSED } else { *INSTRUMENT })
                .child(el().w(48.0))
                .child(typeface(
                    if paused { "Paused" } else { "Run" },
                    17.0 * scale,
                    600.0,
                    ink,
                ))
                .child(
                    row()
                        .size(48.0, 48.0)
                        .center()
                        .child(resize_icon(false, ink)),
                ),
        )
        .child(
            row()
                .w_full()
                .px(14.0)
                .pb(14.0)
                .gap(20.0)
                .child(
                    metric(
                        "Active time",
                        present(&run.active_time),
                        scale,
                        column_width,
                    )
                    .key("record-duration"),
                )
                .child(metric("Avg. pace", present(&run.pace), scale, column_width))
                .child(metric("Distance", distance, scale, column_width)),
        )
}

fn expanded_stats(run: &Recording, width: f32, scale: f32) -> El {
    let paused = run.state.as_deref() == Some("paused");
    let ink = if paused { Color::BLACK } else { Color::WHITE };
    let distance = if run.state.as_deref() == Some("ready") {
        "0.00"
    } else {
        run.distance.strip_suffix(" km").unwrap_or("0.00")
    };
    let pace = if run.state.as_deref() == Some("recording") {
        run.split_pace.as_deref().unwrap_or(&run.pace)
    } else {
        &run.pace
    };
    let pace = pace.strip_suffix(" /km").unwrap_or("–:––");
    let splits = col()
        .w_full()
        .padding(16.0)
        .gap(12.0)
        .radius(16.0)
        .fill(Color::WHITE.alpha(0.08))
        .child(typeface("Splits", 17.0 * scale, 600.0, Color::WHITE));
    let splits = if run.splits.is_empty() {
        splits.child(
            typeface(
                "Splits appear as you cover distance.",
                15.0 * scale,
                400.0,
                *MUTED,
            )
            .wrap(),
        )
    } else {
        let column_width = (width - 80.0 - 16.0 * run.splits.len().saturating_sub(1) as f32)
            / run.splits.len() as f32;
        splits.child(
            row().w_full().gap(16.0).children(
                run.splits
                    .iter()
                    .map(|split| metric(&split.label, &split.value, scale, column_width)),
            ),
        )
    };
    col()
        .w_full()
        .grow(1.0)
        .min_h(0.0)
        .child(
            row()
                .w_full()
                .min_h(48.0)
                .px(10.0)
                .items_center()
                .justify_between()
                .fill(if paused { *PAUSED } else { *INSTRUMENT })
                .child(el().w(48.0))
                .child(number(present(&run.active_time), 28.0 * scale, ink).key("record-duration"))
                .child(
                    row()
                        .key("record-stats-minimize")
                        .size(48.0, 48.0)
                        .center()
                        .role("button")
                        .label("Minimize run stats")
                        .focusable(true)
                        .press_on_return()
                        .on_press(|state: &mut State| state.set_record_layout(Layout::Map))
                        .child(resize_icon(true, ink)),
                )
                .on_drag(|state: &mut State, drag, _| {
                    if drag.phase == Phase::Up
                        && !drag.cancelled()
                        && drag.dy > drag.dx.abs().max(40.0)
                    {
                        state.set_record_layout(Layout::Map);
                    }
                }),
        )
        .child(
            col()
                .w_full()
                .grow(1.0)
                .min_h(0.0)
                .scroll(ScrollSpec::default())
                .px(24.0)
                .py(18.0)
                .gap(22.0)
                .child(el().grow(1.0))
                .child(large_metric(
                    if run.state.as_deref() == Some("recording") {
                        "Split avg. pace (/km)"
                    } else {
                        "Avg. pace (/km)"
                    },
                    pace,
                    86.0,
                    width,
                    scale,
                ))
                .child(el().grow(1.0))
                .child(large_metric("Distance (km)", distance, 112.0, width, scale))
                .child(el().grow(1.0))
                .child(splits),
        )
}

fn large_metric(label: &str, value: &str, size: f32, width: f32, scale: f32) -> El {
    let style = TextStyle::new(size * scale, 600.0)
        .family(FONT)
        .features("'tnum' 1");
    let (advance, _) = rune::text::measure(value, &[], style, None);
    let fit = if advance > 0.0 {
        ((width - 48.0) / advance).clamp(0.45, 1.0)
    } else {
        1.0
    };
    col()
        .w_full()
        .items_center()
        .gap(4.0)
        .child(
            text(value)
                .font(TextStyle {
                    size: style.size * fit,
                    ..style
                })
                .color(Color::WHITE)
                .align(Align::Center)
                .truncate(),
        )
        .child(
            typeface(label, 17.0 * scale, 600.0, *MUTED)
                .align(Align::Center)
                .wrap(),
        )
}

fn drawer(run: &Recording, layout: Layout, bottom: f32, details_height: f32, scale: f32) -> El {
    let is_open = layout.drawer();
    let active_controls = row().w_full().gap(20.0).px(16.0).pb(12.0).children(
        run.actions
            .iter()
            .filter(|action| {
                matches!(
                    action.kind.as_str(),
                    "start" | "startWithoutHeartRate" | "pause" | "resume" | "finish"
                )
            })
            .map(|action| {
                let primary = action.kind != "finish";
                let label = if action.kind == "start" && run.belt_name.is_none() {
                    "Start without heart rate"
                } else {
                    &action.label
                };
                record_button(action, label, primary, scale, 64.0)
                    .grow(1.0)
                    .w(0.0)
                    .min_w(0.0)
            }),
    );
    col()
        .key("record-drawer")
        .w_full()
        .pb(bottom)
        .gap(2.0)
        .corners([24.0, 24.0, 0.0, 0.0])
        .fill(*INSTRUMENT)
        .child(
            row()
                .key("record-drawer-handle")
                .w_full()
                .h(44.0)
                .center()
                .role("button")
                .label(if is_open {
                    "Collapse recording controls"
                } else {
                    "Expand recording controls"
                })
                .focusable(true)
                .press_on_return()
                .on_press(move |state: &mut State| {
                    state.set_record_layout(layout.with_drawer(!is_open))
                })
                .on_drag(move |state: &mut State, drag, _| {
                    let vertical = if is_open { drag.dy } else { -drag.dy };
                    if drag.phase == Phase::Up
                        && !drag.cancelled()
                        && vertical > drag.dx.abs().max(36.0)
                    {
                        state.set_record_layout(layout.with_drawer(!is_open));
                    }
                })
                .child(
                    el().size(46.0, 5.0)
                        .radius(2.5)
                        .fill(Color::WHITE.alpha(0.55)),
                ),
        )
        .children(run.alert.as_deref().map(|message| alert(message, scale)))
        .child(active_controls)
        .children(is_open.then(|| sensors(run, details_height, scale)))
}

fn sensors(run: &Recording, height: f32, scale: f32) -> El {
    let gps_actions = run.actions.iter().filter(|action| action.kind == "findGps");
    let belt_actions = run
        .actions
        .iter()
        .filter(|action| matches!(action.kind.as_str(), "browseBelts" | "forgetBelt"));
    let capturing = matches!(run.state.as_deref(), Some("recording" | "paused"));
    col()
        .key("record-sensors")
        .w_full()
        .h(height)
        .min_h(0.0)
        .scroll(ScrollSpec::default())
        .px(16.0)
        .py(12.0)
        .gap(12.0)
        .child(
            typeface("Sensors", 20.0 * scale, 650.0, Color::WHITE)
                .role("heading")
                .level(2),
        )
        .child(
            sensor_card("GPS", scale)
                .child(typeface(&run.gps_status, 17.0 * scale, 400.0, Color::WHITE).wrap())
                .children(run.gps_accuracy.as_deref().map(|accuracy| {
                    row()
                        .w_full()
                        .justify_between()
                        .child(typeface(
                            "Horizontal accuracy",
                            15.0 * scale,
                            400.0,
                            Color::WHITE,
                        ))
                        .child(typeface(accuracy, 15.0 * scale, 400.0, Color::WHITE))
                }))
                .children(
                    gps_actions
                        .map(|action| record_button(action, &action.label, true, scale, 52.0)),
                ),
        )
        .child(
            sensor_card(
                if capturing {
                    "Heart rate"
                } else {
                    "Heart-rate belt"
                },
                scale,
            )
            .child(
                typeface(
                    run.belt_name.as_deref().unwrap_or(if capturing {
                        "GPS only"
                    } else {
                        "Wear your belt in open connection mode."
                    }),
                    15.0 * scale,
                    400.0,
                    *MUTED,
                )
                .wrap(),
            )
            .children(
                run.heart_rate
                    .as_deref()
                    .map(|reading| typeface(reading, 25.0 * scale, 600.0, Color::WHITE)),
            )
            .children(
                run.belt_issue
                    .as_deref()
                    .map(|issue| typeface(issue, 15.0 * scale, 400.0, *PAUSED).wrap()),
            )
            .children(belt_actions.map(|action| {
                record_button(
                    action,
                    &action.label,
                    action.kind == "browseBelts",
                    scale,
                    52.0,
                )
            }))
            .children(run.candidates.iter().map(|belt| {
                let id = belt.id.clone();
                row()
                    .w_full()
                    .min_h(48.0)
                    .px(12.0)
                    .items_center()
                    .radius(14.0)
                    .fill(Color::WHITE.alpha(0.12))
                    .role("button")
                    .label(&belt.name)
                    .on_press(move |state: &mut State| {
                        state.dispatch("selectBelt", Some(id.clone()))
                    })
                    .child(typeface(&belt.name, 17.0 * scale, 500.0, Color::WHITE))
            })),
        )
        .children(
            run.notices
                .iter()
                .filter(|notice| run.alert.as_ref() != Some(*notice))
                .map(|notice| typeface(notice, 14.0 * scale, 400.0, *PAUSED).wrap()),
        )
        .children(
            run.actions
                .iter()
                .filter(|action| matches!(action.kind.as_str(), "retry" | "diagnostics"))
                .map(|action| record_button(action, &action.label, false, scale, 44.0)),
        )
}

fn sensor_card(title: &str, scale: f32) -> El {
    col()
        .w_full()
        .padding(20.0)
        .gap(10.0)
        .radius(16.0)
        .fill(*SENSOR)
        .child(
            typeface(title, 17.0 * scale, 600.0, Color::WHITE)
                .role("heading")
                .level(3),
        )
}

fn record_button(action: &Button, label: &str, primary: bool, scale: f32, height: f32) -> El {
    let kind = action.kind.clone();
    let enabled = action.enabled;
    let mut button = row()
        .key(format!("record-{}", &kind))
        .min_h(height)
        .w_full()
        .center()
        .px(12.0)
        .py(8.0)
        .radius(16.0)
        .fill(if primary && enabled {
            *ACTION
        } else {
            Color::WHITE.alpha(0.12)
        })
        .role("button")
        .label(label)
        .disabled(!enabled)
        .focusable(enabled)
        .press_on_return()
        .child(
            typeface(
                label,
                17.0 * scale,
                600.0,
                Color::WHITE.alpha(if enabled { 1.0 } else { 0.60 }),
            )
            .align(Align::Center)
            .wrap(),
        );
    if enabled {
        button = button.on_press(move |state: &mut State| state.dispatch(kind.clone(), None));
    }
    button
}

fn recovery(run: &Recording, dark: bool) -> El {
    let background = if dark { Color::BLACK } else { color("#f9f9fa") };
    let foreground = if dark { Color::WHITE } else { color("#191b1e") };
    col()
        .key("record-recovery")
        .w_full()
        .h_full()
        .fill(background)
        .scroll(ScrollSpec::default())
        .padding(20.0)
        .gap(16.0)
        .child(
            typeface(
                run.state_title
                    .as_deref()
                    .unwrap_or("Recording interrupted"),
                28.0,
                650.0,
                foreground,
            )
            .role("heading")
            .level(1)
            .wrap(),
        )
        .child(typeface("Active time", 16.0, 500.0, foreground))
        .child(number(present(&run.active_time), 60.0, foreground).key("record-duration"))
        .child(
            typeface(
                &format!("Distance  {}", present(&run.distance)),
                17.0,
                500.0,
                foreground,
            )
            .wrap(),
        )
        .children(
            run.notices
                .iter()
                .map(|notice| typeface(notice, 15.0, 400.0, foreground).wrap()),
        )
        .children(run.actions.iter().map(|action| {
            let primary = action.style.as_deref() == Some("primary");
            let button = record_button(action, &action.label, primary, 1.0, 52.0);
            if primary || dark {
                button
            } else {
                button.fill(color("#444a4c"))
            }
        }))
}

fn resize_icon(minimize: bool, ink: Color) -> El {
    canvas_with(move |_, _| {
        let line = Shape::new().stroke([[5.0, 5.0], [19.0, 19.0]], 2.0, ink);
        if minimize {
            Shape::new()
                .stroke([[5.0, 5.0], [10.0, 10.0], [10.0, 5.0]], 2.0, ink)
                .stroke([[5.0, 10.0], [10.0, 10.0]], 2.0, ink)
                .stroke([[19.0, 19.0], [14.0, 14.0], [19.0, 14.0]], 2.0, ink)
                .stroke([[14.0, 14.0], [14.0, 19.0]], 2.0, ink)
        } else {
            line.stroke([[5.0, 11.0], [5.0, 5.0], [11.0, 5.0]], 2.0, ink)
                .stroke([[13.0, 19.0], [19.0, 19.0], [19.0, 13.0]], 2.0, ink)
        }
    })
    .size(24.0, 24.0)
}

fn metric(title: &str, value: &str, scale: f32, width: f32) -> El {
    let size = 25.0 * scale;
    let font = number_style(size);
    let (advance, _) = rune::text::measure(value, &[], font, None);
    let fit = if advance > 0.0 {
        (width / advance).clamp(0.65, 1.0)
    } else {
        1.0
    };
    col()
        .w(0.0)
        .grow(1.0)
        .min_w(0.0)
        .gap(6.0)
        .child(typeface(title, 12.0 * scale, 400.0, *MUTED).truncate())
        .child(number(value, size * fit, Color::WHITE).truncate())
}

fn typeface(value: &str, size: f32, weight: f32, color: Color) -> El {
    text(value)
        .font(TextStyle::new(size, weight).family(FONT))
        .color(color)
}

fn number(value: &str, size: f32, color: Color) -> El {
    text(value).font(number_style(size)).color(color)
}

fn number_style(size: f32) -> TextStyle {
    TextStyle::new(size, 600.0)
        .family(FONT)
        .features("'tnum' 1")
}

fn present(value: &str) -> &str {
    if value.is_empty() {
        "Unavailable"
    } else {
        value
    }
}
