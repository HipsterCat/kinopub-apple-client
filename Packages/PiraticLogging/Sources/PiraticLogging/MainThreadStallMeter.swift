//
//  MainThreadStallMeter.swift
//  PiraticLogging
//
//  How long the main thread could not answer, measured from inside the app: a background
//  thread asks the main queue for a no-op every few milliseconds and times the answer.
//  The same number Instruments' Hangs track gives, without a recording (whose ktrace files
//  filled the Mac's disk). Used by the `-PIRATICPerfWalk` launch argument; costs nothing
//  unless started.
//

import Foundation
import Synchronization

public final class MainThreadStallMeter: Sendable {
  /// What one window of measuring saw.
  public struct Report: Sendable, CustomStringConvertible {
    /// The longest single wait for the main queue, in ms.
    public var longest: Double = 0
    /// Every wait over `threshold`, added up, in ms.
    public var stalled: Double = 0
    /// How many waits went over `threshold`.
    public var stalls = 0
    public var description: String {
      String(format: "longest %.0f ms, stalled %.0f ms in %d", longest, stalled, stalls)
    }
  }

  private struct State {
    var running = false
    /// Bumped by each `start` and `stop`: a probe thread whose number is stale exits, and
    /// a wait that began in an earlier window is not credited to this one.
    var generation = 0
    var report = Report()
  }

  private let state = Mutex(State())
  private let threshold: Double

  /// - Parameter threshold: a wait counts as a stall over this many ms (Apple's
  ///   «microhang» starts at 100 ms; 50 catches what a 120 Hz display shows as a hitch).
  public init(threshold: Double = 50) {
    self.threshold = threshold
  }

  public func start() {
    let generation = state.withLock { state -> Int? in
      guard !state.running else { return nil }
      state.running = true
      state.generation += 1
      state.report = Report()
      return state.generation
    }
    guard let generation else { return }
    let thread = Thread { [self] in self.loop(generation) }
    thread.qualityOfService = .userInteractive
    thread.name = "MainThreadStallMeter"
    thread.start()
  }

  /// Stops and answers what was seen since `start`.
  public func stop() -> Report {
    state.withLock { state in
      state.running = false
      state.generation += 1
      return state.report
    }
  }

  private func loop(_ generation: Int) {
    while state.withLock({ $0.generation == generation }) {
      let answered = DispatchSemaphore(value: 0)
      let asked = DispatchTime.now().uptimeNanoseconds
      DispatchQueue.main.async { answered.signal() }
      answered.wait()
      let waited = Double(DispatchTime.now().uptimeNanoseconds - asked) / 1_000_000
      state.withLock { state in
        guard state.generation == generation else { return }
        state.report.longest = max(state.report.longest, waited)
        if waited > threshold {
          state.report.stalled += waited
          state.report.stalls += 1
        }
      }
      usleep(4_000)
    }
  }
}
