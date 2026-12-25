use rune::{
    Align, Color, Cx, El, ScrollSpec, Shape, TextStyle, canvas, col, color::hex, row, text,
};

use super::model::{Activity, Button, Detail, Metric};
use super::view::route_preview;
use super::{State, Tab};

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

pub(super) fn page(state: &State, cx: &mut Cx<State>) -> El {
    let p = Palette::new(cx);
    if let Some(run) = &state.snapshot.detail {
        return detail(run, &p);
    }
    match state.tab {
        Tab::History => history(state, &p),
        Tab::Account => account(state, &p),
        Tab::Record => unreachable!("Record has its own Android page"),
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

fn history(state: &State, p: &Palette) -> El {
    let history = &state.snapshot.history;
    let mut page = scrolling_page("history", p.background).h_full();
    if !history.pending.is_empty() {
        page = page.child(
            card(p)
                .child(p.heading("Pending upload", 18.0, 2))
                .children(history.pending.iter().map(|run| {
                    col()
                        .key(&run.id)
                        .gap(4.0)
                        .child(p.text(&run.date, 15.0, 600.0, p.text))
                        .child(
                            p.text(
                                run.issue
                                    .as_deref()
                                    .unwrap_or("Waiting for the server to confirm the save."),
                                14.0,
                                400.0,
                                p.secondary,
                            ),
                        )
                }))
                .child(command_button(
                    "retryUploads",
                    "Retry uploads",
                    None,
                    true,
                    Tone::Secondary,
                    p,
                )),
        );
    }
    page = page.children(
        history
            .pending_issue
            .as_deref()
            .map(|issue| p.text(issue, 14.0, 400.0, p.secondary)),
    );

    if !history.signed_in && !history.local {
        return page.child(empty_history(
            "Your activities",
            "Sign in from Account to see your saved runs.",
            "Open Account",
            Tab::Account,
            p,
        ));
    }
    page = page.children(
        history
            .note
            .as_deref()
            .map(|note| card(p).child(p.text(note, 16.0, 400.0, p.secondary))),
    );
    if let Some(issue) = &history.issue {
        page = page.child(
            card(p)
                .child(p.text(issue, 16.0, 400.0, p.secondary))
                .child(command_button(
                    "refreshHistory",
                    "Try again",
                    None,
                    !history.loading,
                    Tone::Secondary,
                    p,
                )),
        );
    } else if history.runs.is_empty() {
        if !history.loaded || history.loading {
            return page.child(p.text("Loading activities…", 16.0, 400.0, p.secondary));
        }
        if history.note.is_some() {
            return page;
        }
        return page.child(empty_history(
            "No saved runs yet",
            "Record a run and save it to see it here.",
            "Open Record",
            Tab::Record,
            p,
        ));
    }
    page.children(history.runs.iter().map(|run| activity(run, p)))
        .children(history.has_more.then(|| {
            command_button(
                "loadMoreHistory",
                "Load more runs",
                None,
                !history.loading,
                Tone::Secondary,
                p,
            )
        }))
}

fn empty_history(title: &str, description: &str, action: &str, tab: Tab, p: &Palette) -> El {
    col()
        .w_full()
        .items_center()
        .px(24.0)
        .pt(18.0)
        .gap(12.0)
        .child(runner(52.0, p.secondary))
        .child(p.heading(title, 22.0, 2).align(Align::Center))
        .child(
            p.text(description, 16.0, 400.0, p.secondary)
                .max_w(270.0)
                .align(Align::Center),
        )
        .child(
            button(action, action, true, Tone::Primary, p)
                .on_press(move |state: &mut State| state.select(tab)),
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
        .on_press(move |state: &mut State| state.dispatch("openRun", Some(id.clone())))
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

fn account(state: &State, p: &Palette) -> El {
    let account = &state.snapshot.account;
    let status = account
        .note
        .as_deref()
        .unwrap_or("The Better Run server is not configured for this build.");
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
                .gap(8.0)
                .child(p.text(status, 16.0, 400.0, p.secondary))
                .children(
                    account
                        .issue
                        .as_deref()
                        .map(|issue| p.text(issue, 15.0, 400.0, p.destructive)),
                ),
        );
    scrolling_page("account", p.grouped).h_full().child(section)
}

fn detail(run: &Detail, p: &Palette) -> El {
    let title = if run.title.is_empty() {
        "Outdoor run"
    } else {
        &run.title
    };
    let overview = col()
        .gap(6.0)
        .children((!run.date.is_empty()).then(|| p.text(&run.date, 15.0, 400.0, p.secondary)))
        .child(p.heading(title, 34.0, 1));
    let mut body = scrolling_page("run-detail", p.background);
    if run.loading {
        return body.h_full().child(overview).child(p.text(
            "Loading this run…",
            16.0,
            400.0,
            p.secondary,
        ));
    }
    let route = route_preview(&run.route, p.route, p.accent).map(|view| view.h(220.0));
    let seen_recording = !run.actions.is_empty();
    body = body
        .children(
            run.issue
                .as_deref()
                .map(|issue| p.text(issue, 16.0, 400.0, p.destructive)),
        )
        .child(
            card(p)
                .children(route.or_else(|| {
                    seen_recording.then(|| {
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
        .children(
            run.actions
                .iter()
                .filter(|button| !review_footer_button(run, button))
                .map(|button| detail_button(run, button, p)),
        );

    let mut footer = ["discardRun", "saveRun"]
        .into_iter()
        .filter_map(|kind| {
            run.actions
                .iter()
                .find(|button| review_footer_button(run, button) && button.kind == kind)
        })
        .peekable();
    col()
        .w_full()
        .h_full()
        .fill(p.background)
        .child(body)
        .children(footer.peek().is_some().then(|| {
            let layout = if p.stacked {
                col().gap(8.0)
            } else {
                row().gap(12.0)
            };
            layout
                .w_full()
                .padding(16.0)
                .children(footer.map(|button| detail_button(run, button, p).grow(1.0)))
        }))
}

fn review_footer_button(run: &Detail, button: &Button) -> bool {
    run.is_review && matches!(button.kind.as_str(), "saveRun" | "discardRun")
}

fn detail_button(run: &Detail, button: &Button, p: &Palette) -> El {
    let tone = match button.style.as_deref() {
        Some("primary") => Tone::Primary,
        Some("destructive") => Tone::Destructive,
        _ => Tone::Secondary,
    };
    command_button(
        &button.kind,
        &button.label,
        Some(run.id.clone()),
        button.enabled,
        tone,
        p,
    )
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

#[derive(Clone, Copy)]
enum Tone {
    Primary,
    Secondary,
    Destructive,
}

fn command_button(
    kind: &str,
    title: &str,
    id: Option<String>,
    enabled: bool,
    tone: Tone,
    p: &Palette,
) -> El {
    let action = kind.to_string();
    button(kind, title, enabled, tone, p)
        .on_press(move |state: &mut State| state.dispatch(action.clone(), id.clone()))
}

fn button(key: &str, title: &str, enabled: bool, tone: Tone, p: &Palette) -> El {
    let (fill, text) = if !enabled {
        (p.grouped, p.secondary)
    } else {
        match tone {
            Tone::Primary => (p.action, Color::WHITE),
            Tone::Secondary => (p.accent.alpha(0.10), p.accent),
            Tone::Destructive => (p.destructive.alpha(0.10), p.destructive),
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
