use rune::{Cx, El, col};

use super::model::Screen;
use super::{State, android_pages, android_record, ios_expanded, ios_metrics};

pub(super) fn view(state: &State, cx: &mut Cx<State>) -> El {
    // A host sends its first screen right after it creates the view.
    let Some(screen) = &state.screen else {
        return col().w_full().h_full();
    };
    match screen.as_ref() {
        Screen::RecordStats { stats } => ios_metrics::compact(stats),
        Screen::RecordSplits { splits } => {
            ios_expanded::splits(splits, cx.window_size().0, cx.system_text_scale())
        }
        Screen::Record(run) => android_record::page(run, state.layout, cx),
        Screen::Recovery(run) => android_record::recovery(run, cx.system_dark()),
        Screen::History(history) => android_pages::history(history, cx),
        Screen::Account(account) => android_pages::account(account, cx),
        Screen::Run(run) => android_pages::run(run, cx),
    }
}
