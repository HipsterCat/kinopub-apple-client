//
//  PerfCounters.swift
//  PiraticLogging
//
//  Named counters for `-PIRATICPerfWalk`: how many times a page's body ran, or its model
//  announced a change, while one title page opened. Off (one load of a Bool) unless the
//  walk turned them on.
//

import Foundation
import Synchronization

public enum PerfCounters {
  private static let counts = Mutex<[String: Int]>([:])
  private static let enabled = Atomic<Bool>(false)

  public static var isOn: Bool { enabled.load(ordering: .relaxed) }

  public static func turnOn() { enabled.store(true, ordering: .relaxed) }

  @inline(__always)
  public static func bump(_ name: StaticString) {
    guard isOn else { return }
    counts.withLock { $0["\(name)", default: 0] += 1 }
  }

  /// The counts since the last call, as `name n` pairs sorted by name, and back to zero.
  public static func take() -> String {
    let taken = counts.withLock { counts -> [String: Int] in
      defer { counts = [:] }
      return counts
    }
    return taken.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
  }
}

/// TEMPORARY perf A/B switches: `-PIRATICPerfFlags a,b`.
public enum PerfFlags {
  private static let flags: Set<String> = Set(
    (UserDefaults.standard.string(forKey: "PIRATICPerfFlags") ?? "")
      .split(separator: ",").map { String($0) })
  public static func on(_ flag: String) -> Bool { flags.contains(flag) }
}
