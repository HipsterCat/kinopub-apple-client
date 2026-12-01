//
//  WatchStatsSummaryView.swift
//  Piratic
//
//  The account page's watch total, under the name: a caption, the number large, and the
//  time speed and Skip saved, small (Sasha, 2026-12-01, after a podcast app's profile).
//  Every device's time, through `WatchStatsStore`.
//

import SwiftUI
import PiraticMedia

struct WatchStatsSummaryView: View {
  private var store: WatchStatsStore { .shared }

  var body: some View {
    let total = store.total
    VStack(spacing: 2) {
      Text("Watch_Stats_Watched")
        .font(.subheadline)
        .foregroundStyle(.secondary)
      Text(verbatim: RuntimeText(seconds: total.watched).total())
        .font(.largeTitle.weight(.bold))
        .monospacedDigit()
        .contentTransition(.numericText())
      if total.saved >= 60 {
        Text("Watch_Stats_Saved \(RuntimeText(seconds: total.saved).total())")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
    .multilineTextAlignment(.center)
    .accessibilityElement(children: .combine)
  }
}
