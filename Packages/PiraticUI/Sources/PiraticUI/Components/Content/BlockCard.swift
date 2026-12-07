//
//  BlockCard.swift
//  PiraticUI
//
//  One card shape for every page "block" on the pointer platforms.
//

import SwiftUI

/// The card every block-shaped section is built from — reviews, facts, stills,
/// information columns. **One component, configured**: a block does not get its own
/// card because it is a different block, and two blocks side by side are the same
/// shape, the same fill and the same corner radius or they are a bug.
///
/// Two kinds, one look:
///
/// - `.interactive` — the whole card is the control. Press and pointer feedback come
///   from the card, so the content inside must not also be tappable.
/// - `.flat` — the card is a surface. It holds its own rows, any of which may be
///   controls (the table shape), or none at all.
///
/// **Fill is a `Material`, never a colour.** The detail page sits on an ambient wash
/// of the title's own artwork; a card painted in a fixed grey stops belonging to it,
/// and a material keeps sampling whatever the page is showing. Materials also do
/// their own Reduce Transparency / Increase Contrast degradation, which is why this
/// does not route through `piraticGlass` — glass is chrome floating *over* content, and
/// a block card is content.
///
/// tvOS is not a customer of this yet (its media surfaces are TVUIKit), but the card
/// compiles there and takes the system `.card` button style when interactive, so
/// nothing here has to be re-decided if a TV block ever wants it.
/// How a `BlockCard` behaves. Top-level rather than nested in the generic card, so a
/// call site can name it (`BlockCardKind.link(value:)`) without naming the card's
/// content type.
public enum BlockCardKind {
  /// The card is the control.
  case interactive(action: () -> Void)
  /// The card is the control, and what it does is navigate. A `NavigationLink` rather
  /// than a `Button` calling `push`, so Back, drag-to-open and the pointer
  /// affordances are the system's.
  case link(value: any Hashable)
  /// The card is a surface; whatever is inside owns its own interactions.
  case flat
}

public struct BlockCard<Content: View>: View {

  public typealias Kind = BlockCardKind

  private let kind: Kind
  private let width: CGFloat?
  private let height: CGFloat?
  /// Fill the height a rail hands down, rather than the card's natural one.
  private let fillsHeight: Bool
  /// A wash over the material — a review's tone. Nil is the plain card.
  private let tint: Color?
  private let content: Content

  @State private var isHovered = false
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.mediaNavigation) private var mediaNavigation
  /// One keyboard stop per control card on the Mac (`keyboardFocusCard`).
  @State private var keyboardID = UUID()

  public init(
    _ kind: Kind = .flat,
    width: CGFloat? = nil,
    height: CGFloat? = nil,
    fillsHeight: Bool = false,
    tint: Color? = nil,
    @ViewBuilder content: () -> Content
  ) {
    self.kind = kind
    self.width = width
    self.height = height
    self.fillsHeight = fillsHeight
    self.tint = tint
    self.content = content()
  }

  public var body: some View {
    switch kind {
    case .flat:
      surface
    case .interactive(let action):
      control { Button(action: action) { surface } }
        .keyboardFocusCard(keyboardID, action: action)
    case .link(let value):
      control { NavigationLink(value: value) { surface } }
        .keyboardFocusCard(keyboardID) { mediaNavigation?(value) }
    }
  }

  /// Both control kinds wear the same style, hover and press — a card that navigates
  /// must not look different from one that does something else.
  @ViewBuilder
  private func control(@ViewBuilder _ content: () -> some View) -> some View {
    content()
      .railCardInnerControl()
#if os(tvOS)
      // The system card style: focus scale, highlight and parallax are Apple's.
      .buttonStyle(.card)
#else
      .buttonStyle(CardPressStyle())
      .onHover { inside in
        withAnimation(.easeOut(duration: 0.15)) { isHovered = inside }
      }
//      .pointingHandCursorOnHover()
#endif
  }

  /// The inner frame comes **before** the padding on purpose: it is what stretches the
  /// content to the card's height, so a `Spacer` in the caller's stack can push a
  /// footer to the bottom. Sizing only the outer frame leaves the content at its
  /// natural height, pinned to the top, and every `Spacer` inside it collapsing to
  /// `minLength`.
  private var surface: some View {
    // Inside the button's label, where `CardPressStyle` says whether it is held down.
    CardPressReader { isPressed in
      CardFocusReader { isFocused in
        surface(isPressed: isPressed, isEngaged: isHovered || isFocused)
      }
    }
  }

  private func surface(isPressed: Bool, isEngaged: Bool) -> some View {
    content
      .frame(maxWidth: .infinity,
             maxHeight: fillsHeight ? .infinity : nil,
             alignment: .topLeading)
      .padding(BlockMetrics.padding)
      .frame(width: width, height: height, alignment: .topLeading)
      .frame(maxHeight: fillsHeight ? .infinity : nil)
      .background {
        ZStack {
          if let tint {
            // A tinted card is its tint alone. Over the grey material the green and red
            // read muddy (Sasha, 2026-11-30); the wash deepens on hover and press instead
            // of the material swapping, which under a colour was barely visible (2026-11-09).
            BlockMetrics.shape.fill(tint.opacity(isPressed ? 0.30 : (isEngaged ? 0.24 : 0.16)))
          } else {
            BlockMetrics.shape.fill(.regularMaterial)
            // The «Зрители» card's hover (`ScoreSummaryCard`): a primary wash over the
            // material. The thin → thick material swap alone was too faint to read
            // (Sasha, 2026-11-29).
            BlockMetrics.shape.fill(Color.primary.opacity(CardPressStyle.wash(hovered: isEngaged, pressed: isPressed)))
          }
        }
        .overlay {
          // Increase Contrast: a tinted card has no material to darken, so it gets an edge.
          if let tint, colorSchemeContrast == .increased {
            BlockMetrics.shape.strokeBorder(tint, lineWidth: 1)
          }
        }
      }
      .contentShape(BlockMetrics.shape)
  }
}

// MARK: - Press

public extension EnvironmentValues {
  /// The card around this view is held down (`CardPressStyle`), so its content can show what
  /// it shows under the pointer — the chevron, the deeper wash — on a touch screen too.
  @Entry var cardIsPressed: Bool = false
}

/// Reads `cardIsPressed` where it is set — inside the card's label. A card's own
/// `@Environment` sits outside its button and never sees the press.
public struct CardPressReader<Content: View>: View {
  @Environment(\.cardIsPressed) private var isPressed
  private let content: (Bool) -> Content

  public init(@ViewBuilder content: @escaping (Bool) -> Content) {
    self.content = content
  }

  public var body: some View { content(isPressed) }
}

/// Inside a card button's label: whether the keyboard has focused that button. Focus =
/// hover (Sasha, 2026-12-01): a card reached with Tab / arrows wears its hover wash and
/// affordance (chevron, arrow) exactly as under the pointer. Always false on tvOS, where
/// the system `.card` style already draws focus.
public struct CardFocusReader<Content: View>: View {
  @Environment(\.isFocused) private var isFocused
  @Environment(\.pageHoldsKeyboardFocus) private var pageHoldsKeyboardFocus
  @Environment(\.keyboardCardFocused) private var keyboardCardFocused
  private let content: (Bool) -> Content

  public init(@ViewBuilder content: @escaping (Bool) -> Content) {
    self.content = content
  }

  public var body: some View {
#if os(tvOS)
    content(false)
#else
    // The page's own focus reaches every card as `isFocused`: not the card's.
    content(keyboardCardFocused || (isFocused && !pageHoldsKeyboardFocus))
#endif
  }
}

public extension EnvironmentValues {
  /// True while a page container itself holds the keyboard (the Mac shell's focusable
  /// page, for Left / Right and scrolling keys). Every view inside then reads
  /// `isFocused == true`, so a card must not take that for its own focus: all of
  /// «Продолжить» lit up with Play at once (Sasha, 2026-12-01).
  @Entry var pageHoldsKeyboardFocus: Bool = false

  /// The card around this view holds the keyboard (`keyboardFocusCard`, Mac): set by the
  /// card itself, since `isFocused` does not reach every label inside it (the episode
  /// cards' `PlayerLink` never saw it, measured 2026-12-02). Inside such a card
  /// `pageHoldsKeyboardFocus` is true, so this is the only focus a card there reads.
  @Entry var keyboardCardFocused: Bool = false

  /// Tooltip on a landscape card's date line only (the episode rail's air-time source),
  /// never on the whole card: a card-wide `.help` popped up over the still and even the
  /// season pills above it (Sasha, 2026-12-07).
  @Entry var mediaCardDateHelp: String? = nil
}

/// Press feedback for every card-shaped control on the pointer platforms (`BlockCard`,
/// «Зрители»/«Критики», «Где смотреть»): the card shrinks, its wash deepens past the hover
/// one and its hover affordance (chevron, arrow) shows, with a light tap on iPhone — what the
/// TV app's «How to Watch» card does under a finger. The old 0.98 scale alone was invisible
/// under a thumb (Sasha, 2026-11-30).
///
/// The card draws its own wash from `cardIsPressed` and hover, so the darkening sits under
/// the content, never over the logo or text.
public struct CardPressStyle: ButtonStyle {
  public init() {}

  /// The primary wash over the card's material: 0 at rest, 0.06 under the pointer
  /// («Зрители», Sasha 2026-11-29), 0.14 held down.
  public static func wash(hovered: Bool, pressed: Bool) -> Double {
    pressed ? 0.14 : (hovered ? 0.06 : 0)
  }

  public func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .environment(\.cardIsPressed, configuration.isPressed)
      .scaleEffect(configuration.isPressed ? 0.95 : 1)
      .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
#if os(iOS) || os(visionOS)
      .sensoryFeedback(.impact(weight: .light), trigger: configuration.isPressed) { _, pressed in pressed }
#endif
  }
}

// MARK: - Rail

/// A row of `BlockCard`s: fixed height, horizontal scroll, page inset applied once.
///
/// The height is fixed rather than tallest-card-wins because the cards hold prose of
/// wildly different lengths — a rail that sizes itself to its longest review is a
/// rail whose height changes per title.
public struct BlockRail<Content: View>: View {
  private let height: CGFloat?
  private let inset: CGFloat
  private let spacing: CGFloat
  private let content: Content

  public init(
    height: CGFloat? = nil,
    inset: CGFloat,
    spacing: CGFloat = BlockMetrics.spacing,
    @ViewBuilder content: () -> Content
  ) {
    self.height = height
    self.inset = inset
    self.spacing = spacing
    self.content = content()
  }

  public var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: spacing) {
        content
      }
      .frame(height: height)
      .scrollTargetLayout()
      // The page's margins where it bleeds (`PageMargins`), `inset` elsewhere.
      .pageMarginPadding(fallback: inset)
      // Room above and below, as a poster shelf's rail has it: header → cards and cards →
      // the next section read the same under a block rail as under a shelf.
      .padding(.vertical, Metrics.focusPadding)
    }
    .horizontalPagingArrows()
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    // Cards are all one width, so aligning to them lands a card edge at the inset
    // instead of stopping mid-card. The system owns the deceleration.
    .scrollTargetBehavior(.viewAligned)
    // Left / Right card by card when a card in it holds the keyboard (Mac).
    .keyboardFocusRail()
  }
}

// MARK: - Metrics

/// Card geometry, in one place, so two blocks cannot drift apart.
public enum BlockMetrics {
#if os(tvOS)
  public static let cornerRadius: CGFloat = 20
  public static let padding: CGFloat = 24
  public static let spacing: CGFloat = 24
  /// A card holding running text: wide enough for a readable measure, tall enough for
  /// a heading, a few lines and a footer.
  public static let textCardWidth: CGFloat = 520
  public static let textCardHeight: CGFloat = 300
#elseif os(macOS)
  public static let cornerRadius: CGFloat = 14
  public static let padding: CGFloat = 16
  public static let spacing: CGFloat = 12
  public static let textCardWidth: CGFloat = 340
  public static let textCardHeight: CGFloat = 190
#else
  public static let cornerRadius: CGFloat = 14
  public static let padding: CGFloat = 14
  public static let spacing: CGFloat = 10
  public static let textCardWidth: CGFloat = 300
  public static let textCardHeight: CGFloat = 190
#endif

  public static var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
  }
}

// MARK: - Preview

#Preview("Block cards") {
  ScrollView {
    VStack(alignment: .leading, spacing: 24) {
      SectionHeader("Flat — the card is a surface", leadingInset: 20)
      BlockRail(height: BlockMetrics.textCardHeight, inset: 20) {
        ForEach(0..<4, id: \.self) { index in
          BlockCard(width: BlockMetrics.textCardWidth, fillsHeight: true) {
            VStack(alignment: .leading, spacing: 8) {
              Text("Card \(index + 1)")
                .font(.headline)
              Text("Fixed height, horizontal scroll, page inset applied once by the rail.")
                .font(TypeScale.detailBody)
                .foregroundStyle(.secondary)
              Spacer(minLength: 0)
              Text("Footer")
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
          }
        }
      }

      SectionHeader("Interactive — the card is the control", leadingInset: 20)
      BlockRail(height: 120, inset: 20) {
        ForEach(0..<4, id: \.self) { index in
          BlockCard(.interactive(action: {}),
                    width: BlockMetrics.textCardWidth,
                    fillsHeight: true) {
            VStack(alignment: .leading, spacing: 6) {
              Text("Card \(index + 1)")
                .font(.headline)
              Text("Hover deepens the wash; press deepens it more and scales.")
                .font(TypeScale.detailBody)
                .foregroundStyle(.secondary)
            }
          }
        }
      }
    }
    .padding(.vertical, 24)
  }
  .background {
    // Something for the material to sample — a flat fill makes every card look painted on.
    LinearGradient(colors: [.indigo, .black, .teal],
                   startPoint: .topLeading,
                   endPoint: .bottomTrailing)
      .ignoresSafeArea()
  }
  // .preferredColorScheme(.dark)
}
