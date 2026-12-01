//
//  SubtitleArchive.swift
//  PiraticMetadata
//
//  SubDL and SubSource hand out zips. Foundation has no zip reader on these platforms, so
//  this is the small part of the format a subtitle archive uses: the central directory,
//  stored and deflated entries (raw deflate through the Compression framework).
//

import Compression
import Foundation

enum SubtitleArchive {

  struct Entry: Equatable {
    var name: String
    var data: Data
  }

  /// Subtitle files of the archive (`.srt`, `.vtt`), or the bytes themselves as one entry
  /// when they are not a zip at all (a service that answered with a bare file).
  static func subtitleEntries(_ data: Data) -> [Entry] {
    guard data.starts(with: [0x50, 0x4B, 0x03, 0x04]) else {
      return data.isEmpty ? [] : [Entry(name: "subtitle.srt", data: data)]
    }
    return entries(data).filter {
      let ext = ($0.name as NSString).pathExtension.lowercased()
      return ext == "srt" || ext == "vtt"
    }
  }

  /// The entry for this episode when the archive is a season pack; the largest otherwise
  /// (the full track rather than a forced one).
  static func pick(_ entries: [Entry], season: Int?, episode: Int?) -> Entry? {
    if let season, let episode {
      let named = entries.filter { ReleaseEpisode.matches($0.name, season: season, episode: episode) == true }
      if let best = named.max(by: { $0.data.count < $1.data.count }) { return best }
      // A pack whose names say other episodes only: nothing here is this one.
      if entries.count > 1,
         entries.allSatisfy({ ReleaseEpisode.matches($0.name, season: season, episode: episode) == false }) {
        return nil
      }
    }
    return entries.max { $0.data.count < $1.data.count }
  }

  // MARK: Zip

  static func entries(_ zip: Data) -> [Entry] {
    let bytes = [UInt8](zip)
    guard let end = endOfCentralDirectory(bytes) else { return [] }
    let count = Int(u16(bytes, end + 10))
    var offset = Int(u32(bytes, end + 16))
    var result: [Entry] = []
    for _ in 0..<count {
      guard offset + 46 <= bytes.count, u32(bytes, offset) == 0x0201_4B50 else { break }
      let method = u16(bytes, offset + 10)
      let compressedSize = Int(u32(bytes, offset + 20))
      let size = Int(u32(bytes, offset + 24))
      let nameLength = Int(u16(bytes, offset + 28))
      let extraLength = Int(u16(bytes, offset + 30))
      let commentLength = Int(u16(bytes, offset + 32))
      let localOffset = Int(u32(bytes, offset + 42))
      let flags = u16(bytes, offset + 8)
      guard offset + 46 + nameLength <= bytes.count else { break }
      let nameBytes = Array(bytes[(offset + 46)..<(offset + 46 + nameLength)])
      // Bit 11: UTF-8 names. Without it the name is whatever the packer's code page was;
      // only the extension and the episode marker matter here, so Latin-1 is enough.
      let name = (flags & 0x0800 != 0 ? String(bytes: nameBytes, encoding: .utf8) : nil)
        ?? String(bytes: nameBytes, encoding: .isoLatin1) ?? ""
      offset += 46 + nameLength + extraLength + commentLength

      guard localOffset + 30 <= bytes.count, u32(bytes, localOffset) == 0x0403_4B50 else { continue }
      let start = localOffset + 30 + Int(u16(bytes, localOffset + 26)) + Int(u16(bytes, localOffset + 28))
      guard start + compressedSize <= bytes.count, !name.hasSuffix("/") else { continue }
      let payload = Data(bytes[start..<(start + compressedSize)])
      switch method {
      case 0:
        result.append(Entry(name: name, data: payload))
      case 8:
        if let inflated = inflate(payload, size: size) {
          result.append(Entry(name: name, data: inflated))
        }
      default:
        continue
      }
    }
    return result
  }

  private static func endOfCentralDirectory(_ bytes: [UInt8]) -> Int? {
    guard bytes.count >= 22 else { return nil }
    var index = bytes.count - 22
    let floor = max(0, bytes.count - 22 - 65_535)
    while index >= floor {
      if u32(bytes, index) == 0x0605_4B50 { return index }
      index -= 1
    }
    return nil
  }

  private static func inflate(_ data: Data, size: Int) -> Data? {
    guard size > 0, size < 64 * 1024 * 1024 else { return nil }
    var output = Data(count: size)
    let written = output.withUnsafeMutableBytes { out -> Int in
      data.withUnsafeBytes { input -> Int in
        guard let dst = out.bindMemory(to: UInt8.self).baseAddress,
              let src = input.bindMemory(to: UInt8.self).baseAddress else { return 0 }
        // COMPRESSION_ZLIB is raw deflate (RFC 1951), which is what zip stores.
        return compression_decode_buffer(dst, size, src, data.count, nil, COMPRESSION_ZLIB)
      }
    }
    guard written > 0 else { return nil }
    output.count = written
    return output
  }

  private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 {
    guard i + 1 < b.count else { return 0 }
    return UInt16(b[i]) | UInt16(b[i + 1]) << 8
  }

  private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
    guard i + 3 < b.count else { return 0 }
    return UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
  }
}
