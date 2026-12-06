//
//  FeatureFlagsView.swift
//  Piratic
//
//  Settings › Diagnostics › Feature flags on iOS and macOS. The tvOS page is
//  `TVFeatureFlagsPage` in `TVProfileSettingsView`, built from the same `FeatureFlag` list.
//

import SwiftUI

#if !os(tvOS)
struct FeatureFlagsView: View {
  /// Mirrors what is stored, so the switches and the Apply row redraw.
  @State private var values = Self.storedValues()

  private let flags = FeatureFlag.allCases.filter(\.isRelevantHere)

  private var hasPendingApply: Bool {
    flags.contains { $0.appliesAtLaunch && values[$0] != $0.isEnabled }
  }

  @ViewBuilder
  private var flagButtons: some View {
    if hasPendingApply {
      Button("Apply") {
        Task {
          await FeatureFlag.applyPendingAsync()
          values = Self.storedValues()
        }
      }
    }
    Button("Reset to defaults", role: .destructive) {
      FeatureFlag.resetAll()
      values = Self.storedValues()
    }
  }

  var body: some View {
    Form {
      flagSection(appliesAtLaunch: true)
      flagSection(appliesAtLaunch: false)

      Section {
#if !os(macOS)
        flagButtons
#endif
      } footer: {
#if os(macOS)
        // A Mac button stands under the group, trailing, never inside a row's box (Sasha 2026-12-05).
        VStack(alignment: .trailing, spacing: 10) {
          HStack { Spacer(minLength: 0); flagButtons }
          Text("Stored on this device only. A build ships with the defaults. Shell switches need Apply — the interface rebuilds without quitting.")
            .frame(maxWidth: .infinity, alignment: .leading)
        }
#else
        Text("Stored on this device only. A build ships with the defaults. Shell switches need Apply — the interface rebuilds without quitting.")
#endif
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Feature flags")
  }

  private func flagSection(appliesAtLaunch: Bool) -> some View {
    Section {
      ForEach(flags.filter { $0.appliesAtLaunch == appliesAtLaunch }) { flag in
        Toggle(isOn: binding(for: flag)) {
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: flag.title)
            Text(verbatim: caption(for: flag))
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
      }
    } header: {
      Text(appliesAtLaunch ? "Needs apply" : "Applies when next opened")
    }
  }

  private func caption(for flag: FeatureFlag) -> String {
    guard values[flag] != flag.defaultValue else { return flag.summary }
    return flag.summary + " Ships " + (flag.defaultValue ? "on." : "off.")
  }

  private func binding(for flag: FeatureFlag) -> Binding<Bool> {
    Binding(
      get: { values[flag] ?? flag.defaultValue },
      set: { isOn in
        flag.set(isOn)
        values[flag] = isOn
      }
    )
  }

  private static func storedValues() -> [FeatureFlag: Bool] {
    Dictionary(uniqueKeysWithValues: FeatureFlag.allCases.map { ($0, $0.storedValue) })
  }
}

#Preview {
  NavigationStack { FeatureFlagsView() }
}
#endif
