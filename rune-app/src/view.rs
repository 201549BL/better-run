use rune::{Color, Cx, El, ScrollSpec, Shape, TextStyle, canvas_with, col, oklch, row, text, tok};

use super::model::{Activity, Button, Coordinate, Detail, IosSurface, Metric};
use super::{State, Tab, android_pages, android_record, ios_expanded, ios_metrics, ios_pages};

struct Palette {
    background: Color,
    surface: Color,
    border: Color,
    text: Color,
    secondary: Color,
    accent: Color,
    action: Color,
}

impl Palette {
    fn new(dark: bool) -> Self {
        let theme = tok::theme(dark);
        let action = oklch(0.53, 0.18, 355.0);
        Self {
            background: theme.bg,
            surface: theme.card,
            border: theme.card_border,
            text: theme.text,
            secondary: theme.text_secondary,
            accent: if dark {
                oklch(0.79, 0.14, 352.0)
            } else {
                action
            },
            action,
        }
    }
}

pub(super) fn view(state: &State, cx: &mut Cx<State>) -> El {
    match state.snapshot.surface {
        Some(IosSurface::Account) => return ios_pages::account(state, cx),
        Some(IosSurface::RecordCompact) => {
            return ios_metrics::compact(state.snapshot.record_stats.as_ref());
        }
        Some(IosSurface::RecordSplits) => {
            return ios_expanded::splits(
                &state.snapshot.recent_splits,
                cx.window_size().0,
                cx.system_text_scale(),
            );
        }
        None => {}
    }
    if state.snapshot.android_tab.is_some() {
        return if state.snapshot.detail.is_some() || state.tab != Tab::Record {
            android_pages::page(state, cx)
        } else {
            android_record::page(state, cx)
        };
    }
    let p = Palette::new(cx.system_dark());
    let [top, right, bottom, left] = cx.safe_area();
    let root = col()
        .w_full()
        .h_full()
        .items_center()
        .fill(p.background)
        .pt(top)
        .pr(right)
        .pl(left)
        .pb(bottom);

    if let Some(run) = &state.snapshot.detail {
        return root.child(detail(run, &p));
    }

    let current = match state.tab {
        Tab::Record => record(state, &p),
        Tab::History => history(state, &p),
        Tab::Account => account(state, &p),
    };
    root.child(current).child(tabs(state.tab, &p))
}

fn page(key: &str) -> El {
    col()
        .key(key)
        .w_full()
        .max_w(560.0)
        .grow(1.0)
        .min_h(0.0)
        .scroll(ScrollSpec::default())
        .px(20.0)
        .pt(22.0)
        .pb(22.0)
        .gap(14.0)
}

fn header(title: &str, preview: bool, p: &Palette) -> El {
    col()
        .gap(4.0)
        .pb(8.0)
        .child(label("Better Run", 15.0, 650.0, p.accent))
        .child(heading(title, 36.0, 1, p))
        .children(preview.then(|| copy("Sample data", p)))
}

fn tabs(selected: Tab, p: &Palette) -> El {
    row()
        .w_full()
        .max_w(560.0)
        .fill(p.surface)
        .border(1.0, p.border)
        .px(12.0)
        .py(4.0)
        .gap(8.0)
        .children([Tab::Record, Tab::History, Tab::Account].map(|tab| {
            let title = tab.title();
            row()
                .key(format!("tab-{}", title.to_lowercase()))
                .grow(1.0)
                .min_h(48.0)
                .center()
                .radius(12.0)
                .fill(if tab == selected {
                    p.accent.alpha(0.12)
                } else {
                    Color::TRANSPARENT
                })
                .role("tab")
                .label(title)
                .a11y_selected(tab == selected)
                .focusable(true)
                .press_on_return()
                .on_press(move |state: &mut State| state.select(tab))
                .child(label(
                    title,
                    15.0,
                    650.0,
                    if tab == selected {
                        p.accent
                    } else {
                        p.secondary
                    },
                ))
        }))
}

fn record(state: &State, p: &Palette) -> El {
    let run = &state.snapshot.record;
    let preview = state.samples.is_some();
    let title = run
        .state_title
        .as_deref()
        .or(run.state_label.as_deref())
        .unwrap_or("Preparing recorder");
    let (sensor_actions, record_actions): (Vec<_>, Vec<_>) =
        run.actions.iter().partition(|button| {
            matches!(
                button.kind.as_str(),
                "findGps" | "browseBelts" | "forgetBelt"
            )
        });
    let (tool_actions, primary_actions): (Vec<_>, Vec<_>) = record_actions
        .into_iter()
        .partition(|button| matches!(button.kind.as_str(), "recordMap" | "diagnostics"));
    let controls = |buttons: Vec<&Button>| {
        buttons
            .into_iter()
            .map(|button| snapshot_button("record", button, None, p))
            .collect::<Vec<_>>()
    };
    let has_controls = !primary_actions.is_empty() || preview;
    let actions = card(p)
        .children(controls(primary_actions))
        .children(preview.then(|| button("record-start", "Start", true, false, p)));

    let sensors = card(p)
        .child(heading("Sensors", 20.0, 2, p))
        .child(data_row("GPS", &run.gps_status, p))
        .child(data_row("Heart-rate belt", &run.belt_status, p))
        .children(run.belt_name.as_deref().map(|name| copy(name, p)))
        .children(
            run.heart_rate
                .as_deref()
                .map(|heart_rate| data_row("Heart rate", heart_rate, p)),
        )
        .children(run.belt_issue.as_deref().map(|issue| copy(issue, p)))
        .children(controls(sensor_actions))
        .children(run.candidates.iter().map(|belt| {
            action(
                "selectBelt",
                &belt.name,
                Some(belt.id.clone()),
                !run.busy,
                false,
                p,
            )
        }));

    page("record")
        .child(header("Record", preview, p))
        .child(
            card(p)
                .child(heading(title, 21.0, 2, p))
                .children(
                    run.state_explanation
                        .as_deref()
                        .map(|message| copy(message, p)),
                )
                .child(label("Active time", 13.0, 550.0, p.secondary))
                .child(
                    label(available(&run.active_time), 47.0, 750.0, p.text)
                        .key("record-duration")
                        .label(format!("Active time {}", available(&run.active_time)))
                        .wrap(),
                )
                .child(
                    row()
                        .gap(16.0)
                        .child(metric("Distance", &run.distance, p))
                        .child(metric("Avg. pace", &run.pace, p)),
                ),
        )
        .children(run.notices.iter().map(|notice| copy(notice, p)))
        .children(has_controls.then_some(actions))
        .child(sensors)
        .children(metric_card("Splits", &run.splits, p))
        .children(controls(tool_actions))
}

fn history(state: &State, p: &Palette) -> El {
    let history = &state.snapshot.history;
    let mut out = page("history").child(header("History", state.samples.is_some(), p));
    if !history.pending.is_empty() {
        out = out.child(
            card(p)
                .child(heading("Pending upload", 20.0, 2, p))
                .children(history.pending.iter().map(|item| {
                    col()
                        .key(&item.id)
                        .gap(4.0)
                        .child(label(&item.date, 15.0, 650.0, p.text))
                        .child(copy(
                            item.issue
                                .as_deref()
                                .unwrap_or("Waiting for the server to confirm the save."),
                            p,
                        ))
                }))
                .child(action(
                    "retryUploads",
                    "Retry uploads",
                    None,
                    true,
                    false,
                    p,
                )),
        );
    }
    out = out.children(history.pending_issue.as_deref().map(|issue| copy(issue, p)));
    if !history.signed_in && !history.local {
        return out.child(
            card(p)
                .child(heading("Your activities", 20.0, 2, p))
                .child(copy("Sign in from Account to see your saved runs.", p))
                .child(
                    button("history-open-account", "Open Account", true, true, p)
                        .on_press(|state: &mut State| state.select(Tab::Account)),
                ),
        );
    }
    if let Some(issue) = &history.issue {
        out = out.child(card(p).child(copy(issue, p)).child(action(
            "refreshHistory",
            "Try again",
            None,
            !history.loading,
            false,
            p,
        )));
    } else if history.loading || !history.loaded {
        out = out.child(copy("Loading activities…", p));
    } else if history.runs.is_empty() {
        out = out.child(
            card(p)
                .child(heading("No saved runs yet", 20.0, 2, p))
                .child(
                    button("history-open-record", "Open Record", true, true, p)
                        .on_press(|state: &mut State| state.select(Tab::Record)),
                ),
        );
    }

    out.children(history.runs.iter().map(|run| activity(run, p)))
        .children(history.has_more.then(|| {
            action(
                "loadMoreHistory",
                "Load more runs",
                None,
                !history.loading,
                false,
                p,
            )
        }))
        .children(
            (history.signed_in && !history.loading && history.issue.is_none())
                .then(|| action("refreshHistory", "Refresh History", None, true, false, p)),
        )
}

fn activity(run: &Activity, p: &Palette) -> El {
    let id = run.id.clone();
    card(p)
        .key(format!("run-{id}"))
        .role("button")
        .label(format!("Outdoor run, {}, {}", run.date, run.distance))
        .focusable(true)
        .press_on_return()
        .on_press(move |state: &mut State| state.dispatch("openRun", Some(id.clone())))
        .child(
            row()
                .items_center()
                .justify_between()
                .gap(12.0)
                .child(
                    col()
                        .gap(3.0)
                        .child(label("Outdoor run", 20.0, 700.0, p.text))
                        .child(copy(&run.date, p)),
                )
                .child(label("›", 24.0, 600.0, p.accent).a11y_hidden()),
        )
        .child(summary(&run.distance, &run.pace, &run.active_time, p))
}

fn account(state: &State, p: &Palette) -> El {
    let account = &state.snapshot.account;
    let preview = state.samples.is_some();
    let mut controls = card(p);
    if account.signed_in {
        controls = controls
            .child(heading("Signed in with Apple", 20.0, 2, p))
            .child(action("signOut", "Sign out", None, !account.busy, false, p))
            .child(action(
                "deleteAccount",
                "Delete account",
                None,
                !account.busy,
                false,
                p,
            ));
    } else if account.configured {
        controls = controls.child(action(
            "signIn",
            "Sign in with Apple",
            None,
            !account.busy,
            true,
            p,
        ));
    } else {
        controls = controls.child(copy(
            account.note.as_deref().unwrap_or(if preview {
                "Account features connect on a mobile build."
            } else {
                "The Better Run server is unavailable in this build."
            }),
            p,
        ));
    }

    let mut out = page("account")
        .child(header("Account", preview, p))
        .child(controls)
        .children(account.issue.as_deref().map(|issue| copy(issue, p)));
    if !account.unassigned.is_empty() {
        out = out.child(
            card(p)
                .child(heading("Recordings on this device", 20.0, 2, p))
                .children(account.unassigned.iter().map(|item| {
                    col()
                        .gap(6.0)
                        .child(copy(&item.date, p))
                        .children(item.issue.as_deref().map(|issue| copy(issue, p)))
                        .child(action(
                            "importRun",
                            "Import to this account",
                            Some(item.id.clone()),
                            account.signed_in && !account.busy,
                            false,
                            p,
                        ))
                })),
        );
    }
    out
}

fn detail(run: &Detail, p: &Palette) -> El {
    let back_label = if run.is_review {
        "Back to run"
    } else {
        "Back to History"
    };
    let mut out = page("run-detail")
        .child(
            button("back-to-history", back_label, false, true, p)
                .self_start()
                .on_press(|state: &mut State| state.dispatch("closeDetail", None)),
        )
        .child(col().gap(4.0).child(copy(&run.date, p)).child(heading(
            if run.title.is_empty() {
                "Outdoor run"
            } else {
                &run.title
            },
            34.0,
            1,
            p,
        )));
    if run.loading {
        return out.child(copy("Loading run details…", p));
    }
    out = out.children(run.issue.as_deref().map(|issue| copy(issue, p)));
    if let Some(trace) = route(&run.route, p) {
        out = out.child(card(p).child(heading("Route", 20.0, 2, p)).child(trace));
    }
    out.child(card(p).child(summary(&run.distance, &run.pace, &run.active_time, p)))
        .children(metric_card("Heart rate", &run.heart_rate, p))
        .children(metric_card("Splits", &run.splits, p))
        .child(
            card(p)
                .child(heading("Recording details", 20.0, 2, p))
                .child(data_row("Elapsed time", &run.elapsed_time, p)),
        )
        .children((!run.notices.is_empty()).then(|| {
            card(p)
                .child(heading("Coverage and quality", 20.0, 2, p))
                .children(run.notices.iter().map(|notice| copy(notice, p)))
        }))
        .children(
            run.actions
                .iter()
                .map(|button| snapshot_button("detail", button, Some(run.id.clone()), p)),
        )
}

fn route(segments: &[Vec<Coordinate>], p: &Palette) -> Option<El> {
    route_preview(segments, p.background, p.accent)
}

pub(super) fn route_preview(
    segments: &[Vec<Coordinate>],
    background: Color,
    accent: Color,
) -> Option<El> {
    let valid = |point: &Coordinate| point.lat.abs() <= 90.0 && point.lon.abs() <= 180.0;
    let anchor = segments.iter().flatten().find(|point| valid(point))?;
    let long_scale = anchor.lat.to_radians().cos().abs().max(1e-6);
    let segments: Vec<Vec<[f64; 2]>> = segments
        .iter()
        .flat_map(|segment| segment.split(|point| !valid(point)))
        .filter(|segment| segment.len() >= 2)
        .map(|segment| {
            segment
                .iter()
                .map(|point| {
                    [
                        ((point.lon - anchor.lon + 180.0).rem_euclid(360.0) - 180.0) * long_scale,
                        anchor.lat - point.lat,
                    ]
                })
                .collect()
        })
        .collect();
    if segments.is_empty() {
        return None;
    }
    let ([left, top], [right, bottom]) = segments.iter().flatten().fold(
        ([f64::INFINITY; 2], [f64::NEG_INFINITY; 2]),
        |(min, max), [x, y]| {
            (
                [min[0].min(*x), min[1].min(*y)],
                [max[0].max(*x), max[1].max(*y)],
            )
        },
    );
    Some(
        canvas_with(move |[width, height], _| {
            let [width, height] = [f64::from(width), f64::from(height)];
            let scale = ((width - 24.0).max(0.0) / (right - left).max(1e-9))
                .min((height - 24.0).max(0.0) / (bottom - top).max(1e-9));
            let [cx, cy] = [(left + right) * 0.5, (top + bottom) * 0.5];
            segments.iter().fold(Shape::new(), |shape, segment| {
                let path: Vec<[f32; 2]> = segment
                    .iter()
                    .map(|[x, y]| {
                        [
                            ((x - cx) * scale + width * 0.5) as f32,
                            ((y - cy) * scale + height * 0.5) as f32,
                        ]
                    })
                    .collect();
                shape.stroke(path, 3.0, accent)
            })
        })
        .w_full()
        .h(156.0)
        .fill(background)
        .radius(10.0)
        .role("img")
        .label("Recorded route"),
    )
}

fn snapshot_button(scope: &str, model: &Button, id: Option<String>, p: &Palette) -> El {
    let primary = model.style.as_deref() == Some("primary")
        || matches!(
            model.kind.as_str(),
            "start" | "saveRun" | "reviewRun" | "resume"
        );
    let enabled = model.enabled;
    let kind = model.kind.clone();
    let node = button(
        &format!("{scope}-{kind}"),
        &model.label,
        primary,
        enabled,
        p,
    );
    if enabled {
        node.on_press(move |state: &mut State| state.dispatch(kind.clone(), id.clone()))
    } else {
        node
    }
}

fn action(
    kind: &str,
    title: &str,
    id: Option<String>,
    enabled: bool,
    primary: bool,
    p: &Palette,
) -> El {
    let key = id
        .as_ref()
        .map_or_else(|| kind.to_owned(), |id| format!("{kind}-{id}"));
    let node = button(&key, title, primary, enabled, p);
    if enabled {
        let kind = kind.to_owned();
        node.on_press(move |state: &mut State| state.dispatch(kind.clone(), id.clone()))
    } else {
        node
    }
}

fn button(key: &str, title: &str, primary: bool, enabled: bool, p: &Palette) -> El {
    row()
        .key(key)
        .min_h(44.0)
        .center()
        .px(12.0)
        .py(8.0)
        .radius(12.0)
        .fill(if primary && enabled {
            p.action
        } else {
            p.accent.alpha(0.10)
        })
        .role("button")
        .label(title)
        .disabled(!enabled)
        .focusable(enabled)
        .press_on_return()
        .child(
            label(
                title,
                15.0,
                650.0,
                if !enabled {
                    p.secondary
                } else if primary {
                    Color::WHITE
                } else {
                    p.accent
                },
            )
            .wrap(),
        )
}

fn metric_card(title: &str, metrics: &[Metric], p: &Palette) -> Option<El> {
    (!metrics.is_empty()).then(|| {
        card(p).child(heading(title, 20.0, 2, p)).children(
            metrics
                .iter()
                .map(|metric| data_row(&metric.label, &metric.value, p)),
        )
    })
}

fn summary(distance: &str, pace: &str, active: &str, p: &Palette) -> El {
    row()
        .gap(10.0)
        .items_start()
        .justify_between()
        .child(metric("Distance", distance, p))
        .child(metric("Avg. pace", pace, p))
        .child(metric("Active time", active, p))
}

fn metric(name: &str, value: &str, p: &Palette) -> El {
    col()
        .grow(1.0)
        .min_w(0.0)
        .gap(3.0)
        .child(label(name, 12.0, 500.0, p.secondary).wrap())
        .child(label(available(value), 15.0, 650.0, p.text).wrap())
}

fn data_row(name: &str, value: &str, p: &Palette) -> El {
    row()
        .justify_between()
        .gap(12.0)
        .child(copy(name, p))
        .child(label(available(value), 14.0, 600.0, p.text).wrap())
}

fn available(value: &str) -> &str {
    if value.is_empty() {
        "Unavailable"
    } else {
        value
    }
}

fn card(p: &Palette) -> El {
    col()
        .w_full()
        .padding(16.0)
        .gap(12.0)
        .radius(16.0)
        .fill(p.surface)
        .border(1.0, p.border)
}

fn heading(value: &str, size: f32, level: u32, p: &Palette) -> El {
    label(value, size, 750.0, p.text)
        .role("heading")
        .level(level)
}

fn copy(value: &str, p: &Palette) -> El {
    label(value, 14.0, 400.0, p.secondary).wrap()
}

fn label(value: &str, size: f32, weight: f32, color: Color) -> El {
    text(value).font(TextStyle::new(size, weight)).color(color)
}
