/// A page that both History and Account can open. Record can also open on top of one that shows the tabs.
///
/// Such a page has to be opened by its value. Going back from Record skips a page that a link opened by itself.
enum TabPage: Hashable { case unsynced, record }
