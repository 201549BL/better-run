use rune::{Align, Color, El, TextStyle, col, row, text, tok::Family};

use super::model::RecordStats;

pub(super) fn instrument() -> El {
    // Match the surrounding SwiftUI card's sRGB instrument fill.
    col()
        .w_full()
        .h_full()
        .fill(rune::color::hex("#131d1f").unwrap())
}

pub(super) fn compact(stats: Option<&RecordStats>) -> El {
    let Some(stats) = stats else {
        return instrument();
    };
    let slots = [
        ("Active time", stats.active_time.as_str()),
        ("Avg. pace", stats.pace.as_str()),
        ("Distance", stats.distance.as_str()),
    ];

    instrument().child(
        row().w_full().gap(20.0).items_start().children(
            slots
                .into_iter()
                .zip(stats.value_sizes)
                .map(|((label, value), size)| metric(stats, label, value, size)),
        ),
    )
}

fn metric(stats: &RecordStats, label: &str, value: &str, size: f32) -> El {
    let font = Family::Named("System Font");
    let label_style = TextStyle::new(stats.label_size, 400.0)
        .family(font)
        .lh(stats.label_line_height);
    let value_style = TextStyle::new(size, 600.0)
        .family(font)
        .features("'tnum' 1");
    // SwiftUI top-aligns values as the text shrinks to fit a column.
    let baseline_adjustment = -2.0 / 3.0 - (stats.value_size - size) * 0.44;
    col()
        .w(0.0)
        .min_w(0.0)
        .grow(1.0)
        .gap(6.0)
        .child(
            text(label)
                .font(label_style)
                .color(rune::color::hex("#898e8f").unwrap())
                .offset(0.0, 1.0 / 3.0),
        )
        .child(
            text(value)
                .font(value_style)
                .color(Color::WHITE)
                .truncate()
                .h(stats.value_line_height)
                .w_full()
                .align_y(Align::Center)
                .offset(0.0, baseline_adjustment),
        )
}
