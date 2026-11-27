import AppKit
import Foundation

import struct os.OSAllocatedUnfairLock

// Makes Parcel refresh its deliveries on a Mac where nothing else does.
//
// Parcel refreshes when it launches or becomes the active app, and not while it is
// hidden or in the background, so on a Mac without its widget the store goes stale.
// When PARCEL_REFRESH_AFTER_SECONDS is set, the server brings Parcel forward, waits for
// Parcel to record the refresh in its preferences, and hides it again. AppKit does this
// without Apple events, so it needs no Automation grant. Bringing an app forward takes
// focus, which is why it is off unless configured.

private let parcelBundleID = "com.mr-brightside.myParcel"
private let refreshWait: Duration = .seconds(30)
// An attempt is not repeated sooner, so a refresh that never lands cannot keep pulling
// Parcel forward.
private let minimumGap: TimeInterval = 300

enum AppRefreshOutcome: String, CaseIterable, Sendable {
  case refreshed
  case notRefreshed = "not_refreshed"
  case failed
}
private let refreshCounts = OSAllocatedUnfairLock<[AppRefreshOutcome: Int]>(initialState: [:])
// Refresh attempts by outcome, for parcel_app_refreshes_total.
func appRefreshMetrics() -> [AppRefreshOutcome: Int] { refreshCounts.withLock { $0 } }

// Brings Parcel forward, launching it when it is not running. Returns whether it was
// already showing, in which case it is left showing afterward.
@MainActor
private func activateParcel() async throws -> Bool {
  if let app = NSRunningApplication.runningApplications(withBundleIdentifier: parcelBundleID)
    .first
  {
    let showing = !app.isHidden
    guard app.activate(options: [.activateAllWindows]) else {
      throw ServerError.unsupportedOperation("macOS refused to bring Parcel forward")
    }
    return showing
  }
  guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: parcelBundleID)
  else { throw ServerError.notFound("Parcel is not installed on this Mac") }
  let configuration = NSWorkspace.OpenConfiguration()
  configuration.activates = true
  configuration.addsToRecentItems = false
  _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
  return false
}

@MainActor
private func hideParcel() {
  NSRunningApplication.runningApplications(withBundleIdentifier: parcelBundleID).first?.hide()
}

// One refresh at a time; callers that arrive during an attempt share its result.
actor AppRefresher {
  private var pending: Task<Bool, Never>?
  private var lastAttempt: Date?

  // Asks Parcel to refresh; true once Parcel records a refresh newer than `since`.
  func refresh(since: Date) async -> Bool {
    if let pending { return await pending.value }
    if let lastAttempt, Date().timeIntervalSince(lastAttempt) < minimumGap { return false }
    lastAttempt = Date()
    let task = Task { await performRefresh(since: since) }
    pending = task
    let refreshed = await task.value
    pending = nil
    return refreshed
  }
}
let appRefresher = AppRefresher()

private func performRefresh(since: Date) async -> Bool {
  let showing: Bool
  do {
    showing = try await activateParcel()
  } catch {
    refreshCounts.withLock { $0[.failed, default: 0] += 1 }
    logFailure("Parcel refresh failed", error: error)
    return false
  }
  // Polling sleeps between reads, so the main actor is free while Parcel works.
  let clock = ContinuousClock()
  let end = clock.now + refreshWait
  var latest: Date?
  while clock.now < end {
    try? await clock.sleep(for: .seconds(1))
    latest = currentLastUpdate()
    if let latest, latest > since { break }
  }
  if !showing { await hideParcel() }
  let refreshed = latest.map { $0 > since } ?? false
  refreshCounts.withLock { $0[refreshed ? .refreshed : .notRefreshed, default: 0] += 1 }
  if refreshed {
    serverLogger.info("Parcel refreshed", metadata: ["last_update": "\(timestamp(latest!))"])
  } else {
    serverLogger.notice(
      "Parcel did not record a refresh",
      metadata: ["wait_seconds": "\(refreshWait.components.seconds)"])
  }
  return refreshed
}
