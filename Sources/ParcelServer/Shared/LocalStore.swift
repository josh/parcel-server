import Foundation

import struct os.OSAllocatedUnfairLock

// Reads Parcel's local store without the app's help. Only Sendable records leave this
// file.
//
// The store has its own queue instead of the main actor, so a slow disk cannot stall the
// main-actor watchdog. It holds a few dozen rows and reads in milliseconds, so one snapshot
// serves requests until the files change or the snapshot grows old.
private let snapshotMaxAge: Duration = .seconds(300)
private let storeQueue = DispatchQueue(label: "parcel-server.store")

private let groupContainer =
  NSHomeDirectory() + "/Library/Group Containers/group.com.mr-brightside.myParcel"
let defaultDatabasePath = groupContainer + "/ParcelSwiftData.sqlite"
// Parcel's shared preferences, beside the store in the same group container. Parcel and its
// widget record each successful refresh there, including refreshes that change no rows and
// so leave the store's files untouched.
private func preferencesPath(database: String) -> String {
  URL(fileURLWithPath: database).deletingLastPathComponent()
    .appendingPathComponent("Library/Preferences/group.com.mr-brightside.myParcel.plist").path
}
private let lastUpdateKey = "LastSuccessfulUpdateDate"

// A file's size and modification time; Parcel changes one or both on every write.
private struct FileStamp: Equatable {
  let seconds, nanoseconds: Int
  let size: Int64
  var modified: Date {
    Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanoseconds) / 1e9)
  }
}
// The store, its write-ahead log where recent writes live until a checkpoint, and the
// preferences file that records refreshes.
private struct Signature: Equatable {
  let database: FileStamp
  let wal: FileStamp?
  let preferences: FileStamp?
}

// Everything read from the store.
struct LocalData: Sendable {
  let deliveries: [DeliveryRecord]
  let carrierUsage: [String: Int]
  // Parcel's last successful refresh, when its preferences say.
  let lastUpdate: Date?
  // The store's last write on this Mac.
  let modified: Date
}

// Touched only on storeQueue.
private final class StoreState: @unchecked Sendable {
  var snapshot: (data: LocalData, signature: Signature, loaded: ContinuousClock.Instant)?
}
private let state = StoreState()
private let databasePath = OSAllocatedUnfairLock(initialState: defaultDatabasePath)
// Whether the last read of the store succeeded, for parcel_database_up; nil before any.
private let lastReadSucceeded = OSAllocatedUnfairLock<Bool?>(initialState: nil)
func localStoreUp() -> Bool { lastReadSucceeded.withLock { $0 } ?? false }

// Sets the store to read; called once at startup, before any read.
func configureLocalStore(path: String) { databasePath.withLock { $0 = path } }

// The store's contents, from the snapshot when the files have not changed since it.
func currentLocalData() async throws -> LocalData {
  try await withCheckedThrowingContinuation { continuation in
    storeQueue.async {
      let result = Result { try autoreleasepool { try readStore() } }
      lastReadSucceeded.withLock { $0 = (try? result.get()) != nil }
      continuation.resume(with: result)
    }
  }
}

private func stamp(_ path: String) throws -> FileStamp? {
  var info = stat()
  guard stat(path, &info) == 0 else {
    let code = errno
    if code == ENOENT { return nil }
    if code == EPERM || code == EACCES { throw ServerError.notAuthorized(databaseAccessMessage) }
    throw ServerError.internalError(
      "The Parcel database could not be examined (\(String(cString: strerror(code))))")
  }
  return FileStamp(
    seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec,
    size: Int64(info.st_size))
}

private func readStore() throws -> LocalData {
  let path = databasePath.withLock { $0 }
  guard let database = try stamp(path) else {
    throw ServerError.notFound(
      "No Parcel database at \(path); open Parcel once on this Mac to create it")
  }
  let preferences = preferencesPath(database: path)
  // The preferences only date refreshes; a store without them is still served.
  let signature = Signature(
    database: database, wal: try stamp(path + "-wal"),
    preferences: try? stamp(preferences))
  if let snapshot = state.snapshot, snapshot.signature == signature,
    snapshot.loaded.duration(to: .now) < snapshotMaxAge
  {
    return snapshot.data
  }
  let started = ContinuousClock.now
  let data = try loadStore(
    path: path, lastUpdate: lastUpdate(preferences: preferences),
    modified: max(database.modified, signature.wal?.modified ?? .distantPast))
  state.snapshot = (data, signature, .now)
  serverLogger.debug(
    "Read database",
    metadata: [
      "deliveries": "\(data.deliveries.count)",
      "duration_ms": "\(started.duration(to: .now) / .milliseconds(1))",
    ])
  return data
}

// Parcel's last successful refresh, read from its preferences now rather than from the
// snapshot.
func currentLastUpdate() -> Date? {
  lastUpdate(preferences: preferencesPath(database: databasePath.withLock { $0 }))
}

private func lastUpdate(preferences: String) -> Date? {
  guard let data = FileManager.default.contents(atPath: preferences),
    let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
      as? [String: Any]
  else { return nil }
  return plist[lastUpdateKey] as? Date
}

// Core Data's table and column names. Columns come and go between Parcel versions, so the
// columns present are read on every load, and one this version of the store lacks reads as
// nil.
private struct Schema {
  let database: Database

  func columns(_ table: String) throws -> [String] {
    try database.rows("SELECT name FROM pragma_table_info('\(table)')").compactMap {
      $0.text("name")
    }
  }
  // The wanted columns the table has; no rows when the table is missing.
  func select(_ table: String, _ wanted: [String]) throws -> [Database.Row] {
    let present = Set(try columns(table))
    let names = wanted.filter(present.contains)
    guard !names.isEmpty else { return [] }
    return try database.rows("SELECT \(names.joined(separator: ", ")) FROM \(table)")
  }
}

private func loadStore(path: String, lastUpdate: Date?, modified: Date) throws -> LocalData {
  let database = try Database(path: path)
  // One read transaction, so every table is seen as of the same moment.
  _ = try database.rows("BEGIN")
  defer { _ = try? database.rows("COMMIT") }
  let schema = Schema(database: database)

  var events: [Int: [(sort: Int, record: EventRecord)]] = [:]
  let eventRows = try schema.select(
    "ZEVENT",
    [
      "ZDELIVERY", "ZSORTID", "ZSTATUSCODE", "ZTIMESTAMP", "ZACTIVITY", "ZADDITIONALACTIVITY",
      "ZDATE", "ZLOCATION", "ZPOSTCODE", "ZLOCATIONSEARCHED", "ZLOCATIONLATITUDE",
      "ZLOCATIONLONGITUDE",
    ])
  for row in eventRows {
    guard let delivery = row.int("ZDELIVERY") else { continue }
    // Coordinates are Parcel's geocoding of the location; unsearched events store 0, 0.
    let located = row.bool("ZLOCATIONSEARCHED") == true
    events[delivery, default: []].append(
      (
        row.int("ZSORTID") ?? 0,
        EventRecord(
          event: row.text("ZACTIVITY") ?? "", date: row.text("ZDATE") ?? "",
          location: row.text("ZLOCATION"), additional: row.text("ZADDITIONALACTIVITY"),
          occurredAt: row.date("ZTIMESTAMP"), statusCode: row.int("ZSTATUSCODE"),
          latitude: located ? row.double("ZLOCATIONLATITUDE") : nil,
          longitude: located ? row.double("ZLOCATIONLONGITUDE") : nil,
          postcode: row.text("ZPOSTCODE"))
      ))
  }

  let deliveryRows = try schema.select(
    "ZDELIVERY",
    [
      "Z_PK", "ZNAME", "ZNUMBER", "ZCARRIER", "ZSTATUSCODE", "ZDATEEXPECTED", "ZDATEEXPECTEDEND",
      "ZDATEUPDATED", "ZNEXTCARRIER", "ZNEXTNUMBER", "ZBEINGDELETED",
    ])
  let deliveries = deliveryRows.compactMap { row -> DeliveryRecord? in
    // A delivery the user deleted stays until Parcel's server confirms.
    guard row.bool("ZBEINGDELETED") != true, let key = row.int("Z_PK"),
      let number = row.text("ZNUMBER"), let carrier = row.text("ZCARRIER")
    else { return nil }
    return DeliveryRecord(
      description: row.text("ZNAME") ?? "", trackingNumber: number, carrierCode: carrier,
      carrierName: nil, statusCode: row.int("ZSTATUSCODE") ?? -1,
      expectedDate: row.date("ZDATEEXPECTED").map(wallClock),
      expectedDateEnd: row.date("ZDATEEXPECTEDEND").map(wallClock),
      expectedAt: nil, expectedEndAt: nil, updatedAt: row.date("ZDATEUPDATED"),
      nextCarrierCode: row.text("ZNEXTCARRIER"), nextTrackingNumber: row.text("ZNEXTNUMBER"),
      extraInformation: nil,
      // Parcel numbers events oldest first; the API and the app list them newest first.
      events: (events[key] ?? []).sorted { $0.sort > $1.sort }.map(\.record))
  }
  if deliveries.count != deliveryRows.count {
    serverLogger.debug(
      "Skipped deliveries", metadata: ["skipped": "\(deliveryRows.count - deliveries.count)"])
  }

  var usage: [String: Int] = [:]
  for row in try schema.select("ZCARRIERUSAGE", ["ZCARRIER", "ZCOUNT"]) {
    guard let carrier = row.text("ZCARRIER"), let count = row.int("ZCOUNT") else { continue }
    usage[carrier, default: 0] += count
  }
  return LocalData(
    deliveries: deliveries, carrierUsage: usage, lastUpdate: lastUpdate, modified: modified)
}
