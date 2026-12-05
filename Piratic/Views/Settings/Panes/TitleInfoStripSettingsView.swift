//
//  TitleInfoStripSettingsView.swift
//  Piratic
//
//  Settings › Details › Info › Age rating badge — upper info strip only.
//

import SwiftUI
import PiraticUI

#if !os(tvOS)
struct TitleInfoStripSettingsView: View {
  @AppStorage(MediaItemDisplayPreferences.showAgeRatingBadgeKey)
  private var showAgeRatingBadge = true
  @AppStorage(MediaItemDisplayPreferences.showForeignAgeRatingKey)
  private var showForeignAgeRating = true
  @AppStorage(MediaItemDisplayPreferences.convertAgeRatingKey)
  private var convertAgeRating = true
  @AppStorage(MediaItemDisplayPreferences.showQualityBadgesKey)
  private var showQualityBadges = true
  @AppStorage(MediaItemDisplayPreferences.showVoicingBadgesKey)
  private var showVoicingBadges = true
  @AppStorage(MediaItemDisplayPreferences.showCaptionsBadgeKey)
  private var showCaptionsBadge = true
  @AppStorage(DetailsEnrichmentPreferences.metadataFetchingKey)
  private var metadataFetching = true
  @AppStorage(TitleScoresPreference.showsAllKey)
  private var scoresShowAll = true
  @AppStorage(TitleScoresPreference.hiddenKey)
  private var scoresHidden = ""
  @AppStorage(TitleScoresPreference.ordersManuallyKey)
  private var scoresOrderManually = false
  @AppStorage(TitleScoresPreference.orderKey)
  private var scoresOrder = ""

  var body: some View {
    Form {
      Section {
        Toggle("Age rating badge", isOn: $showAgeRatingBadge)
          .disabled(!metadataFetching)
      } footer: {
        Text("Certification chip(s) on the title’s upper info strip and matching info modal. Always listed in Facts.")
      }

      Section {
        Toggle("Convert to local age", isOn: $convertAgeRating)
          .disabled(!metadataFetching || !showAgeRatingBadge)
        Toggle("Show foreign rating", isOn: $showForeignAgeRating)
          .disabled(!metadataFetching || !showAgeRatingBadge)
      } header: {
        Text("Age rating")
      } footer: {
        Text("Convert turns R / PG-13 into 16+ / 12+. Show foreign keeps the MPA or TV mark. Both on → both chips (16+ and R). Foreign only → R. Convert only → 16+.")
      }

      Section {
        Toggle("Quality", isOn: $showQualityBadges)
          .disabled(!metadataFetching)
        Toggle("Dub / MVO", isOn: $showVoicingBadges)
          .disabled(!metadataFetching)
        Toggle("Captions", isOn: $showCaptionsBadge)
          .disabled(!metadataFetching)
      } header: {
        Text("Badges")
      } footer: {
        Text("Only the upper info strip under the title — not poster cards or the whole page.")
      }

      scoresSections
    }
    .formStyle(.grouped)
    .navigationTitle("Age rating badge")
#if os(iOS) || os(visionOS)
    .navigationBarTitleDisplayMode(.inline)
#endif
  }
}
extension TitleInfoStripSettingsView {
  /// Which scores the title page shows and in what order (Sasha, 2026-12-01: «все,
  /// конкретные, сортировка по кол-ву или вручную»).
  @ViewBuilder
  fileprivate var scoresSections: some View {
    scoresModeSection
    if !scoresShowAll || scoresOrderManually {
      scoresListSection
    }
  }

  private var scoresModeSection: some View {
    Section {
      Picker("Scores.show", selection: $scoresShowAll) {
        Text("Scores.show.all").tag(true)
        Text("Scores.show.chosen").tag(false)
      }
      Picker("Scores.order", selection: $scoresOrderManually) {
        Text("Scores.order.votes").tag(false)
        Text("Scores.order.manual").tag(true)
      }
    } header: {
      Text("Scores")
    } footer: {
      Text("Scores.footer")
    }
  }

  private var scoresListSection: some View {
    let move: ((IndexSet, Int) -> Void)? = scoresOrderManually
      ? { source, destination in moveFamilies(from: source, to: destination) }
      : nil
    let footer = LocalizedStringKey(scoresOrderManually ? "Scores.order.footer" : "")
    let section = Section {
      ForEach(orderedFamilies) { family in
        scoreFamilyRow(family)
      }
      .onMove(perform: move)
    } footer: {
      Text(footer)
    }
#if os(iOS) || os(visionOS)
    let mode: EditMode = scoresOrderManually ? .active : .inactive
    return section.environment(\.editMode, Binding<EditMode>.constant(mode))
#else
    return section
#endif
  }

  private var orderedFamilies: [TitleScoreFamily] {
    scoresOrderManually
      ? TitleScoresPreference.completed(TitleScoresPreference.families(scoresOrder))
      : TitleScoreFamily.allCases
  }

  private func scoreFamilyLabel(_ family: TitleScoreFamily) -> some View {
    HStack(spacing: 8) {
      MediaScoreLogo(family.mark, height: 16, style: .line)
        .frame(width: 32, alignment: .leading)
      Text(verbatim: family.title)
    }
  }

  @ViewBuilder
  private func scoreFamilyRow(_ family: TitleScoreFamily) -> some View {
    if scoresShowAll {
      scoreFamilyLabel(family)
    } else {
      Toggle(isOn: shownBinding(family)) {
        scoreFamilyLabel(family)
      }
    }
  }

  private func shownBinding(_ family: TitleScoreFamily) -> Binding<Bool> {
    Binding(
      get: { !Set(TitleScoresPreference.families(scoresHidden)).contains(family) },
      set: { shown in
        var hidden = Set(TitleScoresPreference.families(scoresHidden))
        if shown { hidden.remove(family) } else { hidden.insert(family) }
        scoresHidden = TitleScoresPreference.stored(TitleScoreFamily.allCases.filter(hidden.contains))
      })
  }

  private func moveFamilies(from source: IndexSet, to destination: Int) {
    var order = orderedFamilies
    order.move(fromOffsets: source, toOffset: destination)
    scoresOrder = TitleScoresPreference.stored(order)
  }
}
#endif
