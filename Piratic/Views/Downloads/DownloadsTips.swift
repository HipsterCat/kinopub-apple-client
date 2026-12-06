//
//  DownloadsTips.swift
//  Piratic
//
//  The Downloads page's two tips, as TipKit tips (Sasha, 2026-12-03: «типсы на
//  автоматические загрузки — это именно тип»): Automatic Downloads, as the TV app
//  offers it at the top of Downloaded, and Remove Watched Downloads with the space it
//  would free, as Podcasts' «Удаление старых загрузок». Each turns on its setting
//  (`AutoContinueDownloads`, `DownloadsCleanup`); the system owns showing, dismissing
//  and not showing again.
//

import SwiftUI
import TipKit
import PiraticUI


struct AutomaticDownloadsTip: Tip {
  /// Off while the setting is on — a tip for what is already on is noise.
  @Parameter static var isOff: Bool = true

  var title: Text { Text("Downloads_AutoTipTitle") }
  var message: Text? {
    Text(String(format: String(localized: "Downloads_AutoTipMessage"), AutoContinueDownloads.episodesAhead))
  }
  var image: Image? { Image(systemName: "arrow.down.circle") }
  var actions: [Action] {
    [Action(id: "enable", title: String(localized: "Downloads_TurnOn"))]
  }
  var rules: [Rule] {
    #Rule(Self.$isOff) { $0 == true }
  }
}

struct RemoveWatchedDownloadsTip: Tip {
  /// What the watched downloads take now, in bytes.
  @Parameter static var reclaimableBytes: Int = 0
  @Parameter static var isOff: Bool = true

  /// Below this the tip is not worth a line on the page.
  static let threshold = 500_000_000

  var title: Text { Text("Downloads_CleanupTipTitle") }
  var message: Text? {
    Text(String(format: String(localized: "Downloads_CleanupTipMessage"),
                ByteCountFormatter.string(fromByteCount: Int64(Self.reclaimableBytes), countStyle: .file)))
  }
  var image: Image? { Image(systemName: "clock.arrow.trianglehead.counterclockwise.rotate.90") }
  var actions: [Action] {
    [Action(id: "enable", title: String(localized: "Downloads_TurnOnEllipsis"))]
  }
  var rules: [Rule] {
    #Rule(Self.$isOff) { $0 == true }
    #Rule(Self.$reclaimableBytes) { $0 >= 500_000_000 }
  }
}

@MainActor
enum DownloadsTips {
  /// Once, at launch.
  static func configure() {
#if DEBUG
    // `-PIRATICResetTips YES`: every tip again, for screenshots. Before `configure`.
    if UserDefaults.standard.bool(forKey: "PIRATICResetTips") { try? Tips.resetDatastore() }
#endif
    try? Tips.configure([.displayFrequency(.immediate)])
  }

  /// The size count in flight; a newer one replaces it, so an older count finishing
  /// last cannot write its stale total.
  private static var sizing: Task<Void, Never>?

  /// The tips' parameters from what is on disk now.
  static func update(center: DownloadsCenter, watched: Set<String>) {
    AutomaticDownloadsTip.isOff = !AutoContinueDownloads.isOn
    RemoveWatchedDownloadsTip.isOff = !DownloadsCleanup.isOn
    let titles = center.downloaded.filter { watched.contains(DownloadsLibrary.key($0.meta)) }
    let urls = titles.map(\.localURL)
    sizing?.cancel()
    sizing = Task {
      let bytes = await Task.detached(priority: .utility) {
        urls.reduce(Int64(0)) { $0 + DownloadedTitle.diskSize(at: $1) }
      }.value
      guard !Task.isCancelled else { return }
      RemoveWatchedDownloadsTip.reclaimableBytes = Int(bytes)
    }
  }
}

/// Automatic Downloads as an inline tip: at the top of Downloads, and over Continue
/// Watching on Home, where the episodes it fetches come from (Sasha, 2026-12-06). One
/// tip: turned on or closed in one place, it is gone from both.
struct AutomaticDownloadsInlineTip: View {
  private let tip = AutomaticDownloadsTip()

  var body: some View {
    TipView(tip) { action in
      guard action.id == "enable" else { return }
      AutoContinueDownloads.isOn = true
      AutomaticDownloadsTip.isOff = false
      tip.invalidate(reason: .actionPerformed)
    }
    // The app's accent is the label colour, which paints the action as a blank pill
    // (white in Dark): the system accent, as Podcasts' own tip draws «Включить…».
    .tint(.accentColor)
    // Home may show it before Downloads ever counted anything: the setting decides.
    .onAppear { AutomaticDownloadsTip.isOff = !AutoContinueDownloads.isOn }
  }
}

/// The tips at the top of Downloads, inline, one under the other. Remove Watched asks
/// before it deletes, saying how much goes now.
struct DownloadsTipsBar: View {
  /// The page margin the grid or list below uses.
  var horizontalInset: CGFloat
  @State private var confirmsCleanup = false
  private let cleanup = RemoveWatchedDownloadsTip()

  var body: some View {
    VStack(spacing: 12) {
      AutomaticDownloadsInlineTip()
      TipView(cleanup) { action in
        guard action.id == "enable" else { return }
        confirmsCleanup = true
      }
    }
    // The system accent for both tips' actions (see `AutomaticDownloadsInlineTip`).
    .tint(.accentColor)
    .padding(.horizontal, horizontalInset)
    .padding(.vertical, 4)
    .confirmationDialog("Downloads_CleanupConfirmTitle".localized,
                        isPresented: $confirmsCleanup, titleVisibility: .visible) {
      Button("Downloads_CleanupConfirm".localized, role: .destructive) {
        DownloadsCleanup.isOn = true
        RemoveWatchedDownloadsTip.isOff = false
        cleanup.invalidate(reason: .actionPerformed)
      }
      Button("Cancel".localized, role: .cancel) {}
    } message: {
      Text(String(format: "Downloads_CleanupConfirmMessage".localized,
                  ByteCountFormatter.string(fromByteCount: Int64(RemoveWatchedDownloadsTip.reclaimableBytes),
                                            countStyle: .file)))
    }
  }
}
