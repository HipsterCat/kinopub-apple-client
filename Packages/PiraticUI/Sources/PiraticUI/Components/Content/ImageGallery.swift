//
//  ImageGallery.swift
//  PiraticUI
//
//  A title's or an episode's pictures one at a time, over everything (Sasha, 2026-11-30):
//  swiped like Photos with the picture following the finger, pinch and double tap to
//  zoom, a strip of previews and a page count, title and source on top, a tap hides the
//  chrome. On iPhone and iPad it zooms out of the tapped thumbnail and back into the one
//  it ends on, and a swipe down closes it (`navigationTransition(.zoom)`); on the Mac it
//  is a big sheet paged with the trackpad or the arrow keys.
//
//  The iPhone and iPad pager is LazyPager by Brian Floersch
//  (https://github.com/gh123man/SwiftUI-LazyPager, MIT): a `UIScrollView` pager of
//  zooming `UIScrollView`s, the part SwiftUI still has no API for.
//

#if !os(tvOS)
import SwiftUI
#if os(iOS)  // LazyPager does not compile for visionOS (`UIScreen`); it pages with the ScrollView below.
import LazyPager
#endif

/// One picture: `url` is shown, `previewURL` (the thumbnail the row already loaded)
/// stands in while it loads.
public struct GalleryImage: Identifiable, Hashable, Sendable {
  public let url: URL
  public let previewURL: URL?
  public var id: URL { url }

  public init(url: URL, previewURL: URL? = nil) {
    self.url = url
    self.previewURL = previewURL
  }
}

public extension View {
  /// Opens `images` at `index` over everything. `index` follows the pages, so the row
  /// that opened it can keep the current thumbnail in view and the cover zooms back
  /// into it. Mark each thumbnail with `imageGallerySource(index:in:)`.
  func imageGallery(isPresented: Binding<Bool>,
                    images: [GalleryImage],
                    index: Binding<Int>,
                    title: String?,
                    subtitle: String?,
                    transition namespace: Namespace.ID) -> some View {
#if os(iOS) || os(visionOS)
    fullScreenCover(isPresented: isPresented) {
      ImageGalleryViewer(images: images, index: index, title: title, subtitle: subtitle)
        .navigationTransition(.zoom(sourceID: index.wrappedValue, in: namespace))
    }
#else
    sheet(isPresented: isPresented) {
      ImageGalleryViewer(images: images, index: index, title: title, subtitle: subtitle)
        .frame(idealWidth: ImageGalleryViewer.macSize.width,
               idealHeight: ImageGalleryViewer.macSize.height)
    }
#endif
  }

  /// The thumbnail the gallery zooms out of and back into (iPhone and iPad).
  func imageGallerySource(index: Int, in namespace: Namespace.ID) -> some View {
#if os(iOS) || os(visionOS)
    matchedTransitionSource(id: index, in: namespace)
#else
    self
#endif
  }
}

public struct ImageGalleryViewer: View {
  let images: [GalleryImage]
  @Binding var index: Int
  let title: String?
  let subtitle: String?

  @State private var chromeHidden = false
  /// Zoomed into the picture: a drag down pans it instead of closing the gallery.
  @State private var zoomed = false
  /// The preview shown square in the strip: the current picture once paging and
  /// scrubbing have stopped, none while they go on (Photos).
  @State private var settled: Int?
  /// The strip is being dragged: its middle preview picks the picture.
  @State private var scrubbing = false
  @State private var stripPosition = ScrollPosition(idType: Int.self)
  @State private var stripWidth: CGFloat = 0
  @Environment(\.dismiss) private var dismiss
  /// The previews follow the text size, like the bar above them.
  @ScaledMetric(relativeTo: .body) private var thumbnailHeight: CGFloat = 30

  public init(images: [GalleryImage], index: Binding<Int>, title: String?, subtitle: String?) {
    self.images = images
    self._index = index
    self.title = title
    self.subtitle = subtitle
  }

#if os(macOS)
  /// Most of the screen: the pictures are bigger than any Mac window shows them.
  static var macSize: CGSize {
    let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
    return CGSize(width: screen.width * 0.85, height: screen.height * 0.85)
  }
#endif

  public var body: some View {
#if os(iOS) || os(visionOS)
    NavigationStack {
      pager
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title ?? "")
#if !os(visionOS)
        // visionOS has no navigation subtitle.
        .navigationSubtitle(subtitleLine)
#endif
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarTrailing) {
            Button(role: .close) { dismiss() }
          }
        }
        .toolbarVisibility(chromeHidden ? .hidden : .visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom) { strip }
    }
    .statusBarHidden(chromeHidden)
    .persistentSystemOverlays(chromeHidden ? .hidden : .automatic)
    .environment(\.colorScheme, .dark)
    // The zoom transition's swipe down won over the zoomed picture's own pan (seen on
    // the iOS 27.3 simulator, 2026-11-30): off while zoomed in.
    .interactiveDismissDisabled(zoomed)
#if os(iOS)
    .background { DismissPanGate(enabled: !zoomed) }
#endif
#else
    VStack(spacing: 0) {
      header
      pager
      strip
    }
    .background(Color.black)
    .environment(\.colorScheme, .dark)
    .focusable()
    .focusEffectDisabled()
    .onKeyPress(.leftArrow) { step(-1); return .handled }
    .onKeyPress(.rightArrow) { step(1); return .handled }
#endif
  }

  /// «TMDB · 3 / 12»: the source, then where you are.
  private var subtitleLine: String {
    let count = images.count > 1 ? "\(index + 1) / \(images.count)" : nil
    return [subtitle, count].compactMap { $0 }.joined(separator: " · ")
  }

  // MARK: Pager

#if os(iOS)
  private var pager: some View {
    LazyPager(data: images, page: $index) { image in
      page(image)
        // The picture sits in the middle of the whole screen, under the bars like in
        // Photos, so hiding them does not move it.
        .ignoresSafeArea()
    }
    .zoomable(min: 1, max: 5)
    .onZoom { _, scale in
      let now = scale > 1.01
      if now != zoomed { zoomed = now }
    }
    .onTap {
      withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
    }
    .pageSpacing(16)
    .background { PagerInsetKeeper() }
    .ignoresSafeArea()
  }
#else
  @State private var scrolled: Int?

  private var pager: some View {
    ScrollView(.horizontal) {
      LazyHStack(spacing: 0) {
        ForEach(images.indices, id: \.self) { position in
          page(images[position])
            .containerRelativeFrame([.horizontal, .vertical])
            .id(position)
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.paging)
    .scrollIndicators(.never)
    .scrollPosition(id: $scrolled)
    .onAppear { scrolled = index }
    .onChange(of: scrolled) { _, now in
      if let now, now != index { index = now }
    }
    .onChange(of: index) { _, now in
      if scrolled != now { withAnimation(.easeOut(duration: 0.25)) { scrolled = now } }
    }
  }

  private var header: some View {
    ZStack {
      VStack(spacing: 2) {
        if let title {
          Text(verbatim: title).font(.headline)
        }
        if !subtitleLine.isEmpty {
          Text(verbatim: subtitleLine).font(.subheadline).foregroundStyle(.secondary)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, 48)
      HStack {
        Spacer()
        Button(role: .close) { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
    }
    .padding()
  }

  private func step(_ offset: Int) {
    index = min(max(index + offset, 0), images.count - 1)
  }
#endif

  private func page(_ image: GalleryImage) -> some View {
    CachedRemoteImage(url: image.url, contentMode: .fit) {
      // The row's thumbnail, sharp enough to look at while the big one loads.
      CachedRemoteImage(url: image.previewURL, contentMode: .fit)
        .overlay { ProgressView() }
    } failure: {
      Image(systemName: "photo.badge.exclamationmark")
        .font(.largeTitle)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: Previews

  /// Photos' strip: narrow upright previews cropped from each picture, the current
  /// one square with a gap on either side. Dragging it scrubs through the pictures;
  /// the square only grows once the pictures stop moving, so paging or scrubbing
  /// never makes the strip jump under the finger. A tap goes to a picture.
  @ViewBuilder
  private var strip: some View {
    if images.count > 1 {
      ScrollView(.horizontal) {
        LazyHStack(spacing: Self.previewSpacing) {
          ForEach(images.indices, id: \.self) { position in
            thumbnail(position)
          }
        }
        .scrollTargetLayout()
      }
      .scrollIndicators(.never)
      .scrollClipDisabled()
      // Any preview can sit in the middle, the first and the last too.
      .contentMargins(.horizontal, max(0, (stripWidth - narrowWidth) / 2), for: .scrollContent)
      .scrollPosition($stripPosition, anchor: .center)
      .frame(height: thumbnailHeight)
      .onGeometryChange(for: CGFloat.self, of: \.size.width) { stripWidth = $0 }
      .padding(.vertical, 8)
      .onScrollPhaseChange { _, phase in
        if phase == .interacting, !scrubbing {
          scrubbing = true
          withAnimation(Self.stripAnimation) { settled = nil }
        } else if phase == .idle, scrubbing {
          scrubbing = false
          // An animation started inside the scroll view's own phase change was
          // dropped, so the square popped in: grow it on the next turn instead.
          Task { @MainActor in
            if !scrubbing { settle() }
          }
        }
      }
      .onChange(of: stripPosition.viewID(type: Int.self)) { _, middle in
        if scrubbing, let middle, middle != index { index = middle }
      }
      .onAppear {
        settled = index
        stripPosition.scrollTo(id: index, anchor: .center)
      }
      .onChange(of: index) { _, now in
        guard !scrubbing else { return }
        // Paged: the square folds while the pictures move and the strip follows.
        withAnimation(Self.stripAnimation) {
          settled = nil
          stripPosition.scrollTo(id: now, anchor: .center)
        }
      }
      .task(id: index) {
        // Grows back once paging has stopped for a moment.
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled, !scrubbing, settled != index else { return }
        settle()
      }
      .opacity(chromeHidden ? 0 : 1)
      .allowsHitTesting(!chromeHidden)
    }
  }

  private static let previewSpacing: CGFloat = 3
  private static let stripAnimation = Animation.smooth(duration: 0.3)

  /// Upright like Photos' previews.
  private var narrowWidth: CGFloat { (thumbnailHeight * 2 / 3).rounded() }

  private func settle() {
    withAnimation(Self.stripAnimation) {
      settled = index
      stripPosition.scrollTo(id: index, anchor: .center)
    }
  }

  private func thumbnail(_ position: Int) -> some View {
    let square = position == settled
    let image = images[position]
    return Button {
      guard position != index else { return }
      index = position
    } label: {
      CachedRemoteImage(url: image.previewURL ?? image.url,
                        size: CGSize(width: thumbnailHeight, height: thumbnailHeight),
                        contentMode: .fill)
        .frame(width: square ? thumbnailHeight : narrowWidth, height: thumbnailHeight)
        .background(Color(white: 0.15))
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .padding(.horizontal, square ? 10 : 0)
    }
    .buttonStyle(.plain)
    .id(position)
    .accessibilityLabel(Text(verbatim: "\(position + 1) / \(images.count)"))
    .accessibilityAddTraits(position == index ? .isSelected : [])
  }
}
#if os(iOS)
/// Keeps LazyPager's pages where they belong when the bars hide or come back.
/// LazyPager cancels its safe area with a content inset that it only recomputes on a
/// page change or a size change, so hiding the bars left the picture 86 pt up on the
/// iPad and showing them left it as far down (iOS 27.3 simulator, 2026-12-02). This
/// view lies under the pager with the same frame, so it hears the same safe-area
/// change, and redoes LazyPager's own inset arithmetic at that moment, inside the
/// bars' animation.
private struct PagerInsetKeeper: UIViewRepresentable {
  func makeUIView(context: Context) -> Probe { Probe() }
  func updateUIView(_ view: Probe, context: Context) {}

  final class Probe: UIView {
    private weak var pager: UIScrollView?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func safeAreaInsetsDidChange() {
      super.safeAreaInsetsDidChange()
      refit()
      // The pager hears the change in the same pass, maybe after this view.
      DispatchQueue.main.async { [weak self] in self?.refit() }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { DispatchQueue.main.async { [weak self] in self?.refit() } }
    }

    private func refit() {
      guard let pager = pager ?? findPager() else { return }
      self.pager = pager
      let safe = pager.safeAreaInsets
      let inset = UIEdgeInsets(top: -safe.top, left: -safe.left,
                               bottom: -safe.bottom, right: -safe.right)
      guard pager.contentInset != inset else { return }
      pager.contentInset = inset
      // A sideways pager rests at the top of its content.
      if !pager.isTracking, !pager.isDecelerating {
        pager.contentOffset.y = -pager.adjustedContentInset.top
      }
    }

    /// LazyPager's scroll view: the view of its `ViewDataProvider` controller, found
    /// near this probe.
    private func findPager() -> UIScrollView? {
      var ancestor = superview
      for _ in 0..<6 {
        guard let root = ancestor else { return nil }
        var queue: [UIView] = [root]
        while !queue.isEmpty {
          let view = queue.removeFirst()
          if let scroll = view as? UIScrollView,
             let owner = scroll.next as? UIViewController,
             String(describing: type(of: owner)).hasPrefix("ViewDataProvider") {
            return scroll
          }
          queue.append(contentsOf: view.subviews)
        }
        ancestor = root.superview
      }
      return nil
    }
  }
}

/// Turns the presentation's own pan (the zoom transition's swipe down) off and on: the
/// pan recognizers on the views above the gallery, not any scroll view's.
/// `interactiveDismissDisabled` is the public switch; this covers a system that ignores
/// it for a zoom cover.
private struct DismissPanGate: UIViewRepresentable {
  let enabled: Bool

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    return view
  }

  func updateUIView(_ view: UIView, context: Context) {
    var ancestor = view.superview
    while let current = ancestor {
      if !(current is UIScrollView) {
        for recognizer in current.gestureRecognizers ?? [] where recognizer is UIPanGestureRecognizer {
          recognizer.isEnabled = enabled
        }
      }
      ancestor = current.superview
    }
  }
}
#endif

#endif
