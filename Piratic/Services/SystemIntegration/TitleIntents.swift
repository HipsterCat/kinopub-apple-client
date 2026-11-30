//
//  TitleIntents.swift
//  Piratic
//
//  The two things the system can ask of a title: open its page (a Spotlight result,
//  «Открыть …» in Siri) and resume it (Siri Suggestions, «Продолжить …»).
//

import AppIntents
import Foundation
import KinoPubBackend
import SwiftUI

/// Opens a title's page. Spotlight runs it when a `TitleEntity` result is tapped — the
/// system brings the app forward first (`OpenIntent`), and the page waits in
/// `SystemRoute` until a library window takes it, like a notification tap.
struct OpenTitleIntent: OpenIntent {
  static let title = LocalizedStringResource("SystemTitle_OpenIntent", defaultValue: "Open Title")

  @Parameter(title: LocalizedStringResource("SystemTitle_Type", defaultValue: "Title"))
  var target: TitleEntity

  init() {}

  init(target: TitleEntity) {
    self.target = target
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    if let id = target.itemID { SystemRoute.shared.pending = .title(id) }
    return .result()
  }
}

/// Resumes a title the way its Continue Watching card would: the player over the
/// title's page, or the page alone when there is nothing left to resume.
///
/// Donated when the viewer starts playing from the app (`TitleIntentDonation`), which is
/// what makes Siri Suggestions offer «Продолжить <название>» in Spotlight and on the Lock
/// Screen — the system learns the habit from donations, not from the index.
struct ResumeTitleIntent: AppIntent {
  static let title = LocalizedStringResource("SystemTitle_ResumeIntent", defaultValue: "Resume Watching")
  static let description = IntentDescription(
    LocalizedStringResource("SystemTitle_ResumeIntent_Description",
                            defaultValue: "Continues a film or series where you left off."))
  static let openAppWhenRun = true

  @Parameter(title: LocalizedStringResource("SystemTitle_Type", defaultValue: "Title"))
  var title: TitleEntity

  static var parameterSummary: some ParameterSummary {
    Summary("Resume \(\.$title)")
  }

  init() {}

  init(title: TitleEntity) {
    self.title = title
  }

  @MainActor
  func perform() async throws -> some IntentResult {
    if let id = title.itemID { SystemRoute.shared.pending = .play(id) }
    return .result()
  }
}

/// Phrases Siri knows without setup. Each names the app, as App Shortcuts require; the
/// title comes from `TitleEntityQuery.suggestedEntities()` (Continue Watching first).
struct PiraticShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: ResumeTitleIntent(),
      phrases: [
        "Resume \(\.$title) in \(.applicationName)",
        "Continue \(\.$title) in \(.applicationName)",
        "Continue watching in \(.applicationName)",
      ],
      shortTitle: LocalizedStringResource("SystemTitle_ResumeIntent", defaultValue: "Resume Watching"),
      systemImageName: "play.fill")
    AppShortcut(
      intent: OpenTitleIntent(),
      phrases: [
        "Open \(\.$target) in \(.applicationName)",
        "Show \(\.$target) in \(.applicationName)",
      ],
      shortTitle: LocalizedStringResource("SystemTitle_OpenIntent", defaultValue: "Open Title"),
      systemImageName: "film")
  }
}

// MARK: - Routing

/// Where a system request (Spotlight, Siri, a Shortcut) leads. It can arrive before any
/// window exists — the app launched for it — so it waits here until a library window
/// takes it (`PiraticApp`), then goes the way a Top Shelf link goes (`TopShelfRouter`).
@MainActor
@Observable
final class SystemRoute {
  static let shared = SystemRoute()
  var pending: TopShelfLink?
}

// MARK: - Donation

/// Tells the system the viewer played a title, so Siri Suggestions can offer to resume
/// it. Only plays the viewer started in the app are donated — Apple: donate what the
/// person does in your UI, not what Siri ran — and each donation names the title, so the
/// suggestion reads «Продолжить Декстер», not «Продолжить просмотр».
@MainActor
enum TitleIntentDonation {
  static func donatePlay(of item: any PlayableItem, context: AppContext = .shared) {
    guard item.metadata.isResolved else { return }
    let itemID = item.metadata.id
    let entity = TitleEntityCatalog.entity(itemID: itemID, context: context)
      ?? (item as? MediaItem).map { TitleEntity(card: .init($0)) }
    guard let entity else { return }
    Task.detached(priority: .utility) {
      _ = try? await IntentDonationManager.shared.donate(intent: ResumeTitleIntent(title: entity))
    }
  }

  /// Signed out: the next account must not be offered this one's titles.
  static func forgetAll() {
    Task.detached(priority: .utility) {
      try? await IntentDonationManager.shared.deleteDonations(matching: .intentType(ResumeTitleIntent.self))
    }
  }
}

// MARK: - The title on screen

/// The title page's `NSUserActivity`: names the title on screen for Siri and Apple
/// Intelligence (`appEntityIdentifier`), and lets Siri Suggestions offer the page again.
/// Not eligible for search — Spotlight already has the title from `TitleSpotlightIndex`,
/// and a second item would show it twice.
enum TitleUserActivity {
  static let type = "com.soda.kinopub.title"
  private static let itemIDKey = "itemID"

  static func itemID(of activity: NSUserActivity) -> Int? {
    activity.userInfo?[itemIDKey] as? Int
  }

  static func update(_ activity: NSUserActivity, itemID: Int, name: String) {
    activity.title = name
    activity.userInfo = [itemIDKey: itemID]
    activity.requiredUserInfoKeys = [itemIDKey]
    activity.targetContentIdentifier = TopShelfLink.title(itemID).url.absoluteString
    activity.isEligibleForSearch = false
    activity.isEligibleForHandoff = true
#if !os(tvOS)
    activity.isEligibleForPrediction = true
    activity.appEntityIdentifier = EntityIdentifier(for: TitleEntity.self, identifier: String(itemID))
#endif
  }
}

extension View {
  /// Advertises the title on screen while the view is visible (`TitleUserActivity`).
  func titleUserActivity(itemID: Int, name: String) -> some View {
    userActivity(TitleUserActivity.type, isActive: itemID > 0) { activity in
      TitleUserActivity.update(activity, itemID: itemID, name: name)
    }
  }
}
