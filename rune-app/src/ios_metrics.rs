use rune::{Align, Color, El, TextStyle, col, row, text, tok::Family};

use super::model::{Fitted, RecordStats};

pub(super) fn instrument() -> El {
    // Match the surrounding SwiftUI card's sRGB instrument fill.
    col()
        .w_full()
        .h_full()
        .fill(rune::color::hex("#131d1f").unwrap())
}

pub(super) fn compact(stats: &RecordStats) -> El {
    instrument().child(row().w_full().gap(20.0).items_start().children([
        metric(stats, "Active time", &stats.active_time),
        metric(stats, "Avg. pace", &stats.pace),
        metric(stats, "Distance", &stats.distance),
    ]))
}

fn metric(stats: &RecordStats, label: &str, value: &Fitted) -> El {
    let font = Family::Named("System Font");
    let label_style = TextStyle::new(stats.label_size, 400.0)
        .family(font)
        .lh(stats.label_line_height);
    let value_style = TextStyle::new(value.size, 600.0)
        .family(font)
        .features("'tnum' 1");
    // SwiftUI top-aligns values as the text shrinks to fit a column.
    let baseline_adjustment = -2.0 / 3.0 - (stats.value_size - value.size) * 0.44;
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
            text(&value.text)
                .font(value_style)
                .color(Color::WHITE)
                .truncate()
                .h(stats.value_line_height)
                .w_full()
                .align_y(Align::Center)
                .offset(0.0, baseline_adjustment),
        )
}
