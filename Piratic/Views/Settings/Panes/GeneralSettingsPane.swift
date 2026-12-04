//
//  GeneralSettingsPane.swift
//  Piratic
//

import SwiftUI

#if !os(tvOS)
struct GeneralSettingsPane: View {
  let model: ProfileModel
  @Binding var showLogoutAlert: Bool
  @AppStorage("selectedLanguage") private var selectedLanguage: String = (
    Locale.current.language.languageCode?.identifier ?? "en"
  )
#if os(macOS)
  @Environment(WindowSettings.self) private var windowSettings
#endif

  var body: some View {
#if os(macOS)
    macBody
#else
    iosBody
#endif
  }

#if os(macOS)
  private var macBody: some View {
    @Bindable var windowSettings = windowSettings
    // The account and Logout are the profile row's page (`AccountSettingsPane`).
    return Form {
      Section {
        LabeledContent("App version", value: Bundle.main.appVersionLong)
      }
      languageSection
      Section("Window") {
        Toggle("AlwaysOnTop", isOn: $windowSettings.alwaysOnTop)
      }
    }
    .formStyle(.grouped)
  }
#endif

#if os(iOS) || os(visionOS)
  private var iosBody: some View {
    Form {
      accountAndLanguageSections
      Section {
        Button("Logout", role: .destructive) {
          showLogoutAlert = true
        }
      }
    }
  }
#endif

  @ViewBuilder
  private var accountAndLanguageSections: some View {
    Section {
      LabeledContent("User Name", value: model.userData.username)
      LabeledContent("User Subscription", value: model.userData.subscription.settingsValue)
      LabeledContent("Registration Date", value: model.userData.registrationDateFormatted)
      LabeledContent("App version", value: Bundle.main.appVersionLong)
    }
    languageSection
  }

  private var languageSection: some View {
    Section("Language") {
      Picker("Select Language", selection: $selectedLanguage) {
        ForEach(model.availableLanguages.keys.sorted(), id: \.self) { key in
          Text(model.availableLanguages[key] ?? key).tag(key)
        }
      }
      .pickerStyle(.menu)
      .onChange(of: selectedLanguage) { _, newLanguage in
        model.changeLanguage(to: newLanguage)
      }
    }
  }
}
#endif

#if !os(tvOS)
/// The page of the profile row at the top of the Settings sidebar (and of the iOS list): who is signed in, and
/// Logout — as System Settings' account row opens the account's page.
struct AccountSettingsPane: View {
  let model: ProfileModel
  let name: String
  let subtitle: String
  let avatarImage: Image?
  @Binding var showLogoutAlert: Bool
  @EnvironmentObject private var authState: AuthState
  @Environment(\.appContext) private var appContext
  /// kino.pub's sign-in, from here: over Settings (a sheet on iPhone, its own window on
  /// the Mac) the app's own sheet could not come up.
  @State private var showsSignIn = false

  private var isSignedIn: Bool { authState.phase == .signedIn }

  var body: some View {
    VStack(spacing: 0) {
      Form {
        // System Settings' Apple Account page: the picture large and centred, the name,
        // then what the account is (Sasha, 2026-11-09).
        Section {
          VStack(spacing: 5) {
            SettingsSidebarProfileView.Avatar(name: name, image: isSignedIn ? avatarImage : nil)
              .frame(width: 96, height: 96)
              .padding(.bottom, 4)
            Text(verbatim: name)
              .font(.title.weight(.bold))
            Text(verbatim: subtitle)
              .font(.callout)
              .foregroundStyle(.secondary)
            if isSignedIn {
              WatchStatsSummaryView()
                .padding(.top, 14)
            }
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 8)
          .padding(.bottom, 10)
        }
        if isSignedIn {
          Section {
            LabeledContent("User Name", value: model.userData.username)
            LabeledContent("User Subscription", value: model.userData.subscription.settingsValue)
            LabeledContent("Registration Date", value: model.userData.registrationDateFormatted)
          }
        } else {
          // Browsing needs no account since 2026-12-03; watching needs a source.
          Section {
            Button("Source_ConnectKinoPub") { showsSignIn = true }
          } footer: {
            Text("Source_ConnectMessage")
          }
        }
        ICloudSyncSection()
#if os(iOS) || os(visionOS)
        if isSignedIn {
          Section {
            Button("Logout", role: .destructive) {
              showLogoutAlert = true
            }
          }
        }
#endif
      }
      .formStyle(.grouped)

#if os(macOS)
      // macOS Control Center–style pill — not a Form row.
      if isSignedIn {
        HStack {
          Button("Logout…") {
            showLogoutAlert = true
          }
          .buttonStyle(.bordered)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 16)
      }
#endif
    }
    .sheet(isPresented: $showsSignIn) {
#if os(macOS)
      AuthView(model: AuthModel.shared(authService: appContext.authService, authState: authState),
               onClose: { showsSignIn = false })
        .frame(width: 440)
#else
      AuthView(model: AuthModel(authService: appContext.authService, authState: authState),
               onClose: { showsSignIn = false })
#endif
    }
    .onChange(of: authState.phase) { _, phase in
      if phase == .signedIn { showsSignIn = false }
    }
  }
}

/// System Settings' Apple Account › iCloud, in one row: whether this app's settings follow
/// the viewer to their other devices, and how that stands.
private struct ICloudSyncSection: View {
  @State private var sync = SettingsCloudSync.shared

  var body: some View {
    Section {
      Toggle("Settings_ICloudSync", isOn: Binding(get: { sync.isEnabled },
                                                  set: { sync.setEnabled($0) }))
    } header: {
      Text(verbatim: "iCloud")
    } footer: {
      Text(verbatim: sync.statusText)
    }
  }
}
#endif
