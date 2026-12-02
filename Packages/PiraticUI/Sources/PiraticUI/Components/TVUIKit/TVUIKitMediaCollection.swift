#if os(tvOS)
//
//  TVUIKitMediaCollection.swift
//  PiraticUI
//
//  One UICollectionView for both Home shelves (horizontal) and catalog grids
//  Poster grids use `TVUIKitPosterCell`; landscape grids use the **same** system
//  `TVUIKitMediaItemCell` the wide rails use. There is one wide tile in this app, not a
//  rail version and a grid version — the grid used to draw the title and "S1, E4" over
//  the artwork with hand-placed labels, which is exactly the divergence the component
//  catalogue exists to prevent.
//

import SwiftUI
import UIKit
import PiraticMetadata

public enum TVUIKitCollectionAxis {
  case horizontal
  case vertical
}

public struct TVUIKitMediaCollection: UIViewControllerRepresentable {
  public let cards: [MediaCard]
  public let axis: TVUIKitCollectionAxis
  public let containerWidth: CGFloat
  /// The container's own horizontal safe-area inset, when it measured one — see
  /// `ShelfMetrics.posters(width:typeSize:safeArea:)`. Passing the same value the
  /// caller used for its section header keeps the header and the tiles on one margin.
  public let safeArea: CGFloat
  /// Leading content column. `nil` uses `ShelfMetrics` inset. Shelves pass the
  /// 80-from-screen value so a host already in the safe area is not double-cut.
  public let leadingInset: CGFloat?
  public let typeSize: DynamicTypeSize
  public let onSelect: (MediaCard) -> Void
  public let onNearEnd: ((MediaCard) -> Void)?
  public let contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  /// DEBUG `-PIRATICFocusFirstPoster`: only Hot Movies should claim first cell.
  public let prefersInitialFocus: Bool
  @Environment(\.titleImageRoute) private var titleImageRoute

  public init(cards: [MediaCard],
              axis: TVUIKitCollectionAxis,
              containerWidth: CGFloat,
              safeArea: CGFloat = 0,
              leadingInset: CGFloat? = nil,
              typeSize: DynamicTypeSize = .large,
              onSelect: @escaping (MediaCard) -> Void,
              onNearEnd: ((MediaCard) -> Void)? = nil,
              contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])? = nil,
              prefersInitialFocus: Bool = false) {
    self.cards = cards
    self.axis = axis
    self.containerWidth = containerWidth
    self.safeArea = safeArea
    self.leadingInset = leadingInset
    self.typeSize = typeSize
    self.onSelect = onSelect
    self.onNearEnd = onNearEnd
    self.contextMenuProvider = contextMenuProvider
    self.prefersInitialFocus = prefersInitialFocus
  }

  public func makeUIViewController(context: Context) -> TVUIKitMediaCollectionController {
    let vc = TVUIKitMediaCollectionController()
    vc.apply(cards: cards,
             axis: axis,
             containerWidth: containerWidth,
             safeArea: safeArea,
             leadingInset: leadingInset,
             typeSize: typeSize,
             onSelect: onSelect,
             onNearEnd: onNearEnd,
             contextMenuProvider: contextMenuProvider,
             prefersInitialFocus: prefersInitialFocus,
             titleImageRoute: titleImageRoute)
    return vc
  }

  public func updateUIViewController(_ vc: TVUIKitMediaCollectionController, context: Context) {
    vc.apply(cards: cards,
             axis: axis,
             containerWidth: containerWidth,
             safeArea: safeArea,
             leadingInset: leadingInset,
             typeSize: typeSize,
             onSelect: onSelect,
             onNearEnd: onNearEnd,
             contextMenuProvider: contextMenuProvider,
             prefersInitialFocus: prefersInitialFocus,
             titleImageRoute: titleImageRoute)
  }
}

@MainActor
public final class TVUIKitMediaCollectionController: UIViewController {
  private var cards: [MediaCard] = []
  private var axis: TVUIKitCollectionAxis = .horizontal
  private var containerWidth: CGFloat = 1920
  private var typeSize: DynamicTypeSize = .large
  private var isLandscape = false
  private var tileSize: CGSize = .zero
  private var itemSize: CGSize = .zero
  private var gutter: CGFloat = 40
  private var inset: CGFloat = 40
  private var installedAxis: TVUIKitCollectionAxis?

  private var onSelect: ((MediaCard) -> Void)?
  private var coverObserver: NSObjectProtocol?
  private var titleArtworkObserver: NSObjectProtocol?
  private var onNearEnd: ((MediaCard) -> Void)?
  private var contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  private var titleImageRoute = TitleImageRoute(baseURL: nil)
  private var prefersInitialFocus = false
  /// DEBUG: first poster is actually focused (not merely requested).
  private var didClaimInitialFocus = false
  /// DEBUG: retry `requestFocusUpdate` until the cell is focused or we give up.
  private var initialFocusClaimTask: Task<Void, Never>?
  private var initialFocusClaimExhausted = false

  private lazy var collectionView: UICollectionView = {
    let view = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    view.backgroundColor = .clear
    view.showsHorizontalScrollIndicator = false
    view.showsVerticalScrollIndicator = false
    view.remembersLastFocusedIndexPath = !DebugLaunch.focusFirstPoster
    view.clipsToBounds = false
    // Horizontal 80 pt is the leading content column, not a reason to ignore
    // the safe area. Automatic adjustment would double-cut that column.
    view.contentInsetAdjustmentBehavior = .never
    view.dataSource = self
    view.delegate = self
    view.prefetchDataSource = self
    view.register(TVUIKitPosterCell.self, forCellWithReuseIdentifier: TVUIKitPosterCell.reuseID)
    view.register(
      TVUIKitMediaItemCell.self,
      forCellWithReuseIdentifier: TVUIKitMediaItemCell.reuseID
    )
    return view
  }()

  /// Reported once per layout pass so the "edge cells are clipped / the next card only
  /// loads on focus" question has measurements behind it rather than screenshots.
  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    FocusLog.railGeometry(collectionView, section: sectionName)
    startInitialFocusClaimIfNeeded()
  }

  public override func viewDidLoad() {
    super.viewDidLoad()
    coverObserver = NotificationCenter.default.addObserver(
      forName: CoverArtworkPreferences.didChange, object: nil, queue: .main
    ) { [weak self] _ in
      self?.reloadVisibleCovers()
    }
    titleArtworkObserver = NotificationCenter.default.addObserver(
      forName: CoverArtwork.didRefreshTitle, object: nil, queue: .main
    ) { [weak self] notice in
      if let id = notice.object as? Int { self?.reloadVisibleCovers(titleID: id) }
    }
    view.backgroundColor = .clear
    view.clipsToBounds = false
    view.insetsLayoutMarginsFromSafeArea = false
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(collectionView)
    NSLayoutConstraint.activate([
      collectionView.topAnchor.constraint(equalTo: view.topAnchor),
      collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
    ])
  }

  deinit {
    MainActor.assumeIsolated {
      if let coverObserver {
        NotificationCenter.default.removeObserver(coverObserver)
      }
      if let titleArtworkObserver {
        NotificationCenter.default.removeObserver(titleArtworkObserver)
      }
    }
  }

  /// A language change refreshes visible posters. An edit refreshes visible
  /// representations of that title, including a wide cover.
  private func reloadVisibleCovers(titleID: Int? = nil) {
    guard isViewLoaded, titleID != nil || !isLandscape else { return }
    for path in collectionView.indexPathsForVisibleItems {
      guard cards.indices.contains(path.item) else { continue }
      let card = cards[path.item]
      if let titleID, card.itemID != titleID { continue }
      let visibleCell = collectionView.cellForItem(at: path)
      if let cell = visibleCell as? TVUIKitMediaItemCell {
        cell.configure(TVUIKitMediaItem(card: card).focusingStill(of: card, images: titleImageRoute))
        continue
      }
      guard let cell = visibleCell as? TVUIKitPosterCell else { continue }
      let layoutWidth = collectionView.layoutAttributesForItem(at: path)?.size.width ?? cell.bounds.width
      let width = layoutWidth > 1 ? layoutWidth : max(tileSize.width, ShelfMetrics.tvCardWidth)
      let size = CGSize(width: width, height: width / CardAspect.poster.ratio)
      cell.configure(card: card, size: size)
    }
  }

  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    startInitialFocusClaimIfNeeded()
  }

  public override func didUpdateFocus(
    in context: UIFocusUpdateContext,
    with coordinator: UIFocusAnimationCoordinator
  ) {
    super.didUpdateFocus(in: context, with: coordinator)
    if prefersInitialFocus, firstPosterContains(context.nextFocusedView) {
      didClaimInitialFocus = true
    }
  }

  func apply(cards: [MediaCard],
             axis: TVUIKitCollectionAxis,
             containerWidth: CGFloat,
             safeArea: CGFloat,
             leadingInset: CGFloat?,
             typeSize: DynamicTypeSize,
             onSelect: @escaping (MediaCard) -> Void,
             onNearEnd: ((MediaCard) -> Void)?,
             contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?,
             prefersInitialFocus: Bool = false,
             titleImageRoute: TitleImageRoute = TitleImageRoute(baseURL: nil)) {
    self.titleImageRoute = titleImageRoute
    let width = max(containerWidth, 1)
    let landscape = cards.first?.isLandscape == true
    let metrics = TVUIKitPosterMetrics.shelfMetrics(
      isLandscape: landscape,
      containerWidth: width,
      typeSize: typeSize,
      safeArea: safeArea
    )
    let resolvedInset = leadingInset ?? metrics.inset
    let tile = landscape
      ? TVUIKitPosterMetrics.landscapeSize(containerWidth: width, typeSize: typeSize, safeArea: safeArea)
      : TVUIKitPosterMetrics.posterSize(
        containerWidth: width,
        typeSize: typeSize,
        safeArea: safeArea,
        leadingInset: resolvedInset
      )
    let item = TVUIKitPosterMetrics.itemSize(
      isLandscape: landscape,
      containerWidth: width,
      typeSize: typeSize,
      safeArea: safeArea,
      leadingInset: resolvedInset
    )

    let cardsChanged = self.cards.map(\.id) != cards.map(\.id)
      || self.cards.map(\.progress) != cards.map(\.progress)
      || self.cards.map(\.isWatched) != cards.map(\.isWatched)
    let layoutChanged = abs(self.containerWidth - width) > 0.5
      || self.axis != axis
      || isLandscape != landscape
      || abs(self.inset - resolvedInset) > 0.5
      || abs(self.gutter - metrics.gutter) > 0.5
      || abs(itemSize.width - item.width) > 0.5
      || abs(itemSize.height - item.height) > 0.5

    self.cards = cards
    self.axis = axis
    self.containerWidth = width
    self.typeSize = typeSize
    self.isLandscape = landscape
    self.tileSize = tile
    self.itemSize = item
    self.gutter = metrics.gutter
    self.inset = resolvedInset
    self.onSelect = onSelect
    self.onNearEnd = onNearEnd
    self.contextMenuProvider = contextMenuProvider
    if self.prefersInitialFocus != prefersInitialFocus {
      didClaimInitialFocus = false
      initialFocusClaimExhausted = false
      initialFocusClaimTask?.cancel()
      initialFocusClaimTask = nil
    }
    self.prefersInitialFocus = prefersInitialFocus
    if !prefersInitialFocus {
      didClaimInitialFocus = false
      initialFocusClaimExhausted = false
      initialFocusClaimTask?.cancel()
      initialFocusClaimTask = nil
    }

    if installedAxis != axis {
      collectionView.setCollectionViewLayout(makeLayout(), animated: false)
      installedAxis = axis
    } else if axis == .vertical, let flow = collectionView.collectionViewLayout as? UICollectionViewFlowLayout {
      applyVerticalFlowMetrics(to: flow)
    } else if layoutChanged {
      collectionView.collectionViewLayout.invalidateLayout()
    }

    collectionView.alwaysBounceHorizontal = axis == .horizontal
    collectionView.alwaysBounceVertical = axis == .vertical
    // Names this rail in the focus trace — otherwise every collection logs as the
    // bare class name and the rails are indistinguishable.
    collectionView.accessibilityIdentifier = sectionName

    if cardsChanged || layoutChanged {
      collectionView.reloadData()
      if prefersInitialFocus {
        didClaimInitialFocus = false
        initialFocusClaimExhausted = false
        initialFocusClaimTask?.cancel()
        initialFocusClaimTask = nil
      }
    }
    if DebugLaunch.focusFirstPoster {
      collectionView.remembersLastFocusedIndexPath = false
    }
    startInitialFocusClaimIfNeeded()
  }

  /// Horizontal shelves: compositional, 260-wide groups, item fills the group.
  /// Vertical grids (Library): FlowLayout + pinned 260 — filling 6 columns in a
  /// sidebar pane is what wrecked those posters.
  private func makeLayout() -> UICollectionViewLayout {
    if axis == .vertical {
      return makeVerticalFlowLayout()
    }
    let config = UICollectionViewCompositionalLayoutConfiguration()
    config.scrollDirection = .horizontal
    return UICollectionViewCompositionalLayout(
      sectionProvider: { [weak self] _, environment in
        self?.makeHorizontalSection(in: environment) ?? Self.fallbackSection
      },
      configuration: config
    )
  }

  private func makeVerticalFlowLayout() -> UICollectionViewFlowLayout {
    let layout = UICollectionViewFlowLayout()
    layout.scrollDirection = .vertical
    applyVerticalFlowMetrics(to: layout)
    return layout
  }

  private func applyVerticalFlowMetrics(to layout: UICollectionViewFlowLayout) {
    let width = max(containerWidth, 1)
    let metrics = TVUIKitPosterMetrics.shelfMetrics(
      isLandscape: isLandscape,
      containerWidth: width,
      typeSize: typeSize
    )
    layout.minimumLineSpacing = gutter
    layout.minimumInteritemSpacing = gutter
    let focusRoom = TVUIKitPosterMetrics.sectionFocusPadding(
      isLandscape: isLandscape,
      containerWidth: width,
      typeSize: typeSize
    )
    let leading = metrics.gridInset(in: width)
    layout.sectionInset = UIEdgeInsets(
      top: focusRoom,
      left: leading,
      bottom: focusRoom,
      right: leading
    )
    layout.itemSize = itemSize
  }

  private func makeHorizontalSection(in environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
    let envWidth = environment.container.contentSize.width
    let width = envWidth > 8 ? envWidth : max(containerWidth, 1)
    if isLandscape {
      return makeHorizontalLandscapeSection(collectionWidth: width)
    }
    return TVUIKitPosterMetrics.makeHorizontalPosterSection(
      collectionWidth: width,
      leadingInset: inset,
      trailingInset: 0,
      topInset: 0,
      orthogonal: false
    )
  }

  private func makeHorizontalLandscapeSection(collectionWidth: CGFloat) -> NSCollectionLayoutSection {
    let tile = TVUIKitPosterMetrics.landscapeSize(
      containerWidth: collectionWidth,
      typeSize: typeSize
    )
    let focusRoom = TVUIKitPosterMetrics.focusGrowthPadding(tileHeight: tile.height)
    let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(
      widthDimension: .fractionalWidth(1),
      heightDimension: .fractionalHeight(1)
    ))
    let group = NSCollectionLayoutGroup.horizontal(
      layoutSize: NSCollectionLayoutSize(
        widthDimension: .absolute(tile.width),
        heightDimension: .absolute(tile.height)
      ),
      subitems: [item]
    )
    let section = NSCollectionLayoutSection(group: group)
    section.interGroupSpacing = gutter
    section.contentInsets = NSDirectionalEdgeInsets(
      top: focusRoom,
      leading: inset,
      bottom: focusRoom,
      trailing: 0
    )
    return section
  }

  private static var fallbackSection: NSCollectionLayoutSection {
    let size = NSCollectionLayoutSize(
      widthDimension: .absolute(1),
      heightDimension: .absolute(1)
    )
    let item = NSCollectionLayoutItem(layoutSize: size)
    return NSCollectionLayoutSection(
      group: .horizontal(layoutSize: size, subitems: [item])
    )
  }

  /// DEBUG `-PIRATICFocusFirstPoster`: this poster rail, first cell — not CW.
  public override var preferredFocusEnvironments: [UIFocusEnvironment] {
    guard prefersInitialFocus,
          collectionView.numberOfItems(inSection: 0) > 0 else {
      return super.preferredFocusEnvironments
    }
    let path = IndexPath(item: 0, section: 0)
    if let cell = collectionView.cellForItem(at: path) { return [cell] }
    return [collectionView]
  }

  /// Move focus onto the first poster. Local verify at `f59f31b` failed:
  /// this does **not** steal focus from the SwiftUI Watch Now tab pill.
  /// Hig evidence is `WatchNowHigShotsUITests` + `XCUIRemote.press(.down)`.
  /// Kept as a best-effort DEBUG helper only.
  private func startInitialFocusClaimIfNeeded() {
    guard prefersInitialFocus, !didClaimInitialFocus, !initialFocusClaimExhausted else { return }
    guard initialFocusClaimTask == nil else { return }
    initialFocusClaimTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { self.initialFocusClaimTask = nil }
      for _ in 0..<80 {
        if Task.isCancelled { return }
        if self.didClaimInitialFocus { return }
        if self.tryClaimInitialFocus() { return }
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
      self.initialFocusClaimExhausted = true
    }
  }

  @discardableResult
  private func tryClaimInitialFocus() -> Bool {
    guard prefersInitialFocus, !didClaimInitialFocus else { return true }
    guard let window = collectionView.window else { return false }
    guard collectionView.numberOfItems(inSection: 0) > 0 else { return false }
    collectionView.layoutIfNeeded()
    let cell = collectionView.cellForItem(at: IndexPath(item: 0, section: 0))
    if firstPosterIsFocused() {
      didClaimInitialFocus = true
      return true
    }
    guard let system = UIFocusSystem.focusSystem(for: view)
            ?? UIFocusSystem.focusSystem(for: window) else { return false }
    // Prefer this VC: `preferredFocusEnvironments` already points at cell 0.
    // Requesting only the cell fails when it is not yet in the focus graph
    // (off-screen rail, SwiftUI update). The VC *is* in the window.
    system.requestFocusUpdate(to: self)
    system.updateFocusIfNeeded()
    if firstPosterIsFocused() {
      didClaimInitialFocus = true
      return true
    }
    if let cell {
      system.requestFocusUpdate(to: cell)
      system.updateFocusIfNeeded()
    }
    if firstPosterIsFocused() {
      didClaimInitialFocus = true
      return true
    }
    return false
  }

  private func firstPosterIsFocused() -> Bool {
    if let cell = collectionView.cellForItem(at: IndexPath(item: 0, section: 0)), cell.isFocused {
      return true
    }
    return firstPosterContains(focusedView)
  }

  private var focusedView: UIView? {
    let system = UIFocusSystem.focusSystem(for: collectionView)
      ?? collectionView.window.flatMap { UIFocusSystem.focusSystem(for: $0) }
    return system?.focusedItem as? UIView
  }

  private func firstPosterContains(_ view: UIView?) -> Bool {
    guard let view else { return false }
    let path = IndexPath(item: 0, section: 0)
    guard let cell = collectionView.cellForItem(at: path) else { return false }
    return view === cell || view.isDescendant(of: cell)
  }
}

extension TVUIKitMediaCollectionController: UICollectionViewDataSourcePrefetching {
  /// The URL the cell for this card will actually ask for — the two cells disagree,
  /// and prefetching the other one warms the wrong entry.
  private func artworkURL(for card: MediaCard) -> URL? {
    let string = isLandscape
      ? (card.landscapeArtworkURL ?? card.backdropURL ?? card.posterURL)
      : card.coverURL
    return URL(string: string)
  }

  public func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
    TVUIKitRemoteImage.prefetch(artworkURLs(at: indexPaths))
  }

  public func collectionView(_ collectionView: UICollectionView,
                             cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
    TVUIKitRemoteImage.cancelPrefetch(artworkURLs(at: indexPaths))
  }

  private func artworkURLs(at indexPaths: [IndexPath]) -> [URL?] {
    indexPaths.compactMap { path in
      cards.indices.contains(path.item) ? artworkURL(for: cards[path.item]) : nil
    }
  }
}

extension TVUIKitMediaCollectionController: UICollectionViewDataSource, UICollectionViewDelegate {
  public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
    cards.count
  }

  public func collectionView(
    _ collectionView: UICollectionView,
    cellForItemAt indexPath: IndexPath
  ) -> UICollectionViewCell {
    let card = cards[indexPath.item]
    if isLandscape {
      let cell = collectionView.dequeueReusableCell(
        withReuseIdentifier: TVUIKitMediaItemCell.reuseID,
        for: indexPath
      ) as! TVUIKitMediaItemCell
      cell.configure(TVUIKitMediaItem(card: card).focusingStill(of: card, images: titleImageRoute))
      return cell
    }

    let cell = collectionView.dequeueReusableCell(
      withReuseIdentifier: TVUIKitPosterCell.reuseID,
      for: indexPath
    ) as! TVUIKitPosterCell
    let layoutWidth = collectionView.layoutAttributesForItem(at: indexPath)?.size.width
      ?? cell.bounds.width
    let width = layoutWidth > 1 ? layoutWidth : max(tileSize.width, ShelfMetrics.tvCardWidth)
    let size = CGSize(width: width, height: width / CardAspect.poster.ratio)
    cell.configure(card: card, size: size)
    return cell
  }

  public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    onSelect?(cards[indexPath.item])
  }

  /// DEBUG `-PIRATICFocusFirstPoster`: land on the first poster, not CW landscape.
  public func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
    guard prefersInitialFocus,
          collectionView.numberOfItems(inSection: 0) > 0 else { return nil }
    return IndexPath(item: 0, section: 0)
  }

  public func collectionView(_ collectionView: UICollectionView,
                             didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                             with coordinator: UIFocusAnimationCoordinator) {
    if prefersInitialFocus, context.nextFocusedIndexPath == IndexPath(item: 0, section: 0) {
      didClaimInitialFocus = true
    }
    guard FocusLog.isEnabled else { return }
    let name: (IndexPath?) -> String? = { [weak self] path in
      guard let self, let path, self.cards.indices.contains(path.item) else { return nil }
      return self.cards[path.item].title
    }
    let focused = name(context.nextFocusedIndexPath)
    FocusLog.engine(section: sectionName,
                    from: name(context.previouslyFocusedIndexPath),
                    to: focused)

    // Checked after the focus animation, not during it: mid-transition a cell
    // legitimately still carries the appearance it is animating out of.
    coordinator.addCoordinatedAnimations(nil) { [weak self] in
      guard let self else { return }
      var scaled: [String] = []
      var motionOnly: [String] = []
      for cell in collectionView.visibleCells where !cell.isFocused {
        guard let path = collectionView.indexPath(for: cell),
              self.cards.indices.contains(path.item) else { continue }
        let residue = cell.focusAppearanceResidue
        let title = self.cards[path.item].title
        if residue.scaled {
          scaled.append(title)
        } else if residue.motion {
          motionOnly.append(title)
        }
      }
      FocusLog.stranded(section: self.sectionName,
                        focused: focused,
                        scaled: scaled,
                        motionOnly: motionOnly)
    }
  }

  /// Best label available for the trace — these collections are handed cards, not a
  /// row title, so the first card stands in for "which rail is this".
  private var sectionName: String {
    let kind = isLandscape ? "landscape-rail" : "poster-rail"
    guard let first = cards.first?.title else { return kind }
    return "\(kind)(\(first))"
  }

  public func collectionView(
    _ collectionView: UICollectionView,
    willDisplay cell: UICollectionViewCell,
    forItemAt indexPath: IndexPath
  ) {
    onNearEnd?(cards[indexPath.item])
    if indexPath.item == 0 { startInitialFocusClaimIfNeeded() }
  }

  // MARK: - Context menu
  //
  // Landscape stills and vertical posters both focus the *cell* (poster lockup
  // subtree is non-interactive). One menu path: this collection delegate.

  public func collectionView(
    _ collectionView: UICollectionView,
    contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
    point: CGPoint
  ) -> UIContextMenuConfiguration? {
    PosterContextMenuLog.log(
      "mediaCollection request indexPaths=\(indexPaths.map { "\($0.section):\($0.item)" }) landscape=\(isLandscape) focused=\(PosterContextMenuLog.focusedChainDescription(startingFrom: PosterContextMenuLog.focusedView(in: collectionView)))"
    )
    guard let indexPath = TVUIKitContextMenuIndexPath.resolve(
            in: collectionView, indexPaths: indexPaths, point: point),
          cards.indices.contains(indexPath.item) else {
      PosterContextMenuLog.log("mediaCollection menu → nil (no indexPath)")
      return nil
    }
    let card = cards[indexPath.item]
    let entries = contextMenuProvider?(card) ?? []
    PosterContextMenuLog.log(
      "mediaCollection resolved \(indexPath.item) title=\(card.title) entries=\(entries.count)"
    )
    guard !entries.isEmpty else {
      PosterContextMenuLog.log("mediaCollection menu → nil (empty entries)")
      return nil
    }
    PosterContextMenuLog.log("mediaCollection menu → UIContextMenuConfiguration")
    // Landscape shelves are Continue Watching / History — title-level peeks use
    // `.shelf` (genre / reason), not `.episodeRail` (episode line).
    let preview = MediaCardContextPreviewSpec.from(
      card: card,
      surface: .shelf,
      images: titleImageRoute
    )
    return TVUIKitContextMenuBuilder.configuration(
      identifier: indexPath as NSIndexPath,
      preview: preview,
      entries: entries
    )
  }

  public func collectionView(
    _ collectionView: UICollectionView,
    willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    TVContextMenuHandoff.menuWillEnd(animator: animator)
    // Same TVPosterView stranding as after a focus change — the lifted poster can
    // stay enlarged once the menu's preview hands the cell back.
    let reset: () -> Void = { [weak self] in
        guard self != nil else { return }
      collectionView.visibleCells
        .compactMap { $0 as? TVUIKitPosterCell }
        .forEach { $0.resetStaleFocusAppearance() }
    }
    if let animator {
      animator.addCompletion(reset)
    } else {
      reset()
    }
  }
}
#endif
