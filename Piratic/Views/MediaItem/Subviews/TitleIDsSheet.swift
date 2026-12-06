//
//  TitleIDsSheet.swift
//  Piratic
//
//  "Title IDs": the external ids the worker stores for a title, as a form: the KV card's
//  and our own title table's (D1 title_key: TVmaze, MAL, TheTVDB…). Save pins the changed
//  ones through `POST /admin/kinopub/{id}/link`, which writes both; a changed IMDb or TMDB
//  id then re-resolves the title so its pictures and facts come from the right one. The
//  worker merges the rebuilt episodes into the stored ones, so their names stay.
//

import SwiftUI
import PiraticUI
import PiraticMetadata

struct TitleIDsSheet: View {
  let target: TitleImagePickerTarget
  let images: TitleImageRoute
  /// Ids the app already knows for the title (kino.pub's own, the metadata it loaded):
  /// they fill whatever the worker does not hold yet.
  var knownIDs: [String: String] = [:]
  /// Title type the app knows, `show` / `movie`, when the worker has none.
  var knownKind: String? = nil
  /// After a save: the worker has the new ids (and re-resolved the title when IMDb or
  /// TMDB changed); drop the device's copies and reload, so scores follow.
  let onSaved: () async -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var phase: Phase = .loading
  @State private var loaded = WorkerTitleIDs(ids: [:], kind: nil)
  @State private var fields: [String: String] = [:]
  @State private var kind = "show"
  @State private var isSaving = false
  @State private var error: String?

  private enum Phase: Equatable { case loading, loaded, failed(String) }

  /// The ids the form always offers, in groups, in order. One worker table (D1 title_key)
  /// holds them all, so every source can be matched with every other; the worker takes any
  /// source name, and any other id it holds gets a row in the last group.
  private static let groups: [Group] = [
    .init(id: "base", title: nil, rows: [
      .init(key: "imdb", title: "IMDb", prompt: "tt1234567"),
      .init(key: "tmdb", title: "TMDB", prompt: "tv/1234 · movie/1234"),
      .init(key: "kinopoisk", title: String(localized: "Kinopoisk"), prompt: ""),
      .init(key: "tvdb", title: "TheTVDB", prompt: ""),
      .init(key: "tvmaze", title: "TVmaze", prompt: ""),
      .init(key: "wikidata", title: "Wikidata", prompt: "Q12345"),
      .init(key: "plex", title: "Plex", prompt: "guid"),
      .init(key: "plex_slug", title: "Plex slug", prompt: "slug"),
    ]),
    .init(id: "ratings", title: String(localized: "Ratings"), rows: [
      .init(key: "rottentomatoes", title: "Rotten Tomatoes", prompt: "m/slug · tv/slug"),
      .init(key: "metacritic", title: "Metacritic", prompt: "movie/slug · tv/slug"),
      .init(key: "letterboxd", title: "Letterboxd", prompt: "slug"),
      .init(key: "trakt", title: "Trakt", prompt: ""),
      .init(key: "trakt_slug", title: "Trakt slug", prompt: "slug"),
      .init(key: "myshows", title: "MyShows", prompt: ""),
      .init(key: "must", title: "Must", prompt: ""),
      .init(key: "yandex", title: "Яндекс", prompt: "ruw… · enw… · kin…"),
      .init(key: "soap4me", title: "soap4.me", prompt: ""),
      .init(key: "ivi", title: "Иви", prompt: "compilation/9187"),
      .init(key: "okko", title: "Okko", prompt: "serial/metod-frejjda"),
      .init(key: "simkl", title: "Simkl", prompt: ""),
      .init(key: "douban", title: "Douban", prompt: ""),
    ]),
    .init(id: "anime", title: String(localized: "Anime"), rows: [
      // Shikimori numbers anime with MAL's ids (shikimori.io/animes/63381 = MAL 63381), so
      // one row: the worker's `shikimori` key is never shown or edited on its own.
      .init(key: "mal", title: "MyAnimeList · Shikimori", prompt: ""),
      .init(key: "anilist", title: "AniList", prompt: ""),
      .init(key: "anidb", title: "AniDB", prompt: ""),
      .init(key: "kitsu", title: "Kitsu", prompt: ""),
      .init(key: "anilibria", title: "AniLibria", prompt: ""),
    ]),
    .init(id: "watch", title: String(localized: "MediaItem_WhereToWatch"), rows: [
      .init(key: "kinopoisk_hd", title: String(localized: "Kinopoisk") + " HD", prompt: ""),
      .init(key: "sakhtv", title: "SakhTV", prompt: "show/slug · movie/slug"),
      .init(key: "tvoe_alias", title: "TVOE", prompt: "slug"),
    ]),
  ]

  /// Kept by the worker, never a row: kino.pub's own id heads the form, Shikimori's is MAL's.
  private static let hidden: Set<String> = ["kinopub", "shikimori"]

  private struct Group: Hashable {
    let id: String
    let title: String?
    let rows: [Namespace]
  }

  private struct Namespace: Hashable {
    let key: String
    let title: String
    let prompt: String
  }

  /// The fixed groups, then any other source the worker holds an id for.
  private var sections: [Group] {
    let fixed = Set(Self.groups.flatMap(\.rows).map(\.key))
    let others = loaded.ids.keys.filter { !fixed.contains($0) && !Self.hidden.contains($0) }.sorted()
    guard !others.isEmpty else { return Self.groups }
    return Self.groups + [Group(id: "other", title: String(localized: "Other"),
                                rows: others.map { Namespace(key: $0, title: $0, prompt: "") })]
  }

  private var client: WorkerImageAdminClient? {
    WorkerImageAdminTokenStore.client(proxyBaseURL: images.baseURL)
  }

  private var changes: [String: String] {
    var result: [String: String] = [:]
    for key in sections.flatMap(\.rows).map(\.key) {
      let value = (fields[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if !value.isEmpty, value != loaded.ids[key]?.value { result[key] = value }
    }
    return result
  }

  var body: some View {
    NavigationStack {
      Form {
        switch phase {
        case .loading:
          ProgressView()
            .frame(maxWidth: .infinity)
        case .failed(let message):
          Section {
            Text(verbatim: message)
              .foregroundStyle(.secondary)
            Button("Try Again") { Task { await load() } }
          }
        case .loaded:
          Section {
            Picker("Type", selection: $kind) {
              Text("Series Kind").tag("show")
              Text("Movie Kind").tag("movie")
            }
          } header: {
            // A TMDB-only page's id is its stand-in: name the TMDB title instead.
            Text(verbatim: ExternalTitle(itemID: target.kinopubID).map { "TMDB \($0.tmdbKey)" }
                 ?? "\("Collection_SourceName".localized) \(target.kinopubID)")
          } footer: {
            Text("A changed IMDb or TMDB id downloads the title again; its logo pins are dropped. An empty field keeps the stored id.")
          }
          ForEach(sections, id: \.id) { group in
            Section {
              ForEach(group.rows, id: \.key) { namespace in
                idRow(namespace)
              }
            } header: {
              if let title = group.title { Text(verbatim: title) }
            }
          }
          if let error {
            Section {
              Text(verbatim: error)
                .foregroundStyle(.red)
            }
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle("Title IDs")
      .sheetInlineNavigationTitle()
#if !os(tvOS)
      .sheetCloseAndSave(close: { closeButton }, save: { saveButton })
#endif
    }
    .task { await load() }
#if os(iOS) || os(visionOS)
    .presentationDragIndicator(.visible)
#endif
    .macSheetFrame(width: 520, height: 640)
  }

  @ViewBuilder
  private func idRow(_ namespace: Namespace) -> some View {
    let stored = loaded.ids[namespace.key]
    LabeledContent {
      TextField(text: Binding(
        get: { fields[namespace.key] ?? "" },
        set: { fields[namespace.key] = $0 }
      ), prompt: Text(verbatim: namespace.prompt)) {
        Text(verbatim: namespace.title)
      }
      .labelsHidden()
      .multilineTextAlignment(.trailing)
      .autocorrectionDisabled()
#if os(iOS) || os(visionOS)
      .textInputAutocapitalization(.never)
#endif
      .monospacedDigit()
    } label: {
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: namespace.title)
        if let method = stored?.method {
          Text(verbatim: method == "manual" ? String(localized: "Set by hand") : method)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  private var closeButton: some View {
    Button {
      dismiss()
    } label: {
      SheetCloseLabel()
    }
  }

  private var saveButton: some View {
    Button {
      Task { await save() }
    } label: {
      SheetConfirmLabel("Save Images")
    }
    .disabled(changes.isEmpty || isSaving || phase != .loaded)
  }

  private func load() async {
    guard let client else {
      phase = .failed(String(localized: "Add the worker admin token in Settings › Advanced."))
      return
    }
    phase = .loading
    do {
      let ids = try await client.titleIDs(kinopubID: target.kinopubID)
      loaded = ids
      var values = ids.ids.mapValues(\.value)
      for (key, value) in knownIDs where (values[key] ?? "").isEmpty && !value.isEmpty {
        values[key] = value
      }
      fields = values
      if let kind = ids.kind ?? knownKind, kind == "show" || kind == "movie" { self.kind = kind }
      phase = .loaded
    } catch {
      phase = .failed(error.localizedDescription)
    }
  }

  /// Links the ids and closes at once. Re-resolving the title (a changed IMDb or TMDB
  /// id) can take a while, so it runs after the sheet is gone, then the page reloads.
  private func save() async {
    guard let client else { return }
    let changes = changes
    let kinopubID = target.kinopubID
    let resolvesAgain = changes["imdb"] != nil || changes["tmdb"] != nil
    let imdb = changes["imdb"] ?? fields["imdb"]
    let kinopoisk = (changes["kinopoisk"] ?? fields["kinopoisk"]).flatMap(Int.init)
    let onSaved = onSaved
    isSaving = true
    error = nil
    do {
      _ = try await client.link(kinopubID: kinopubID, ids: changes, kind: kind)
    } catch {
      isSaving = false
      self.error = error.localizedDescription
      return
    }
    isSaving = false
    dismiss()
    Task {
      if resolvesAgain {
        _ = try? await client.refresh(kinopubID: kinopubID, kind: .logo,
                                      imdb: imdb, kinopoisk: kinopoisk)
        Artwork.clearCaches()
      }
      // The worker's card answers with max-age=60; without this the reload below reads
      // the card from before the link, and the scores stay as they were.
      URLCache.shared.removeAllCachedResponses()
      await onSaved()
    }
  }
}
