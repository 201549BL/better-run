use rune::tok::Family;
use rune::{Color, Cx, El, ScrollSpec, TextStyle, col, color::hex, text};

use super::State;

const LIST_INSET: f32 = 16.0;
const ROW_INSET: f32 = 16.0;

pub(super) fn account(_: &State, cx: &mut Cx<State>) -> El {
    let dark = cx.system_dark();
    let scale = cx.system_text_scale();
    let background = if dark { Color::BLACK } else { named("#f2f2f7") };
    let row_background = if dark { named("#1c1c1e") } else { Color::WHITE };
    let heading = if dark {
        named("#8d8d93")
    } else {
        named("#85858b")
    };
    let secondary = if dark {
        named("#919191")
    } else {
        named("#7f7f7f")
    };

    col()
        .key("ios-account")
        .w_full()
        .h_full()
        .min_h(0.0)
        .fill(background)
        .scroll(ScrollSpec::default())
        .px(LIST_INSET)
        .pb(24.0)
        .child(
            col()
                .w_full()
                .min_h(40.333)
                .justify_center()
                .px(ROW_INSET)
                .py(6.0)
                .child(
                    label("Account", 20.333, 600.0, heading, scale)
                        .role("heading")
                        .level(2),
                ),
        )
        .child(
            col()
                .w_full()
                .radius(26.0)
                .continuous_corners()
                .fill(row_background)
                .px(ROW_INSET)
                .py(14.0)
                .child(label(
                    "The Better Run server is not configured for this build.",
                    22.167,
                    400.0,
                    secondary,
                    scale,
                )),
        )
}

fn label(value: &str, line_height: f32, weight: f32, color: Color, scale: f32) -> El {
    text(value)
        .font(
            TextStyle::new(17.0 * scale, weight)
                .family(Family::Named("System Font"))
                .lh(line_height * scale),
        )
        .color(color)
        .wrap()
}

fn named(srgb: &str) -> Color {
    hex(srgb).expect("valid iOS system color")
}
