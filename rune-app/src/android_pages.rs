use rune::{
    Align, Color, Cx, El, ScrollSpec, Shape, TextStyle, canvas, col, color::hex, row, text,
};

use super::State;
use super::model::{Account, Action, Activity, Button, Command, History, Metric, Run, Style, Tab};
use super::route::route_preview;

const PAGE_INSET: f32 = 16.0;
const CARD_INSET: f32 = 16.0;
const METRIC_GAP: f32 = 12.0;

struct Palette {
    background: Color,
    grouped: Color,
    card: Color,
    route: Color,
    border: Color,
    text: Color,
    secondary: Color,
    accent: Color,
    action: Color,
    destructive: Color,
    scale: f32,
    stacked: bool,
    viewport_width: f32,
}

impl Palette {
    fn new(cx: &Cx<State>) -> Self {
        let color = |light, dark| {
            hex(if cx.system_dark() { dark } else { light }).expect("valid Android page color")
        };
        let scale = cx.system_text_scale();
        let viewport_width = cx.window_size().0;
        Self {
            background: color("#ffffff", "#121212"),
            grouped: color("#f2f2f7", "#121212"),
            card: color("#ffffff", "#242426"),
            route: color("#edf2ed", "#1c282b"),
            border: color("#e4e3e7", "#414145"),
            text: color("#17171a", "#ffffff"),
            secondary: color("#66666d", "#b7b7be"),
            accent: color("#b8215e", "#ff8cb8"),
            action: color("#b8215e", "#b8215e"),
            destructive: color("#ad241c", "#ffaba3"),
            scale,
            stacked: viewport_width < 340.0 || scale >= 1.4,
            viewport_width,
        }
    }

    fn text(&self, value: impl Into<String>, size: f32, weight: f32, color: Color) -> El {
        text(value)
            .font(TextStyle::new(size * self.scale, weight))
            .color(color)
            .wrap()
    }

    fn heading(&self, value: &str, size: f32, level: u32) -> El {
        self.text(value, size, 700.0, self.text)
            .role("heading")
            .level(level)
    }
}

fn scrolling_page(key: &str, background: Color) -> El {
    col()
        .key(key)
        .w_full()
        .grow(1.0)
        .min_h(0.0)
        .scroll(ScrollSpec::default())
        .fill(background)
        .px(PAGE_INSET)
        .pt(12.0)
        .pb(24.0)
        .gap(16.0)
}

pub(super) fn history(history: &History, cx: &Cx<State>) -> El {
    let p = &Palette::new(cx);
    let page = scrolling_page("history", p.background).h_full().children(
        history
            .note
            .as_deref()
            .map(|note| card(p).child(p.text(note, 16.0, 400.0, p.secondary))),
    );
    // With an issue or a note there may be more runs than these, so "none yet" could be wrong.
    if history.runs.is_empty() && history.issue.is_none() && history.note.is_none() {
        return page.child(no_runs(p));
    }
    page.children(history.issue.as_deref().map(|issue| {
        card(p)
            .child(p.text(issue, 16.0, 400.0, p.secondary))
            .child(
                button("refresh-history", "Try again", true, Style::Secondary, p)
                    .on_press(|state: &mut State| state.send(Action::RefreshHistory)),
            )
    }))
    .children(history.runs.iter().map(|run| activity(run, p)))
}

fn no_runs(p: &Palette) -> El {
    col()
        .w_full()
        .items_center()
        .px(24.0)
        .pt(18.0)
        .gap(12.0)
        .child(runner(52.0, p.secondary))
        .child(p.heading("No saved runs yet", 22.0, 2).align(Align::Center))
        .child(
            p.text(
                "Record a run and save it to see it here.",
                16.0,
                400.0,
                p.secondary,
            )
            .max_w(270.0)
            .align(Align::Center),
        )
        .child(
            button("open-record", "Open Record", true, Style::Primary, p)
                .on_press(|state: &mut State| state.send(Action::OpenTab { tab: Tab::Record })),
        )
}

fn activity(run: &Activity, p: &Palette) -> El {
    let id = run.id.clone();
    let preview = route_preview(&run.route, p.route, p.accent)
        .map(|view| view.h(190.0).radius(0.0).a11y_hidden())
        .unwrap_or_else(|| {
            col()
                .w_full()
                .min_h(64.0)
                .center()
                .fill(p.route)
                .child(p.text("No recorded route", 14.0, 400.0, p.secondary))
        });
    col()
        .key(format!("run-{id}"))
        .w_full()
        .radius(16.0)
        .clip_rounded(16.0)
        .fill(p.card)
        .border(1.0, p.border)
        .role("button")
        .label(format!("Outdoor run, {}", run.date))
        .focusable(true)
        .press_on_return()
        .on_press(move |state: &mut State| state.send(Action::OpenRun { run: id.clone() }))
        .child(preview)
        .child(
            col()
                .w_full()
                .padding(CARD_INSET)
                .gap(16.0)
                .child(
                    row()
                        .w_full()
                        .items_center()
                        .gap(12.0)
                        .child(
                            col()
                                .size(42.0, 42.0)
                                .center()
                                .radius(12.0)
                                .fill(p.accent.alpha(0.12))
                                .child(runner(20.0, p.accent)),
                        )
                        .child(
                            col()
                                .min_w(0.0)
                                .grow(1.0)
                                .gap(2.0)
                                .child(p.heading("Outdoor run", 20.0, 2))
                                .child(p.text(&run.date, 14.0, 400.0, p.secondary)),
                        )
                        .child(p.text("›", 24.0, 500.0, p.secondary).a11y_hidden()),
                )
                .child(summary(&run.distance, &run.pace, &run.active_time, p)),
        )
}

pub(super) fn account(account: &Account, cx: &Cx<State>) -> El {
    let p = &Palette::new(cx);
    let section = col()
        .w_full()
        .gap(8.0)
        .child(p.heading("Account", 16.0, 2).color(p.secondary).px(16.0))
        .child(
            col()
                .w_full()
                .radius(24.0)
                .fill(p.card)
                .padding(16.0)
                .child(p.text(&account.note, 16.0, 400.0, p.secondary)),
        );
    scrolling_page("account", p.grouped).h_full().child(section)
}

pub(super) fn run(run: &Run, cx: &Cx<State>) -> El {
    let p = &Palette::new(cx);
    let overview = col()
        .gap(6.0)
        .children(
            run.date
                .as_deref()
                .map(|date| p.text(date, 15.0, 400.0, p.secondary)),
        )
        .child(p.heading(&run.title, 34.0, 1));
    let route = route_preview(&run.route, p.route, p.accent).map(|view| view.h(220.0));
    let (footer, actions): (Vec<_>, Vec<_>) = run
        .actions
        .iter()
        .partition(|button| matches!(button.command, Command::Discard | Command::Save));
    let body = scrolling_page("run", p.background)
        .children(
            run.issue
                .as_deref()
                .map(|issue| p.text(issue, 16.0, 400.0, p.destructive)),
        )
        .child(
            card(p)
                .children(route.or_else(|| {
                    // Diagnostics have no actions, and say what is missing in words.
                    (!run.actions.is_empty()).then(|| {
                        col()
                            .min_h(78.0)
                            .center()
                            .radius(14.0)
                            .fill(p.route)
                            .padding(8.0)
                            .child(
                                p.text("No supported route", 15.0, 600.0, p.secondary)
                                    .align(Align::Center),
                            )
                    })
                }))
                .child(overview)
                .child(summary(&run.distance, &run.pace, &run.active_time, p)),
        )
        .children(metric_section("Splits", &run.splits, p))
        .children(metric_section("Heart rate", &run.heart_rate, p))
        .child(
            section("Recording details", p).child(card(p).child(data_row(
                "Elapsed time",
                &run.elapsed_time,
                p,
            ))),
        )
        .children((!run.notices.is_empty()).then(|| {
            section("Coverage and quality", p).children(
                run.notices
                    .iter()
                    .map(|notice| p.text(notice, 15.0, 400.0, p.secondary)),
            )
        }))
        .children(actions.into_iter().map(|button| run_button(run, button, p)));

    col()
        .w_full()
        .h_full()
        .fill(p.background)
        .child(body)
        .children((!footer.is_empty()).then(|| {
            let layout = if p.stacked {
                col().gap(8.0)
            } else {
                row().gap(12.0)
            };
            layout.w_full().padding(16.0).children(
                footer
                    .into_iter()
                    .map(|button| run_button(run, button, p).grow(1.0)),
            )
        }))
}

fn run_button(run: &Run, model: &Button, p: &Palette) -> El {
    let command = model.command;
    let id = run.id.clone();
    button(
        &format!("run-{command:?}"),
        &model.label,
        model.enabled,
        model.style,
        p,
    )
    .on_press(move |state: &mut State| state.press(command, Some(id.clone())))
}

fn card(p: &Palette) -> El {
    col()
        .w_full()
        .radius(16.0)
        .fill(p.card)
        .border(1.0, p.border)
        .padding(CARD_INSET)
        .gap(14.0)
}

fn section(title: &str, p: &Palette) -> El {
    col()
        .w_full()
        .gap(8.0)
        .child(p.heading(title, 17.0, 2).color(p.secondary).px(4.0))
}

fn metric_section(title: &str, metrics: &[Metric], p: &Palette) -> Option<El> {
    (!metrics.is_empty()).then(|| {
        section(title, p).child(
            card(p).children(
                metrics
                    .iter()
                    .map(|metric| data_row(&metric.label, &metric.value, p)),
            ),
        )
    })
}

fn data_row(name: &str, value: &str, p: &Palette) -> El {
    let layout = if p.stacked {
        col().gap(4.0)
    } else {
        row().gap(12.0).justify_between()
    };
    layout
        .w_full()
        .child(p.text(name, 15.0, 400.0, p.secondary))
        .child(p.text(value, 15.0, 600.0, p.text))
}

fn summary(distance: &str, pace: &str, active: &str, p: &Palette) -> El {
    let content_width = p.viewport_width - 2.0 * (PAGE_INSET + CARD_INSET);
    let column_width = if p.stacked {
        content_width
    } else {
        (content_width - 2.0 * METRIC_GAP) / 3.0
    };
    let layout = if p.stacked {
        col().gap(METRIC_GAP)
    } else {
        row().items_start().gap(METRIC_GAP)
    };
    layout.w_full().children(
        [
            ("Distance", distance),
            ("Avg. pace", pace),
            ("Active time", active),
        ]
        .map(|(name, value)| {
            let font = TextStyle::new(22.0 * p.scale, 650.0).features("'tnum' 1");
            let (advance, _) = rune::text::measure(value, &[], font, None);
            let available = (column_width - 1.0).max(1.0);
            let fit = (available / advance.max(available)).max(0.65);
            let column = if p.stacked {
                col().w_full()
            } else {
                col().w(0.0).grow(1.0)
            };
            column
                .min_w(0.0)
                .clip_x()
                .gap(4.0)
                .child(p.text(name, 12.0, 400.0, p.secondary))
                .child(
                    text(value)
                        .font(TextStyle {
                            size: font.size * fit,
                            ..font
                        })
                        .color(p.text)
                        .wrap_anywhere(),
                )
        }),
    )
}

fn button(key: &str, title: &str, enabled: bool, style: Style, p: &Palette) -> El {
    let (fill, text) = if !enabled {
        (p.grouped, p.secondary)
    } else {
        match style {
            Style::Primary => (p.action, Color::WHITE),
            Style::Secondary => (p.accent.alpha(0.10), p.accent),
            Style::Destructive => (p.destructive.alpha(0.10), p.destructive),
        }
    };
    row()
        .key(key)
        .min_h(48.0)
        .center()
        .px(16.0)
        .py(10.0)
        .radius(24.0)
        .fill(fill)
        .role("button")
        .label(title)
        .focusable(enabled)
        .disabled(!enabled)
        .press_on_return()
        .child(p.text(title, 15.0, 600.0, text).align(Align::Center))
}

fn runner(size: f32, color: Color) -> El {
    let head: Vec<_> = (0..16)
        .map(|point| {
            let angle = std::f32::consts::TAU * point as f32 / 16.0;
            [15.65 + 2.15 * angle.cos(), 3.25 + 2.15 * angle.sin()]
        })
        .collect();
    let shape = Shape::new()
        .view_box(24.0, 24.0)
        .fill(head, color)
        .stroke(
            [
                [8.0, 11.1],
                [10.0, 7.8],
                [14.1, 7.6],
                [17.5, 11.0],
                [21.0, 11.0],
            ],
            size / 11.0,
            color,
        )
        .stroke(
            [[14.1, 7.6], [11.0, 13.3], [15.6, 16.1], [13.4, 21.4]],
            size / 11.0,
            color,
        )
        .stroke([[11.0, 13.3], [8.8, 17.3], [3.8, 20.1]], size / 11.0, color);
    canvas(shape).size(size, size).a11y_hidden()
}
