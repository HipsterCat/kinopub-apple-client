//
//  AboutView.swift
//  Piratic
//
//  About on iOS, iPadOS and macOS (tvOS draws the same rows in TVSettingKit,
//  `TVSettingsCatalog.aboutSections`): the version as plain text, What's New and the
//  licences in the shared info popup.
//

import SwiftUI
import PiraticUI

struct AboutView: View {
  @AppStorage("selectedLanguage") private var selectedLanguage: String = (
    Locale.current.language.languageCode?.identifier ?? "ru"
  )
  @State private var showsHistory = false
  @State private var showsLicenses = false

  var body: some View {
    List {
      Section {
        VStack(spacing: 12) {
          Image(systemName: "play.rectangle.fill")
            .font(.title)
            .foregroundStyle(.secondary)

          Text(Bundle.main.appDisplayName)
            .font(.title3.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
      }

      Section {
        LabeledContent("Version") {
          Text(verbatim: "\(Bundle.main.appVersionLong) (\(Bundle.main.appBuild))")
#if !os(tvOS)
            .textSelection(.enabled)
#endif
        }
#if !os(macOS)
        aboutActions
#endif
      } footer: {
#if os(macOS)
        SettingsGroupFooter {
          EmptyView()
        } buttons: {
          aboutActions
        }
#endif
      }

      Section {
        DataSourcesAttributionView()
      }
    }
    .platformNavigationTitle("About")
  }

  @ViewBuilder
  private var aboutActions: some View {
    Button("What's new") { showsHistory = true }
      .infoPopup(Text("What's new"), isPresented: $showsHistory) {
        ChangelogHistory(languageCode: selectedLanguage)
      }
    Button("Licenses") { showsLicenses = true }
      .infoPopup(Text("Licenses"), isPresented: $showsLicenses) {
        OpenSourceLicensesView()
      }
  }
}

#if os(macOS)
import AppKit

/// App menu › About Piratic on the Mac: AppKit's standard About panel, the one Safari
/// and Maps show (app icon, name, "Version x (build)" from the bundle), not a window of
/// our own. The TMDB and Kinopoisk attribution go in its credits as small centred text
/// with links, the way Maps credits OpenStreetMap. Licences and What's New stay in
/// Settings › About and under Help (Sasha, 2026-11-30: the custom window looked nothing
/// like the system one).
enum MacAboutPanel {
  @MainActor
  static func show() {
    NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits()])
  }

  private static func credits() -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.paragraphSpacing = 6
    let base: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
      .foregroundColor: NSColor.secondaryLabelColor,
      .paragraphStyle: paragraph,
    ]
    let text = NSMutableAttributedString()
    func line(_ string: String, link: String? = nil) {
      if text.length > 0 { text.append(NSAttributedString(string: "\n", attributes: base)) }
      var attributes = base
      if let link, let url = URL(string: link) { attributes[.link] = url }
      text.append(NSAttributedString(string: string, attributes: attributes))
    }

    line(String(localized: "This product uses the TMDB API but is not endorsed or certified by TMDB."))
    line("themoviedb.org", link: "https://www.themoviedb.org")
    line(String(localized: "Facts, stills, reviews and some cast details come from a third-party Kinopoisk data proxy (kpapp.link), not an official Kinopoisk product."))
    if KinopoiskKeyValidation.isValidated {
      line(String(localized: "Awards and richer metadata also use your own Kinopoisk Unofficial API key (kinopoiskapiunofficial.tech)."))
    }
    return text
  }
}

/// Help › Licenses: the open-source notices in a small window of their own, the
/// "Acknowledgements" a Mac app keeps next to its About panel.
struct MacLicensesWindowContent: View {
  var body: some View {
    ScrollView {
      OpenSourceLicensesView()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
    .frame(minWidth: 420, idealWidth: 520, minHeight: 360, idealHeight: 520)
  }
}
#endif

#if os(macOS)
/// Help › What's New: the changelog history the Settings › About row shows.
struct MacWhatsNewWindowContent: View {
  @AppStorage("selectedLanguage") private var selectedLanguage: String = (
    Locale.current.language.languageCode?.identifier ?? "ru"
  )

  var body: some View {
    ScrollView {
      ChangelogHistory(languageCode: selectedLanguage)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
    .frame(minWidth: 420, idealWidth: 520, minHeight: 360, idealHeight: 620)
  }
}
#endif
