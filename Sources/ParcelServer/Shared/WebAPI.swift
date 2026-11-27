import Foundation
import Logging

import struct os.OSAllocatedUnfairLock

// Parcel's public web API: the deliveries list, adding a delivery, and the carrier list.
//
// A key allows 20 reads an hour and 20 adds a day, shared with anything else using it, and
// Parcel answers HTTP 429 past the limit, sometimes well before the documented rate. The
// client therefore reads at most once per cache lifetime, persists what it fetched and when
// it was refused so a restart spends nothing, and treats a refusal as binding until it
// lapses. Without a key file it makes no network request at all.

// What the counters and back-off gauges are labelled with.
enum WebEndpoint: String, CaseIterable, Sendable {
  case deliveries
  case addDelivery = "add_delivery"
  case carriers
}
enum WebOutcome: String, CaseIterable, Sendable {
  case ok
  case rateLimited = "rate_limited"
  case unauthorized
  case error
}

private struct WebMetricsState {
  var requests: [WebEndpoint: [WebOutcome: Int]] = [:]
  var backoffUntil: [WebEndpoint: Date] = [:]
}
private let webMetricsState = OSAllocatedUnfairLock(initialState: WebMetricsState())
// Requests sent, by endpoint and outcome, and when each back-off ends.
func webAPIMetrics() -> (
  requests: [WebEndpoint: [WebOutcome: Int]], backoffUntil: [WebEndpoint: Date]
) {
  webMetricsState.withLock { ($0.requests, $0.backoffUntil) }
}
private func count(_ endpoint: WebEndpoint, _ outcome: WebOutcome) {
  webMetricsState.withLock { $0.requests[endpoint, default: [:]][outcome, default: 0] += 1 }
}

// A deliveries list from the web API and when it was fetched.
struct WebSnapshot: Sendable {
  let deliveries: [DeliveryRecord]
  let fetched: Date
}
// The last good list, which may be old, and why no fresh one was fetched; error is nil when
// the snapshot is fresh.
struct WebRead: Sendable {
  let snapshot: WebSnapshot?
  let error: ServerError?
}

private let readCacheLifetime: TimeInterval = 300
private let readFailureLifetime: TimeInterval = 300
private let defaultReadBackoff: TimeInterval = 300
private let maxReadBackoff: TimeInterval = 3600
private let defaultAddBackoff: TimeInterval = 3600
private let carriersLifetime: TimeInterval = 86400
private let carriersFailureLifetime: TimeInterval = 3600
private let maxRetryAfter: TimeInterval = 86400

// How a response was judged.
private enum Classified {
  case ok(Data)
  case rateLimited(retryAfter: TimeInterval?)
  case unauthorized(String)
  case failed(String)
}

// The envelope every API response shares.
private struct Envelope: Decodable {
  let success: Bool?
  let errorMessage: String?
}
private struct DeliveriesResponse: Decodable {
  let deliveries: [APIDelivery]?
}
private struct APIDelivery: Decodable {
  let carrierCode: String
  let description: String?
  let statusCode: Int
  let trackingNumber: String
  let events: [APIEvent]?
  let extraInformation: String?
  let dateExpected, dateExpectedEnd: String?
  let timestampExpected, timestampExpectedEnd: Double?
}
private struct APIEvent: Decodable {
  let event: String?
  let date: String?
  let location: String?
  let additional: String?
}
private struct APICarrier: Decodable {
  let name: String
}
private struct AddDeliveryBody: Encodable {
  let trackingNumber, carrierCode, description: String
  let language: String?
  let sendPushConfirmation: Bool?
  let postcode, email: String?
}

private func snakeDecoder() -> JSONDecoder {
  let decoder = JSONDecoder()
  decoder.keyDecodingStrategy = .convertFromSnakeCase
  return decoder
}

// The docs do not say whether expected timestamps are seconds or milliseconds; a value
// past the year 5138 in seconds is taken as milliseconds.
private func epoch(_ value: Double?) -> Date? {
  guard let value, value > 0 else { return nil }
  return Date(timeIntervalSince1970: value > 1e11 ? value / 1000 : value)
}

private func record(_ delivery: APIDelivery) -> DeliveryRecord {
  DeliveryRecord(
    description: delivery.description ?? "", trackingNumber: delivery.trackingNumber,
    carrierCode: delivery.carrierCode, carrierName: nil, statusCode: delivery.statusCode,
    expectedDate: delivery.dateExpected, expectedDateEnd: delivery.dateExpectedEnd,
    expectedAt: epoch(delivery.timestampExpected),
    expectedEndAt: epoch(delivery.timestampExpectedEnd), updatedAt: nil, nextCarrierCode: nil,
    nextTrackingNumber: nil, extraInformation: delivery.extraInformation,
    events: (delivery.events ?? []).map {
      EventRecord(
        event: $0.event ?? "", date: $0.date ?? "", location: $0.location,
        additional: $0.additional, occurredAt: nil, statusCode: nil, latitude: nil,
        longitude: nil, postcode: nil)
    })
}

private func parseDeliveries(_ data: Data) throws -> [DeliveryRecord] {
  guard let deliveries = try snakeDecoder().decode(DeliveriesResponse.self, from: data).deliveries
  else { throw ServerError.upstreamFailed("Parcel's deliveries response had no deliveries") }
  return deliveries.map(record)
}
private func parseCarriers(_ data: Data) throws -> [CarrierRecord] {
  try JSONDecoder().decode([String: APICarrier].self, from: data)
    .map { CarrierRecord(code: $0.key, name: $0.value.name) }
    .sorted { ($0.name.lowercased(), $0.code) < ($1.name.lowercased(), $1.code) }
}

// Seconds from a Retry-After header, given as seconds or as an HTTP-date.
private func retryAfter(_ response: HTTPURLResponse, now: Date) -> TimeInterval? {
  guard
    let value = response.value(forHTTPHeaderField: "Retry-After")?
      .trimmingCharacters(in: .whitespaces)
  else { return nil }
  let seconds = Int(value).map(TimeInterval.init) ?? parseHTTPDate(value)?.timeIntervalSince(now)
  return seconds.map { min(max($0, 1), maxRetryAfter) }
}

// The status code decides first. A body that says it failed is read for a rate-limit or
// key message, in case Parcel ever signals those in the body instead.
private func classify(_ data: Data, _ response: HTTPURLResponse, now: Date) -> Classified {
  let status = response.statusCode
  let envelope = try? snakeDecoder().decode(Envelope.self, from: data)
  let message = envelope?.errorMessage
  if status == 429 { return .rateLimited(retryAfter: retryAfter(response, now: now)) }
  if status == 401 || status == 403 {
    return .unauthorized(message ?? "HTTP \(status)")
  }
  if envelope?.success == false || !(200..<300).contains(status) {
    let text = message ?? "HTTP \(status)"
    let lowered = text.lowercased()
    if lowered.contains("rate limit") || lowered.contains("too many") {
      return .rateLimited(retryAfter: retryAfter(response, now: now))
    }
    if lowered.contains("api key") || lowered.contains("api-key") {
      return .unauthorized(text)
    }
    return .failed(text)
  }
  guard envelope?.success == true else {
    return .failed("HTTP \(status) without a JSON success flag")
  }
  return .ok(data)
}

// What survives a restart: the refusals still in force.
private struct PersistedState: Codable {
  var readBackoffUntil: Date?
  var readRefusals = 0
  var addBackoffUntil: Date?
}

actor WebAPI {
  private var baseURL = "https://api.parcel.app/external"
  private var keyFile: String?
  private var cacheDirectory: URL?
  private var snapshot: WebSnapshot?
  private var persisted = PersistedState()
  private var readFailure: (at: Date, error: ServerError)?
  private var pendingRead: Task<WebRead, Never>?
  private var carrierList: (carriers: [CarrierRecord], fetched: Date)?
  private var carriersFailedAt: Date?
  private var pendingCarriers: Task<[CarrierRecord]?, Never>?
  private let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 30
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.httpAdditionalHeaders = ["User-Agent": "parcel-server"]
    return URLSession(configuration: configuration)
  }()

  var configured: Bool { keyFile != nil }

  // Called once at startup; restores what an earlier run fetched and the refusals still in
  // force.
  func configure(_ config: ServerConfig) {
    baseURL = config.apiURL.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    keyFile = config.apiKeyFile
    guard keyFile != nil else { return }
    let directory = URL(fileURLWithPath: config.cacheDirectory, isDirectory: true)
    cacheDirectory = directory
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    } catch {
      logFailure("Web API cache directory could not be created", error: error)
    }
    if let data = try? Data(contentsOf: file(.state)),
      let state = try? JSONDecoder().decode(PersistedState.self, from: data)
    {
      persisted = state
    }
    if let (data, fetched) = cached(.deliveries), let deliveries = try? parseDeliveries(data) {
      snapshot = WebSnapshot(deliveries: deliveries, fetched: fetched)
    }
    if let (data, fetched) = cached(.carriers), let carriers = try? parseCarriers(data) {
      carrierList = (carriers, fetched)
    }
    publishBackoff()
  }

  // The deliveries list: the cached copy while it is fresh, otherwise one request, unless a
  // refusal or a recent failure is still in force.
  func deliveries() async -> WebRead {
    guard keyFile != nil else {
      return WebRead(snapshot: nil, error: .unsupportedOperation(noKeyMessage))
    }
    let now = Date()
    if let snapshot, now.timeIntervalSince(snapshot.fetched) < readCacheLifetime {
      return WebRead(snapshot: snapshot, error: nil)
    }
    if let until = persisted.readBackoffUntil, until > now {
      return WebRead(snapshot: snapshot, error: rateLimitedError(until))
    }
    if let failure = readFailure, now.timeIntervalSince(failure.at) < readFailureLifetime {
      return WebRead(snapshot: snapshot, error: failure.error)
    }
    if let pendingRead { return await pendingRead.value }
    let task = Task { await fetchDeliveries() }
    pendingRead = task
    let read = await task.value
    pendingRead = nil
    return read
  }

  private func fetchDeliveries() async -> WebRead {
    let key: String
    do { key = try readKey() } catch {
      return WebRead(snapshot: snapshot, error: error as? ServerError)
    }
    var request = URLRequest(url: URL(string: baseURL + "/deliveries/?filter_mode=recent")!)
    request.setValue(key, forHTTPHeaderField: "api-key")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let now = Date()
    switch await send(request, endpoint: .deliveries) {
    case .ok(let data):
      do {
        let deliveries = try parseDeliveries(data)
        snapshot = WebSnapshot(deliveries: deliveries, fetched: now)
        readFailure = nil
        persisted.readBackoffUntil = nil
        persisted.readRefusals = 0
        save(data, as: .deliveries)
        savePersisted()
        return WebRead(snapshot: snapshot, error: nil)
      } catch {
        let failure = ServerError.upstreamFailed(
          "Parcel's deliveries response could not be read (\(error))")
        readFailure = (now, failure)
        return WebRead(snapshot: snapshot, error: failure)
      }
    case .rateLimited(let header):
      persisted.readRefusals += 1
      // A stated wait is honored as given; otherwise the wait doubles with each refusal in
      // a row, from five minutes to an hour.
      let wait =
        header
        ?? min(defaultReadBackoff * pow(2, Double(persisted.readRefusals - 1)), maxReadBackoff)
      let until = now.addingTimeInterval(wait)
      persisted.readBackoffUntil = until
      savePersisted()
      logRefusal(.deliveries, retryAfter: header, wait: wait)
      return WebRead(snapshot: snapshot, error: rateLimitedError(until))
    case .unauthorized(let message):
      let failure = ServerError.notAuthorized(unauthorizedMessage(message))
      readFailure = (now, failure)
      serverLogger.notice("Parcel web API rejected the key", metadata: ["error": "\(message)"])
      return WebRead(snapshot: snapshot, error: failure)
    case .failed(let message):
      let failure = ServerError.upstreamFailed("Parcel's web API failed: \(message)")
      readFailure = (now, failure)
      serverLogger.notice("Parcel web API read failed", metadata: ["error": "\(message)"])
      return WebRead(snapshot: snapshot, error: failure)
    }
  }

  // Adds one delivery. Never retried: a failed add still counts against the daily quota, and
  // one that timed out may have been added.
  func addDelivery(_ input: DeliveryInput) async throws {
    guard keyFile != nil else { throw ServerError.unsupportedOperation(noKeyMessage) }
    if let until = persisted.addBackoffUntil, until > Date() {
      throw ServerError.rateLimited(
        "Parcel refused the last add as rate limited; adds resume after \(timestamp(until))")
    }
    guard let carriers = await carriers() else {
      throw ServerError.upstreamFailed(
        "Parcel's carrier list could not be fetched to check the carrier code; try again later")
    }
    guard carriers.contains(where: { $0.code == input.carrierCode }) else {
      throw ServerError.invalidArgument(
        "Unknown carrier code \(input.carrierCode); search the carriers for the right one")
    }
    let key = try readKey()
    var request = URLRequest(url: URL(string: baseURL + "/add-delivery/")!)
    request.httpMethod = "POST"
    request.setValue(key, forHTTPHeaderField: "api-key")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let encoder = JSONEncoder()
    encoder.keyEncodingStrategy = .convertToSnakeCase
    request.httpBody = try encoder.encode(
      AddDeliveryBody(
        trackingNumber: input.trackingNumber, carrierCode: input.carrierCode,
        description: input.description, language: input.language,
        sendPushConfirmation: input.sendPushConfirmation, postcode: input.postcode,
        email: input.email))
    switch await send(request, endpoint: .addDelivery) {
    case .ok: return
    case .rateLimited(let header):
      let wait = header ?? defaultAddBackoff
      let until = Date().addingTimeInterval(wait)
      persisted.addBackoffUntil = until
      savePersisted()
      logRefusal(.addDelivery, retryAfter: header, wait: wait)
      throw ServerError.rateLimited(
        "Parcel refused the add as rate limited; adds resume after \(timestamp(until))")
    case .unauthorized(let message):
      throw ServerError.notAuthorized(unauthorizedMessage(message))
    case .failed(let message):
      throw ServerError.upstreamFailed(
        "Parcel did not add the delivery: \(message). Check Parcel before trying again; a failed add still counts against the daily limit."
      )
    }
  }

  // Parcel's published carriers, refreshed daily; the last good list when a refresh fails.
  func carriers() async -> [CarrierRecord]? {
    guard keyFile != nil else { return nil }
    let now = Date()
    if let carrierList, now.timeIntervalSince(carrierList.fetched) < carriersLifetime {
      return carrierList.carriers
    }
    if let carriersFailedAt, now.timeIntervalSince(carriersFailedAt) < carriersFailureLifetime {
      return carrierList?.carriers
    }
    if let pendingCarriers { return await pendingCarriers.value }
    let task = Task { await fetchCarriers() }
    pendingCarriers = task
    let carriers = await task.value
    pendingCarriers = nil
    return carriers
  }

  private func fetchCarriers() async -> [CarrierRecord]? {
    let now = Date()
    var request = URLRequest(url: URL(string: baseURL + "/supported_carriers.json")!)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let response: (Data, URLResponse)
    do {
      response = try await session.data(for: request)
    } catch {
      count(.carriers, .error)
      carriersFailedAt = now
      serverLogger.notice(
        "Parcel carrier list fetch failed", metadata: ["error": "\(error.localizedDescription)"])
      return carrierList?.carriers
    }
    let status = (response.1 as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status), let carriers = try? parseCarriers(response.0),
      !carriers.isEmpty
    else {
      count(.carriers, status == 429 ? .rateLimited : .error)
      carriersFailedAt = now
      serverLogger.notice("Parcel carrier list fetch failed", metadata: ["status": "\(status)"])
      return carrierList?.carriers
    }
    count(.carriers, .ok)
    carriersFailedAt = nil
    carrierList = (carriers, now)
    save(response.0, as: .carriers)
    return carriers
  }

  // Sends one request and classifies the answer; a transport failure is a failure.
  private func send(_ request: URLRequest, endpoint: WebEndpoint) async -> Classified {
    let classified: Classified
    do {
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else {
        count(endpoint, .error)
        return .failed("not an HTTP response")
      }
      classified = classify(data, http, now: Date())
    } catch {
      classified = .failed(error.localizedDescription)
    }
    switch classified {
    case .ok: count(endpoint, .ok)
    case .rateLimited: count(endpoint, .rateLimited)
    case .unauthorized: count(endpoint, .unauthorized)
    case .failed: count(endpoint, .error)
    }
    return classified
  }

  private func readKey() throws -> String {
    guard let keyFile else { throw ServerError.unsupportedOperation(noKeyMessage) }
    guard let data = FileManager.default.contents(atPath: keyFile) else {
      throw ServerError.notAuthorized(
        "\(ConfigVariable.apiKeyFile.rawValue) names a file this server cannot read")
    }
    let key = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty else {
      throw ServerError.notAuthorized("\(ConfigVariable.apiKeyFile.rawValue) names an empty file")
    }
    return key
  }

  private func rateLimitedError(_ until: Date) -> ServerError {
    .rateLimited(
      "Parcel's web API refused the last read as rate limited; the server will not read it again before \(timestamp(until))"
    )
  }
  private func unauthorizedMessage(_ message: String) -> String {
    "Parcel's web API rejected the key in \(ConfigVariable.apiKeyFile.rawValue) (\(message))"
  }
  private var noKeyMessage: String {
    "The web API is not configured; set \(ConfigVariable.apiKeyFile.rawValue)"
  }

  private func logRefusal(_ endpoint: WebEndpoint, retryAfter: TimeInterval?, wait: TimeInterval) {
    publishBackoff()
    var metadata: [String: Logger.MetadataValue] = [
      "endpoint": "\(endpoint.rawValue)",
      "retry_after": "\(retryAfter.map { String(Int($0)) } ?? "none")",
      "backoff_seconds": "\(Int(wait))",
    ]
    if endpoint == .deliveries { metadata["refusals"] = "\(persisted.readRefusals)" }
    serverLogger.notice("Parcel web API rate limited", metadata: metadata)
  }
  private func publishBackoff() {
    let state = persisted
    webMetricsState.withLock {
      $0.backoffUntil[.deliveries] = state.readBackoffUntil
      $0.backoffUntil[.addDelivery] = state.addBackoffUntil
    }
  }

  // The cache files: what was fetched, with the fetch time as the file's modification time,
  // and the refusals in force.
  private enum CacheFile: String {
    case state = "state.json"
    case deliveries = "deliveries.json"
    case carriers = "carriers.json"
  }
  private func file(_ name: CacheFile) -> URL {
    (cacheDirectory ?? URL(fileURLWithPath: "/nonexistent")).appendingPathComponent(name.rawValue)
  }
  private func cached(_ name: CacheFile) -> (Data, Date)? {
    let url = file(name)
    guard let data = try? Data(contentsOf: url),
      let modified = try? FileManager.default.attributesOfItem(atPath: url.path)[
        .modificationDate] as? Date
    else { return nil }
    return (data, modified)
  }
  private func savePersisted() {
    publishBackoff()
    if let data = try? JSONEncoder().encode(persisted) { save(data, as: .state) }
  }
  // Written beside the target and renamed over it, readable by this user only: the list
  // holds tracking numbers.
  private func save(_ data: Data, as name: CacheFile) {
    guard cacheDirectory != nil else { return }
    let target = file(name)
    let temporary = target.appendingPathExtension("tmp")
    guard
      FileManager.default.createFile(
        atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]),
      rename(temporary.path, target.path) == 0
    else {
      serverLogger.warning("Web API cache write failed", metadata: ["file": "\(name.rawValue)"])
      return
    }
  }
}

let webAPI = WebAPI()
