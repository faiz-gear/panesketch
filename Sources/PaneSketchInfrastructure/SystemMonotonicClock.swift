import Foundation
import PaneSketchApplication

public struct SystemMonotonicClock: MonotonicClockPort {
  public init() {}

  public var now: TimeInterval {
    ProcessInfo.processInfo.systemUptime
  }
}
