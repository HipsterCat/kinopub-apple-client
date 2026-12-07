#if os(macOS)
import AppKit
import SwiftUI

/// Draws its controls as a window toolbar draws them, for a bar that is not a window toolbar
/// (the info popup's «Сериал | Сезон | Серия» switch, which rides in a page-hosted panel).
///
/// On macOS 26 a segmented control in a toolbar item has no track and no dividers, and its
/// selected segment is a quiet grey pill, whatever the tint. Outside a toolbar it draws
/// the content-area control: a grey track with the selected segment filled with the tint
/// (black under our monochrome `.tint(.primary)`, the accent without it). No public API
/// asks for the toolbar look, and every segment style, `borderShape`, `toolbarAppearance`,
/// tint and `GlassEffectContainer` keeps the track (probed 2026-12-07).
///
/// AppKit derives the look from the view's semantic context, which a toolbar item sets
/// to 4 for everything inside it (`-[NSView computed_effectiveSemanticContext]`; 1 in a
/// window's content). This host answers 4 for its own subtree — private, isolated, and a
/// personal build (AGENTS.md › Distribution). Should AppKit stop asking, the content
/// falls back to the plain content-area control.
///
/// The content is hosted in its own `NSHostingView`, so the semantic context reaches its
/// AppKit controls: SwiftUI environment does not cross that boundary — set what the
/// content needs (control size, tint) inside `content`.
public struct ToolbarControlContext<Content: View>: NSViewRepresentable {
  private let content: Content

  public init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  public func makeNSView(context: Context) -> ToolbarSemanticContextView<Content> {
    ToolbarSemanticContextView(rootView: content)
  }

  public func updateNSView(_ view: ToolbarSemanticContextView<Content>, context: Context) {
    view.hosting.rootView = content
  }

  public func sizeThatFits(_ proposal: ProposedViewSize,
                           nsView view: ToolbarSemanticContextView<Content>,
                           context: Context) -> CGSize? {
    view.hosting.fittingSize
  }
}

public final class ToolbarSemanticContextView<Content: View>: NSView {
  let hosting: NSHostingView<Content>

  init(rootView: Content) {
    hosting = NSHostingView(rootView: rootView)
    super.init(frame: .zero)
    hosting.translatesAutoresizingMaskIntoConstraints = false
    addSubview(hosting)
    NSLayoutConstraint.activate([
      hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
      hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
      hosting.topAnchor.constraint(equalTo: topAnchor),
      hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// A toolbar item's semantic context (see `ToolbarControlContext`).
  @objc func computed_effectiveSemanticContext() -> Int { 4 }
}
#endif
