import SwiftUI

/// Where the card in front of a map rests.
enum CardPlace { case low, middle, full }

/// How tall the card is, from its top to its lower edge. At `full` it covers the map.
struct CardHeights: Equatable {
    /// Nil if the card can't go lower than the middle.
    var low: CGFloat?
    var middle: CGFloat
    /// Whether a finger can pull the card up over the map.
    var opens = true

    /// The same heights as the system counts them. It adds `margin` below a height by itself.
    fileprivate func without(_ margin: CGFloat) -> CardHeights {
        CardHeights(low: low.map { $0 - margin }, middle: middle - margin, opens: opens)
    }

    fileprivate var detents: [PresentationDetent] {
        [low.map(PresentationDetent.height), .height(middle), opens ? .large : nil].compactMap(\.self)
    }

    fileprivate func detent(_ place: CardPlace) -> PresentationDetent {
        switch place {
        case .low: .height(low ?? middle)
        case .middle: .height(middle)
        case .full: opens ? .large : .height(middle)
        }
    }

    fileprivate func place(_ detent: PresentationDetent) -> CardPlace? {
        if opens, detent == .large { return .full }
        if detent == .height(middle) { return .middle }
        return low.map(PresentationDetent.height) == detent ? .low : nil
    }
}

extension View {
    /// Puts a glass card in front of this map. The map stays bright and can be moved until the card covers it.
    ///
    /// Don't read anything that changes all the time in the view that calls this. Drawing it again takes the card
    /// out of a finger's hold.
    func mapCard(isPresented: Bool, heights: CardHeights, place: Binding<CardPlace>, @ViewBuilder card: @escaping () -> some View) -> some View {
        modifier(MapCard(isPresented: isPresented, heights: heights, place: place, card: card))
    }
}

private struct MapCard<Card: View>: ViewModifier {
    let isPresented: Bool
    let heights: CardHeights
    @Binding var place: CardPlace
    let card: () -> Card
    @State private var current: CardHeights
    /// The heights the card is still moving away from. Without them it would jump, and the map would dim for a moment.
    @State private var previous: CardHeights?
    /// What the system adds below the card's height for the home indicator, on an iPhone that has one.
    @State private var margin: CGFloat = 20

    init(isPresented: Bool, heights: CardHeights, place: Binding<CardPlace>, card: @escaping () -> Card) {
        self.isPresented = isPresented
        self.heights = heights
        _place = place
        self.card = card
        _current = State(initialValue: heights)
    }

    func body(content: Content) -> some View {
        let known = [current, previous].compactMap { $0?.without(margin) }
        content
            .onGeometryChange(for: Bool.self) { $0.safeAreaInsets.bottom > 0 } action: { margin = $0 ? 20 : 0 }
            .sheet(isPresented: .constant(isPresented)) {
                card()
                    .presentationDetents(Set(known.flatMap(\.detents)), selection: detent)
                    .presentationBackgroundInteraction(.enabled(upThrough: .height(known.map(\.middle).max() ?? 0)))
                    .presentationDragIndicator(current.opens || current.low != nil ? .visible : .hidden)
                    .interactiveDismissDisabled()
            }
            .onChange(of: heights) { _, new in
                previous = current
                current = new
            }
            .task(id: heights) {
                do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                previous = nil
            }
    }

    private var detent: Binding<PresentationDetent> {
        let heights = current.without(margin)
        return Binding { heights.detent(place) } set: { detent in
            if let moved = heights.place(detent) { place = moved }
        }
    }
}
