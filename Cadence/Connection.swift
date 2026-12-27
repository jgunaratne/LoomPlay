import Foundation
import Network
import Observation

/// Decides whether Plex is reachable enough to stream. Having a signal isn't sufficient, so this
/// also asks the server for a small response.
@MainActor @Observable
final class Connection {
  private(set) var isLost = false
  private(set) var usesCellular = false
  @ObservationIgnored var client: PlexClient? {
    didSet {
      health = ConnectionHealth()
      if hasNetwork { isLost = false }
    }
  }
  @ObservationIgnored var onChange: () -> Void = {}
  @ObservationIgnored private var health = ConnectionHealth()
  @ObservationIgnored private var hasNetwork = true
  @ObservationIgnored private var tasks: [Task<Void, Never>] = []

  func start() {
    guard tasks.isEmpty else { return }
    tasks = [
      Task { [weak self] in
        for await path in NWPathMonitor() {
          self?.networkChanged(isUp: path.status == .satisfied, cellular: path.isExpensive)
        }
      },
      Task { [weak self] in
        while !Task.isCancelled {
          guard let delay = await self?.checkAndDelay() else { return }
          try? await Task.sleep(for: .seconds(delay))
        }
      },
    ]
  }

  /// Checks now instead of waiting for the next scheduled attempt.
  func check() async {
    guard hasNetwork, let client else { return }
    let reached = await client.isReachable()
    guard hasNetwork, client.server.clientID == self.client?.server.clientID else { return }
    health.record(reached: reached)
    update()
  }

  private func checkAndDelay() async -> Double {
    await check()
    return health.isSettled ? 30 : 5
  }

  private func networkChanged(isUp: Bool, cellular: Bool) {
    usesCellular = cellular
    guard isUp != hasNetwork else { return }
    hasNetwork = isUp
    update()
    if isUp { Task { await check() } }
  }

  private func update() {
    let lost = !hasNetwork || health.isLost
    guard lost != isLost else { return }
    isLost = lost
    onChange()
  }
}

/// Needs two matching results in a row to change, so one slow reply doesn't flip the library.
struct ConnectionHealth {
  private(set) var isLost = false
  private var disagreements = 0
  var isSettled: Bool { disagreements == 0 && !isLost }

  mutating func record(reached: Bool) {
    guard reached == isLost else {
      disagreements = 0
      return
    }
    disagreements += 1
    if disagreements == 2 {
      isLost.toggle()
      disagreements = 0
    }
  }
}
