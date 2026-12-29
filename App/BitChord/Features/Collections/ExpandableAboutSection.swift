import BitChordCore
import SwiftUI
import Theming

/// The album's blurb, three lines until asked for more (DetailScreen.kt's AboutSection, which
/// Android caps for the same reason: the page should reach its track list without a wall of text
/// in between).
///
/// The fade at the cut edge is what says there is more without a second line of copy; the button
/// under it says it too, and says which way it goes.
struct ExpandableAboutSection: View {
    let text: String
    let palette: ArtworkPalette
    var collapsedLines = 3
    /// Shorter blurbs keep the whole text and get no button: "More" under two lines that already
    /// fit reads as a bug.
    var longThreshold = 140

    @State private var expanded = false

    private var isLong: Bool { text.count > longThreshold }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(CollectionsType.body)
                .foregroundStyle(palette.onBackgroundVariantColor)
                .lineLimit(expanded || !isLong ? nil : collapsedLines)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) {
                    if isLong && !expanded {
                        LinearGradient(colors: [palette.background.opacity(0), palette.background.opacity(0.85), palette.background],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 26)
                            .allowsHitTesting(false)
                    }
                }
            if isLong {
                Button {
                    Haptics.shared.play(expanded ? .collapse : .expand)
                    withAnimation(.easeInOut(duration: 0.28)) { expanded.toggle() }
                } label: {
                    Text(expanded ? "Show less" : "More")
                        .font(CollectionsType.label)
                        .foregroundStyle(palette.accentColor)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "Show less" : "More")
                .accessibilityIdentifier("detail.aboutMore")
            }
        }
        .padding(.horizontal, CollectionsMetrics.aboutGutter)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("detail.about")
    }
}
