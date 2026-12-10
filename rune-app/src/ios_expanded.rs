use rune::tok::Family;
use rune::{Align, Color, El, Shape, TextStyle, canvas_with, col, color::hex, row, text};

use super::ios_metrics;
use super::model::ExpandedSplit;

const FAMILY: Family = Family::Named("System Font");

pub(super) fn splits(rows: &[ExpandedSplit], width: f32, text_scale: f32) -> El {
    ios_metrics::instrument().child(card(rows, width, text_scale))
}

fn card(splits: &[ExpandedSplit], width: f32, text_scale: f32) -> El {
    let secondary = hex("#939798").expect("valid secondary split panel color");
    let content = if splits.is_empty() {
        label_text(
            "Splits appear as you cover distance.",
            15.0,
            18.0,
            400.0,
            text_scale,
            secondary,
        )
    } else {
        let (layout, columns) = if text_scale >= 1.6 {
            (col().gap(18.0), 1.0)
        } else {
            (row().gap(20.0).items_start(), splits.len() as f32)
        };
        let cell_width = ((width - 32.0 - (columns - 1.0) * 20.0) / columns).max(1.0);
        layout.children(
            splits
                .iter()
                .map(|split| split_item(split, cell_width, text_scale, secondary)),
        )
    };
    col()
        .key("record.stats.splits")
        .w_full()
        .padding(16.0)
        .gap(12.0)
        .radius(16.0)
        .continuous_corners()
        .fill(hex("#262f31").expect("valid split panel color"))
        .child(
            label_text("Splits", 17.0, 20.333, 600.0, text_scale, Color::WHITE)
                .role("heading")
                .level(2),
        )
        .child(content)
}

fn split_item(split: &ExpandedSplit, width: f32, text_scale: f32, secondary: Color) -> El {
    let progress = split.progress.clamp(0.0, 1.0);
    let tint = if split.partial {
        hex("#ff8cb8").expect("valid dark-mode accent")
    } else {
        Color::WHITE
    };
    let value_style = TextStyle::new(25.0 * text_scale, 600.0)
        .family(FAMILY)
        .features("'tnum' 1");
    let (advance, _) = rune::text::measure(&split.pace, &[], value_style, None);
    let scale = if advance > width {
        (width / advance).max(0.65)
    } else {
        1.0
    };
    col()
        .key(format!("record.split.{}", split.ordinal))
        .w(width)
        .min_w(0.0)
        .gap(6.0)
        .child(label_text(
            &format!("Kilometre {}", split.ordinal),
            12.0,
            14.333,
            400.0,
            text_scale,
            secondary,
        ))
        .child(
            text(&split.pace)
                .font(
                    TextStyle {
                        size: value_style.size * scale,
                        ..value_style
                    }
                    .optical_size(value_style.size),
                )
                .w_full()
                .h(30.0 * text_scale)
                .align_y(Align::Center)
                .color(Color::WHITE)
                .truncate(),
        )
        .child(
            canvas_with(move |[width, height], _| {
                Shape::new()
                    .rounded_rect(
                        [0.0, 0.0, width, height],
                        height / 2.0,
                        secondary.alpha(0.3),
                    )
                    .rounded_rect([0.0, 0.0, width * progress, height], height / 2.0, tint)
            })
            .w_full()
            .h(4.0)
            .role("progressbar")
            .label(format!("Split distance, {:.0} percent", progress * 100.0)),
        )
}

fn label_text(value: &str, size: f32, height: f32, weight: f32, scale: f32, color: Color) -> El {
    text(value)
        .font(
            TextStyle::new(size * scale, weight)
                .lh(height * scale)
                .family(FAMILY),
        )
        .color(color)
        .wrap()
}
