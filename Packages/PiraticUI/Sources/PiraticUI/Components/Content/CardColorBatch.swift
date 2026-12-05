//
//  CardColorBatch.swift
//  PiraticUI
//
//  A card's poster brings its four colours only with itself, so a card never seen before
//  had a grey plate until the poster came (Sasha 2026-12-05: «до их загрузки хочу видеть
//  цвета»). The worker keeps the colours of every poster any client has fetched
//  (`image_colors`); cards that appear together ask for them in one request
//  (`/v1/colors?kinopub=…`, piratic-watch src/imagecolors.js) and the answers go into the
//  same per-picture memo the poster's own header fills.
//

import Foundation

actor CardColorBatch {
  static let shared = CardColorBatch()

  private var waiting: [Int: (cover: URL, continuations: [CheckedContinuation<ArtworkColors?, Never>])] = [:]
  /// Asked this launch (answered or not): a title the worker had no colours for is not
  /// asked again until the next launch; its poster's own header fills the memo meanwhile.
  private var asked: Set<Int> = []
  private var flushing = false

  /// Cards appearing in the same moment (a shelf scrolling in) share one request.
  private static let gather: Duration = .milliseconds(120)
  private static let limit = 120

  /// The kept colours for this kino.pub title's poster at `cover`, or nil when the worker
  /// has none (or is not configured). Fills the memo for `cover` either way.
  func colors(kinopubID id: Int, cover: URL) async -> ArtworkColors? {
    if let known = Artwork.colors(for: cover) { return known }
    guard id > 0, !asked.contains(id), CoverArtwork.workerBaseURL != nil else { return nil }
    return await withCheckedContinuation { continuation in
      waiting[id, default: (cover, [])].continuations.append(continuation)
      if !flushing {
        flushing = true
        Task { await flushSoon() }
      }
    }
  }

  private func flushSoon() async {
    try? await Task.sleep(for: Self.gather)
    while !waiting.isEmpty {
      let batch = Array(waiting.prefix(Self.limit))
      for (id, _) in batch { waiting[id] = nil; asked.insert(id) }
      let answered = await Self.fetch(ids: batch.map(\.key))
      for (id, entry) in batch {
        var colors: ArtworkColors?
        if let byKind = answered[String(id)], let poster = Self.pick(byKind["poster"]) {
          colors = poster
          Artwork.colorsByRequestURL.set(poster, for: entry.cover)
        }
        entry.continuations.forEach { $0.resume(returning: colors) }
      }
    }
    flushing = false
  }

  /// The cover language first, then Russian, English, untagged.
  private static func pick(_ byLanguage: [String: String]?) -> ArtworkColors? {
    guard let byLanguage else { return nil }
    for lang in [CoverArtwork.coverLanguageCodeForColors, "ru", "en", "und"] {
      if let raw = byLanguage[lang], let colors = ArtworkColors(rawValue: raw) { return colors }
    }
    return byLanguage.values.lazy.compactMap(ArtworkColors.init(rawValue:)).first
  }

  private struct Answer: Decodable {
    let colors: [String: [String: [String: String]]]
  }

  private static func fetch(ids: [Int]) async -> [String: [String: [String: String]]] {
    guard let base = CoverArtwork.workerBaseURL,
          var components = URLComponents(url: base.appendingPathComponent("v1/colors"),
                                         resolvingAgainstBaseURL: false) else { return [:] }
    components.queryItems = [URLQueryItem(name: "kinopub", value: ids.sorted().map(String.init).joined(separator: ","))]
    guard let url = components.url else { return [:] }
    var request = URLRequest(url: url, timeoutInterval: 8)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    guard let (data, response) = try? await URLSession.shared.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return [:] }
    return answer.colors
  }
}
