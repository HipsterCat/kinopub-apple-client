//
//  DeviceCodeSignInView.swift
//  Piratic
//
//  One screen for every sign-in with a code typed on another device: kino.pub's device
//  activation, Trakt's device code and Plex's PIN. The service's mark, the code in tiles
//  (click to copy, with the "Copied" HUD), the time left on a ring, Activate that copies
//  and opens the page, Share for another device, and a close cross where the screen can
//  be closed. Plex's sheet was a second-rate copy of kino.pub's, with no copy HUD and no
//  Share: one design, written once (Sasha, 2026-11-10).
//
//  Layout never moves. The tiles are always on screen at their final size — empty while a
//  code is in flight — and the characters blur in when it lands, instead of a spinner that
//  pushes the page around every time the code is replaced.
//

import SwiftUI
import PiraticUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Where a code sign-in stands, whichever service asks for it.
struct DeviceCodeSignInState: Equatable {
  var code: String = ""
  /// What the viewer types into a browser: `kino.pub/device`, `plex.tv/link`.
  var displayURL: String = ""
  var validRange: ClosedRange<Date>?
  var isExpired = false
  var errorMessage: String?
  var isBusy = false

  var canCopy: Bool {
#if os(tvOS)
    false
#else
    !code.isEmpty && !isExpired
#endif
  }
}

struct DeviceCodeSignInView<Logo: View>: View {
  struct Actions {
    /// Copy the code; the host shows the HUD.
    var copy: () -> Void
    /// Copy, then open the page.
    var activate: () -> Void
    var newCode: () -> Void
    var retry: () -> Void
    /// The ring ran out: the host checks and marks the code expired.
    var ringRanOut: () -> Void = {}
    /// Nil where the screen cannot be closed (kino.pub's own sign-in).
    var close: (() -> Void)?
  }

  let title: String
  let message: String
  let activateTitle: String
  let state: DeviceCodeSignInState
  /// Tiles drawn before the first code lands, so it does not resize the screen.
  var placeholderTiles = 5
  let shareURL: URL
  let shareMessage: String
  let actions: Actions
  @ViewBuilder let logo: () -> Logo

  /// Stand-in for the address while it is on its way, drawn redacted.
  private static var urlPlaceholder: String { "kino.pub/device" }

  @State private var isCodeHovered = false
  @Environment(\.colorScheme) private var colorScheme
  @FocusState private var primaryFocused: Bool

  var body: some View {
    VStack(spacing: Metrics.blockSpacing) {
      header
      VStack(spacing: Metrics.codeBlockSpacing) {
        codeView
        status
      }
      footer
    }
    .padding(.horizontal, Metrics.horizontalPadding)
    .padding(.vertical, Metrics.verticalPadding)
    .frame(maxWidth: Metrics.contentWidth)
#if os(macOS)
    // A Mac sheet hugs its content. Filling an ideal 560 pt sheet spread the blocks apart
    // with a hand's width of empty margin above and below (Sasha, 2026-12-03).
    .fixedSize(horizontal: false, vertical: true)
#else
    .frame(maxWidth: .infinity, maxHeight: .infinity)
#endif
#if !os(tvOS)
    .overlay(alignment: .topLeading) { closeButton }
#endif
  }

  // MARK: - Header

  private var header: some View {
    VStack(spacing: Metrics.headerSpacing) {
      logo()
        .padding(.bottom, Metrics.logoBottomPadding)

      Text(verbatim: title)
        .font(Metrics.titleFont)
        .foregroundStyle(.primary)

      Text(verbatim: message)
        .font(Metrics.descriptionFont)
        .foregroundStyle(.secondary)

      // Where to type it, on every platform. Even next to an Activate button that opens
      // the page for you, the address is what tells you where you are being sent — and
      // it is the only route left when the button opens the wrong browser.
      // Its line is held from the first frame: the address comes with the code, and
      // appearing late it pushed everything under it down (Sasha, 2026-12-03).
      urlLine
        .font(Metrics.urlFont)
        .redacted(reason: state.displayURL.isEmpty ? .placeholder : [])
        .contentTransition(.opacity)
        .animation(.easeOut(duration: 0.25), value: state.displayURL)
    }
    .multilineTextAlignment(.center)
    .fixedSize(horizontal: false, vertical: true)
  }

  /// The address is a link where there is a pointer or a finger: the system accent,
  /// dimming under the pointer like Settings' «Learn More…» (Sasha, 2026-12-03). It does
  /// what Activate does — copies the code, opens the page.
  @ViewBuilder
  private var urlLine: some View {
    let text = Text(verbatim: state.displayURL.isEmpty ? Self.urlPlaceholder : state.displayURL)
#if os(tvOS)
    text.foregroundStyle(.primary)
#else
    Button(action: actions.activate) { text }
      // Never greyed: it stays blue from the first frame, and Activate itself does
      // nothing without a live code.
      .buttonStyle(.systemLink)
      .help(Text(verbatim: activateTitle))
#endif
  }

  // MARK: - Code

  /// The whole block is the copy target — there is no Copy button. Hovering lifts every
  /// tile at once (one gesture over the block, not per character), and a click copies.
  @ViewBuilder
  private var codeView: some View {
#if os(tvOS)
    codeTiles
#else
    // A run-out code is asked for again by clicking it, as well as with the button under
    // it (Sasha, 2026-12-03).
    Button(action: state.isExpired ? actions.newCode : actions.copy) {
      codeTiles
    }
    .buttonStyle(.plain)
    .disabled(state.isExpired ? state.isBusy : !state.canCopy)
    .onHover { isCodeHovered = $0 }
    .animation(.easeOut(duration: 0.15), value: isCodeHovered)
    .help(state.isExpired ? Text(verbatim: "Auth_GetNewCode".localized) : Text("Copy"))
#endif
  }

  private var tileCount: Int { max(state.code.count, placeholderTiles) }

  private var codeTiles: some View {
    HStack(spacing: Metrics.tileSpacing) {
      ForEach(0..<tileCount, id: \.self) { index in
        tile(character(at: index))
      }
    }
    .frame(maxWidth: codeWidth)
    .opacity(state.isExpired ? 0.45 : 1)
    .animation(.easeOut(duration: 0.2), value: state.isExpired)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("Auth_DeviceCode"))
    .accessibilityValue(Text(state.code.map(String.init).joined(separator: " ")))
  }

  private func tile(_ character: Character?) -> some View {
    ZStack {
      if let character {
        Text(String(character))
          // SF Mono: slashed zero, serifed I and 1, so I/1/l and O/0 read apart.
          .font(.system(size: Metrics.tileFontSize, weight: .semibold, design: .monospaced))
          .minimumScaleFactor(0.5)
          // Characters swap in place: the tile is already there at full size, so a new
          // code dissolves through blur instead of relaying the screen out.
          .transition(.blurReplace)
      }
    }
    // The code is the point of this screen — it is never dimmed. Hover lifts the tile
    // behind it, not the glyph.
    .foregroundStyle(.primary)
    // Eight Trakt characters on a phone: tiles narrow to fit, keeping their shape.
    // Ideal = full size. Without it the tile hugged its glyph (a plain-style button
    // proposes nothing) and the characters filled it edge to edge (Sasha, 2026-12-01).
    .frame(minWidth: 0, idealWidth: Metrics.tileSize.width, maxWidth: Metrics.tileSize.width,
           minHeight: 0, idealHeight: Metrics.tileSize.height, maxHeight: Metrics.tileSize.height)
    .aspectRatio(Metrics.tileSize.width / Metrics.tileSize.height, contentMode: .fit)
    // Quaternary fill, not a material: with a static backdrop a material has nothing to
    // blur and the tiles sink into the background.
    .background(tileFill, in: RoundedRectangle(cornerRadius: Metrics.tileCornerRadius,
                                               style: .continuous))
    .animation(.easeOut(duration: 0.25), value: state.code)
  }

  private var tileFill: AnyShapeStyle {
    isCodeHovered ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quaternary)
  }

  private func character(at index: Int) -> Character? {
    let code = state.code
    guard index < code.count else { return nil }
    return code[code.index(code.startIndex, offsetBy: index)]
  }

  /// Width the code block occupies at full tile size; the buttons match it.
  private var codeWidth: CGFloat {
    let count = CGFloat(tileCount)
    return max(count, 5) * Metrics.tileSize.width + (max(count, 5) - 1) * Metrics.tileSpacing
  }

  // MARK: - Expiry & status

  /// Draining ring plus the remaining time in figures, or the expired / error state.
  @ViewBuilder
  private var status: some View {
    ZStack {
      if state.isExpired {
        // Words only: the yellow badge shouted about an ordinary timeout (Sasha, 2026-12-03).
        statusLine(systemImage: nil, text: "Auth_CodeExpired".localized)
      } else if let errorMessage = state.errorMessage {
        statusLine(systemImage: "exclamationmark.triangle.fill", text: errorMessage)
      } else if let range = state.validRange {
        TimelineView(.periodic(from: range.lowerBound, by: 1)) { context in
          let total = range.upperBound.timeIntervalSince(range.lowerBound)
          let left = max(0, range.upperBound.timeIntervalSince(context.date))
          let fraction = total > 0 ? left / total : 0

          HStack(spacing: Metrics.ringSpacing) {
            ZStack {
              Circle()
                .stroke(.quaternary, lineWidth: Metrics.ringLineWidth)
              Circle()
                .trim(from: 0, to: fraction)
                // The time's own colour, not the accent: the app accent is white, and on
                // the light sheet the white ring all but vanished (Sasha, 2026-12-03).
                .stroke(.secondary,
                        style: StrokeStyle(lineWidth: Metrics.ringLineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            }
            .frame(width: Metrics.ringSize, height: Metrics.ringSize)

            // «Код действителен ещё 2:31», not a bare 2:31 (Sasha, 2026-12-03).
            Text(verbatim: String(format: "Auth_CodeValidFor %@".localized,
                                  Swift.Duration.seconds(left).formatted(.time(pattern: .minuteSecond))))
              .font(Metrics.expiryFont)
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
          .onChange(of: left <= 0) { _, ranOut in
            if ranOut { actions.ringRanOut() }
          }
          .accessibilityElement(children: .combine)
          .accessibilityLabel(Text("Auth_DeviceCode"))
          .accessibilityValue(Text(Swift.Duration.seconds(left).formatted(.time(pattern: .minuteSecond))))
        }
      } else if state.isBusy {
        ProgressView()
          .controlSize(.small)
      }
    }
    .frame(height: Metrics.ringRowHeight)
    .animation(.easeOut(duration: 0.2), value: state.isExpired)
    .animation(.easeOut(duration: 0.2), value: state.errorMessage)
  }

  private func statusLine(systemImage: String?, text: String) -> some View {
    HStack(spacing: Metrics.ringSpacing) {
      if let systemImage {
        Image(systemName: systemImage)
          .foregroundStyle(.orange)
      }
      Text(verbatim: text)
        .foregroundStyle(.secondary)
        // One line, like the timer it replaces: two would push the buttons down.
        .lineLimit(1)
        .truncationMode(.tail)
        .help(text)
    }
    .font(Metrics.expiryFont)
    .accessibilityElement(children: .combine)
  }

  // MARK: - Footer

  /// Activation or recovery, with Share right under it so the link and the code can be
  /// AirDropped or sent to the device that will open them.
  ///
  /// Mac, iPhone, iPad: the same two capsules in every state — loading, expired, failed —
  /// only the first one's words change, so nothing under the code ever moves. Expired
  /// used to drop Share and lift the whole sheet by a button (Sasha, 2026-12-03).
  @ViewBuilder
  private var footer: some View {
#if os(tvOS)
    if state.isExpired {
      primaryButton("Auth_GetNewCode".localized, action: actions.newCode)
        .disabled(state.isBusy)
    } else if state.errorMessage != nil {
      primaryButton("Try Again".localized, action: actions.retry)
        .disabled(state.isBusy)
    } else {
      Color.clear
        .frame(height: Metrics.footerHeight)
    }
#else
    buttonRow {
      primaryButton(primaryTitle, action: primaryAction)
        .disabled(primaryDisabled)
      shareButton
    }
#endif
  }

#if !os(tvOS)
  private var primaryTitle: String {
    if state.isExpired { return "Auth_GetNewCode".localized }
    if state.errorMessage != nil { return "Try Again".localized }
    return activateTitle
  }

  private var primaryAction: () -> Void {
    if state.isExpired { return actions.newCode }
    if state.errorMessage != nil { return actions.retry }
    return actions.activate
  }

  private var primaryDisabled: Bool {
    state.isExpired || state.errorMessage != nil ? state.isBusy : state.code.isEmpty
  }
#endif

#if !os(tvOS)
  /// Activate over Share, each as wide as the code: a stack, not the banner's row
  /// (Sasha, 2026-12-03 — «стек был нормальный»).
  private func buttonRow<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    VStack(spacing: Metrics.footerButtonSpacing) { content() }
      .frame(maxWidth: codeWidth)
      .animation(.easeOut(duration: 0.2), value: primaryTitle)
  }
#endif

  /// System Liquid Glass at the Home banner's size and type (`MediaActionMetrics`).
  private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(verbatim: title)
        .contentTransition(.opacity)
#if !os(tvOS)
        .font(MediaActionMetrics.labelFont)
#if !os(macOS)
        // The style paints a white label whatever the tint: on the white glass of the
        // dark appearance it has to be told to go dark.
        .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
#endif
#endif
        .frame(maxWidth: .infinity)
#if os(macOS)
        .modifier(SignInGlassCapsule(tint: colorScheme == .dark ? .white : .black))
#endif
    }
#if os(macOS)
    .buttonStyle(.plain)
#else
    .buttonStyle(.glassProminent)
    .buttonBorderShape(.capsule)
#endif
#if os(tvOS)
    .controlSize(.large)
    .frame(maxWidth: codeWidth, minHeight: Metrics.footerHeight)
#else
    // Tinted by hand: the app's accent is `.primary`, and prominent glass tinted with it
    // is a white capsule under its own white label (Sasha, 2026-12-01).
    .tint(colorScheme == .dark ? Color.white : Color.black)
#if !os(macOS)
    .controlSize(MediaActionMetrics.controlSize)
#endif
    .keyboardShortcut(.defaultAction)
    .frame(maxWidth: codeWidth)
#endif
    .focused($primaryFocused)
    .onAppear { primaryFocused = true }
  }

#if !os(tvOS)
  private var shareButton: some View {
    ShareLink(item: shareURL, subject: Text(verbatim: title), message: Text(verbatim: shareMessage)) {
      Label("Auth_Share", systemImage: "square.and.arrow.up")
        .font(MediaActionMetrics.labelFont)
        .frame(maxWidth: .infinity)
#if os(macOS)
        .modifier(SignInGlassCapsule(tint: nil))
#endif
    }
#if os(macOS)
    .buttonStyle(.plain)
#else
    .buttonStyle(.glass)
    .buttonBorderShape(.capsule)
    .controlSize(MediaActionMetrics.controlSize)
#endif
    .disabled(state.code.isEmpty || state.isExpired)
  }

  @ViewBuilder
  private var closeButton: some View {
    if let close = actions.close {
      SheetCloseButton(action: close)
        .padding(SheetCloseButton.inset)
    }
  }
#endif
}

#if os(macOS)
/// The Mac's two sign-in capsules, one recipe so they are the same height. `.glass` on a
/// Mac sheet is a solid light slab, and its extra-large size stood taller than
/// `.glassProminent` beside it (Sasha, 2026-12-03): the glass surface itself, clear for
/// Share and tinted for Activate. Also the «Подключить Кинопаб» button of
/// `KinoPubRequiredView`.
///
/// System `glassEffect` directly, not `piraticGlass`: under Increase Contrast that one
/// swaps in the player's dark substitute fill, and Share's black label vanished into it.
struct SignInGlassCapsule: ViewModifier {
  let tint: Color?
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.appearsActive) private var appearsActive

  /// An inactive window draws glass without its tint: Activate's label would be white on
  /// white (black on black in the dark). Untinted, it takes the plain label colour.
#if os(visionOS)
  /// visionOS glass takes no tint (`PiraticGlass.swift`), so the label keeps the plain colour.
  private var activeTint: Color? { nil }
  private typealias Glass = VisionGlass
#else
  private var activeTint: Color? { appearsActive ? tint : nil }
#endif

  func body(content: Content) -> some View {
    content
      .foregroundStyle(activeTint == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(labelOnTint))
      .padding(.horizontal, Metrics.capsuleHorizontalPadding)
      // One height for both, the Home banner's extra-large capsule: Share's symbol
      // cannot make its capsule taller than Activate's.
      .frame(height: Metrics.capsuleHeight)
      .contentShape(.capsule)
      .glassEffect(glass, in: .capsule)
      .opacity(isEnabled ? 1 : 0.5)
  }

  @Environment(\.colorScheme) private var colorScheme
  private var labelOnTint: Color { colorScheme == .dark ? .black : .white }

  private var glass: Glass {
    var glass = Glass.regular.interactive()
    if let activeTint { glass = glass.tint(activeTint) }
    return glass
  }
}
#endif

enum DeviceCodePasteboard {
  /// The pasteboard, wherever there is one worth writing to.
  static func copy(_ code: String) {
#if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(code, forType: .string)
#elseif canImport(UIKit) && !os(tvOS)
    UIPasteboard.general.string = code
#endif
  }
}

/// The service's mark at the size the sign-in screen draws it.
struct DeviceCodeSignInLogo: View {
  let image: Image
  @ScaledMetric(relativeTo: .largeTitle) private var side: CGFloat = DeviceCodeSignInLogo.baseSide

#if os(tvOS)
  static let baseSide: CGFloat = 120
#else
  static let baseSide: CGFloat = 64
#endif

  var body: some View {
    image
      .resizable()
      .scaledToFit()
      .frame(width: side, height: side)
      .accessibilityHidden(true)
  }
}

private enum Metrics {
#if os(tvOS)
  static let blockSpacing: CGFloat = 44
  static let headerSpacing: CGFloat = 14
  static let logoBottomPadding: CGFloat = 6
  static let codeBlockSpacing: CGFloat = 20
  static let horizontalPadding: CGFloat = 90
  static let verticalPadding: CGFloat = 40
  static let contentWidth: CGFloat = 900
  static let titleFont: Font = .title2.weight(.semibold)
  static let descriptionFont: Font = .caption
  static let urlFont: Font = .body.weight(.semibold)
  static let tileSpacing: CGFloat = 16
  static let tileSize = CGSize(width: 92, height: 120)
  static let tileCornerRadius: CGFloat = 18
  static let tileFontSize: CGFloat = 60
  static let footerHeight: CGFloat = 60
  static let footerButtonSpacing: CGFloat = 14
  static let ringSize: CGFloat = 22
  static let ringLineWidth: CGFloat = 3
  static let ringSpacing: CGFloat = 10
  static let ringRowHeight: CGFloat = 30
  static let expiryFont: Font = .caption
#else
  // Compact inside, roomy at the edges: the gaps between blocks stay tight, the margin
  // from the sheet's edge to the content is what needed air (Sasha, 2026-12-03).
  static let blockSpacing: CGFloat = 20
  static let headerSpacing: CGFloat = 6
  static let logoBottomPadding: CGFloat = 2
  static let codeBlockSpacing: CGFloat = 10
  static let horizontalPadding: CGFloat = 36
  static let verticalPadding: CGFloat = 48
  static let contentWidth: CGFloat = 480
  static let titleFont: Font = .title.weight(.bold)
  static let descriptionFont: Font = .body
  static let urlFont: Font = .body.weight(.medium)
  static let tileSpacing: CGFloat = 8
  static let tileSize = CGSize(width: 48, height: 64)
  static let tileCornerRadius: CGFloat = 10
  static let tileFontSize: CGFloat = 32
  static let footerHeight: CGFloat = 44
  static let capsuleHorizontalPadding: CGFloat = 16
  /// The Mac Home banner's extra-large Play, measured: 36 pt.
  static let capsuleHeight: CGFloat = 36
  // Two large capsules need a clear gap between them, not a hairline (Sasha, 2026-12-01).
  static let footerButtonSpacing: CGFloat = 12
  // Small beside the caption it explains (Sasha, 2026-12-03).
  static let ringSize: CGFloat = 10
  static let ringLineWidth: CGFloat = 1.5
  static let ringSpacing: CGFloat = 5
  static let ringRowHeight: CGFloat = 18
  static let expiryFont: Font = .caption
#endif
}
