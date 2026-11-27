import Foundation

import struct os.OSAllocatedUnfairLock

// Chooses which of Parcel's two copies a read serves.
//
// The local store comes first: it has every field the web API has but extraInformation, and
// more besides, costs no quota, and Parcel's widget refreshes it every ten minutes or so
// even with the app closed. The web API answers only when the store is missing, unreadable,
// or has not been refreshed within the stale window, and only when a key is configured.
// When neither copy is current, the newer one is served and marked stale.
//
// On a Mac where nothing refreshes Parcel, PARCEL_REFRESH_AFTER_SECONDS has the server
// make Parcel refresh once its last refresh is that old: in the background while the
// store is still current, and before answering once it is stale.

private let staleAfter = OSAllocatedUnfairLock<TimeInterval>(initialState: 3600)
private let refreshAfter = OSAllocatedUnfairLock<TimeInterval?>(initialState: nil)

// Called once at startup, before any read.
func configureStore(_ config: ServerConfig) {
  configureLocalStore(path: config.databasePath)
  staleAfter.withLock { $0 = config.staleAfter }
  refreshAfter.withLock { $0 = config.refreshAfter }
}

func currentDeliveries() async throws -> DeliveryData {
  let window = staleAfter.withLock { $0 }
  var local: Result<LocalData, Error>
  do { local = .success(try await currentLocalData()) } catch { local = .failure(error) }
  var now = Date()
  if let refresh = refreshAfter.withLock({ $0 }), let copy = try? local.get() {
    let updated = copy.lastUpdate ?? copy.modified
    let age = now.timeIntervalSince(updated)
    if age >= window {
      if await appRefresher.refresh(since: updated) {
        do { local = .success(try await currentLocalData()) } catch { local = .failure(error) }
        now = Date()
      }
    } else if age >= refresh {
      Task { _ = await appRefresher.refresh(since: updated) }
    }
  }
  let localCopy = try? local.get()
  let localUpdated = localCopy.map { $0.lastUpdate ?? $0.modified }
  let webConfigured = await webAPI.configured
  if let localCopy, let localUpdated {
    let current = now.timeIntervalSince(localUpdated) < window
    if current || !webConfigured {
      return await named(fromLocal(localCopy, updated: localUpdated, stale: !current))
    }
  }
  let web = await webAPI.deliveries()
  if let snapshot = web.snapshot, web.error == nil {
    return await named(fromWeb(snapshot, stale: false, databaseModified: localCopy?.modified))
  }
  // Neither copy is current: serve whichever is newer.
  switch (localCopy, web.snapshot) {
  case (let localCopy?, let snapshot?) where snapshot.fetched > localUpdated!:
    return await named(fromWeb(snapshot, stale: true, databaseModified: localCopy.modified))
  case (let localCopy?, _):
    return await named(fromLocal(localCopy, updated: localUpdated!, stale: true))
  case (nil, let snapshot?):
    return await named(fromWeb(snapshot, stale: true, databaseModified: nil))
  case (nil, nil):
    let localError: ServerError
    switch local {
    case .failure(let error as ServerError): localError = error
    case .failure(let error): localError = .internalError("\(error)")
    case .success: localError = .internalError("No delivery data")
    }
    // The web error decides the code: it says when trying again can help.
    guard let webError = web.error, webError.code != .unsupportedOperation else {
      throw localError
    }
    let sentence = localError.message.hasSuffix(".") ? localError.message : localError.message + "."
    throw ServerError(
      code: webError.code,
      message: "\(sentence) The web API fallback also failed: \(webError.message)")
  }
}

private func fromLocal(_ data: LocalData, updated: Date, stale: Bool) -> DeliveryData {
  DeliveryData(
    deliveries: data.deliveries, source: .local, updatedAt: updated, stale: stale,
    databaseModified: data.modified, carrierUsage: data.carrierUsage)
}
private func fromWeb(_ snapshot: WebSnapshot, stale: Bool, databaseModified: Date?)
  -> DeliveryData
{
  DeliveryData(
    deliveries: snapshot.deliveries, source: .web, updatedAt: snapshot.fetched, stale: stale,
    databaseModified: databaseModified, carrierUsage: nil)
}

// Fills in carrier names from Parcel's published list, when the server has it.
private func named(_ data: DeliveryData) async -> DeliveryData {
  guard let carriers = await webAPI.carriers() else { return data }
  let names = Dictionary(carriers.map { ($0.code, $0.name) }) { first, _ in first }
  return DeliveryData(
    deliveries: data.deliveries.map {
      var delivery = $0
      delivery.carrierName = names[delivery.carrierCode]
      return delivery
    }, source: data.source, updatedAt: data.updatedAt, stale: data.stale,
    databaseModified: data.databaseModified, carrierUsage: data.carrierUsage)
}
