// Chapters probe: does AVFoundation read Apple JSON chapters (com.apple.hls.chapters)
// injected into an HLS master through a resource loader, and does AVPlayerView show them?
// Run: swiftc -parse-as-library probe.swift -o probe && ./probe [--ui]
import AppKit
import AVFoundation
import AVKit

let remote = URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_variant.m3u8")!
let frame = "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_16x9/bipbop_16x9_poster.jpg"

final class Loader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
  func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource req: AVAssetResourceLoadingRequest) -> Bool {
    let url = req.request.url!
    print("loader asked:", url.absoluteString)
    if url.host == "chapters" {
      let json = """
      [{"chapter":1,"start-time":0,"titles":[{"language":"und","title":"Overture"},{"language":"ru","title":"Увертюра"},{"language":"en","title":"Overture"}],"images":[{"image-category":"chapter","pixel-width":480,"pixel-height":270,"url":"\(frame)"}]},
       {"chapter":2,"start-time":120,"titles":[{"language":"und","title":"Second Song"},{"language":"ru","title":"Вторая песня"},{"language":"en","title":"Second Song"}],"images":[{"image-category":"chapter","pixel-width":480,"pixel-height":270,"url":"\(frame)"}]},
       {"chapter":3,"start-time":300,"titles":[{"language":"und","title":"Encore"},{"language":"ru","title":"На бис"},{"language":"en","title":"Encore"}]}]
      """
      respond(req, Data(json.utf8), "public.json")
      return true
    }
    Task {
      var text = String(decoding: try! await URLSession.shared.data(from: remote).0, as: UTF8.self)
      // absolutize
      text = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
        let s = String(line)
        if s.hasPrefix("#") || s.isEmpty { return s.replacingOccurrences(of: "URI=\"", with: "URI=\"\(remote.deletingLastPathComponent().absoluteString)") }
        return URL(string: s, relativeTo: remote)!.absoluteString
      }.joined(separator: "\n")
      text = text.replacingOccurrences(of: "#EXTM3U\n", with: "#EXTM3U\n#EXT-X-SESSION-DATA:DATA-ID=\"com.apple.hls.chapters\",URI=\"piratic-hls://chapters/x.json\"\n")
      print(text.prefix(400))
      self.respond(req, Data(text.utf8), "public.m3u8-playlist")
    }
    return true
  }
  func respond(_ req: AVAssetResourceLoadingRequest, _ body: Data, _ type: String) {
    req.contentInformationRequest?.contentType = type
    req.contentInformationRequest?.contentLength = Int64(body.count)
    req.contentInformationRequest?.isByteRangeAccessSupported = true
    if let d = req.dataRequest {
      let start = min(Int(d.requestedOffset), body.count)
      let end = d.requestsAllDataToEndOfResource ? body.count : start + min(body.count - start, max(0, d.requestedLength))
      d.respond(with: body.subdata(in: start..<end))
    }
    req.finishLoading()
  }
}

@main
struct Probe {
  static let loader = Loader()
  static func main() async throws {
    var c = URLComponents(url: remote, resolvingAgainstBaseURL: false)!; c.scheme = "piratic-hls"
    let asset = AVURLAsset(url: c.url!)
    asset.resourceLoader.setDelegate(loader, queue: .global())
    let locales = try await asset.load(.availableChapterLocales)
    print("availableChapterLocales:", locales.map(\.identifier))
    let groups = try await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages)
    for g in groups {
      let title = try? await AVMetadataItem.metadataItems(from: g.items, filteredByIdentifier: .commonIdentifierTitle).first?.load(.stringValue)
      let art = AVMetadataItem.metadataItems(from: g.items, filteredByIdentifier: .commonIdentifierArtwork).count
      print("chapter", g.timeRange.start.seconds, title ?? "-", "artwork items:", art)
    }
    guard CommandLine.arguments.contains("--ui") else { return }
    await MainActor.run {
      let app = NSApplication.shared
      app.setActivationPolicy(.regular)
      let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1280, height: 760), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
      window.title = "Chapters probe"
      let view = AVPlayerView()
      view.controlsStyle = .floating
      view.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
      window.contentView = view
      window.makeKeyAndOrderFront(nil)
      app.activate(ignoringOtherApps: true)
      view.player?.play()
      DispatchQueue.main.asyncAfter(deadline: .now() + 120) { exit(0) }
      app.run()
    }
  }
}
