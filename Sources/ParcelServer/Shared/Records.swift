import Foundation

// Codes are the client contract. GraphQL reports them in extensions.code and
// MCP in the error payload; the message is a sentence for people.
enum ErrorCode: String, Encodable, Sendable {
  case invalidArgument = "INVALID_ARGUMENT"
  case notFound = "NOT_FOUND"
  case forbidden = "FORBIDDEN"
  case notAuthorized = "NOT_AUTHORIZED"
  case unsupportedOperation = "UNSUPPORTED_OPERATION"
  case rateLimited = "RATE_LIMITED"
  case upstreamFailed = "UPSTREAM_FAILED"
  case internalError = "INTERNAL"
}
struct ServerError: Error, CustomStringConvertible, Sendable {
  let code: ErrorCode
  let message: String
  var description: String { message }
  static func invalidArgument(_ message: String) -> Self {
    .init(code: .invalidArgument, message: message)
  }
  static func notFound(_ message: String) -> Self { .init(code: .notFound, message: message) }
  static func forbidden(_ message: String) -> Self { .init(code: .forbidden, message: message) }
  static func notAuthorized(_ message: String) -> Self {
    .init(code: .notAuthorized, message: message)
  }
  static func unsupportedOperation(_ message: String) -> Self {
    .init(code: .unsupportedOperation, message: message)
  }
  static func rateLimited(_ message: String) -> Self {
    .init(code: .rateLimited, message: message)
  }
  static func upstreamFailed(_ message: String) -> Self {
    .init(code: .upstreamFailed, message: message)
  }
  static func internalError(_ message: String) -> Self {
    .init(code: .internalError, message: message)
  }
}

// Where a delivery stands, from Parcel's status code. Raw values are the API spelling;
// `metricLabel` is the status label of parcel_deliveries_count.
enum DeliveryStatus: String, CaseIterable, Codable, Sendable {
  case completed = "COMPLETED"
  case frozen = "FROZEN"
  case inTransit = "IN_TRANSIT"
  case awaitingPickup = "AWAITING_PICKUP"
  case outForDelivery = "OUT_FOR_DELIVERY"
  case notFound = "NOT_FOUND"
  case failedAttempt = "FAILED_ATTEMPT"
  case exception = "EXCEPTION"
  case infoReceived = "INFO_RECEIVED"

  // Parcel's codes are the case order, 0 through 8.
  init?(code: Int) {
    guard Self.allCases.indices.contains(code) else { return nil }
    self = Self.allCases[code]
  }
  var code: Int { Self.allCases.firstIndex(of: self)! }
  var metricLabel: String {
    switch self {
    case .completed: "completed"
    case .frozen: "frozen"
    case .inTransit: "in_transit"
    case .awaitingPickup: "expecting_pickup"
    case .outForDelivery: "out_for_delivery"
    case .notFound: "delivery_not_found"
    case .failedAttempt: "failed_delivery_attempt"
    case .exception: "delivery_exception"
    case .infoReceived: "received_information_but_not_received"
    }
  }
}

// Which of Parcel's two copies answered a read.
enum DataSource: String, CaseIterable, Encodable, Sendable {
  case local = "LOCAL"
  case web = "WEB"
}

// One tracking event, newest first within a delivery.
struct EventRecord: Encodable, Sendable {
  let event: String
  let date: String
  let location: String?
  let additional: String?
  // Read from the local store only.
  let occurredAt: Date?
  let statusCode: Int?
  let latitude, longitude: Double?
  let postcode: String?

  enum CodingKeys: String, CodingKey {
    case event, date, location, additional, occurredAt, statusCode, latitude, longitude, postcode
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(event, forKey: .event)
    try c.encode(date, forKey: .date)
    try c.encodeIfPresent(location, forKey: .location)
    try c.encodeIfPresent(additional, forKey: .additional)
    try c.encodeIfPresent(occurredAt.map(timestamp), forKey: .occurredAt)
    try c.encodeIfPresent(statusCode, forKey: .statusCode)
    try c.encodeIfPresent(latitude, forKey: .latitude)
    try c.encodeIfPresent(longitude, forKey: .longitude)
    try c.encodeIfPresent(postcode, forKey: .postcode)
  }
}

// One delivery, from either source. Fields one source lacks are nil.
struct DeliveryRecord: Encodable, Sendable {
  let description: String
  let trackingNumber: String
  let carrierCode: String
  var carrierName: String?
  let statusCode: Int
  let expectedDate, expectedDateEnd: String?
  // From the web API only, and only when the carrier gave a full date, time, and zone.
  let expectedAt, expectedEndAt: Date?
  // From the local store only.
  let updatedAt: Date?
  let nextCarrierCode, nextTrackingNumber: String?
  // From the web API only.
  let extraInformation: String?
  let events: [EventRecord]

  // The carrier code and tracking number are the only identity both sources share.
  var id: String { "\(carrierCode):\(trackingNumber)" }
  var status: DeliveryStatus? { DeliveryStatus(code: statusCode) }
  var active: Bool { status != .completed }

  enum CodingKeys: String, CodingKey {
    case id, description, trackingNumber, carrierCode, carrierName, status, statusCode,
      expectedDate
    case expectedDateEnd, expectedAt, expectedEndAt, updatedAt, nextCarrierCode,
      nextTrackingNumber
    case extraInformation, events
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(description, forKey: .description)
    try c.encode(trackingNumber, forKey: .trackingNumber)
    try c.encode(carrierCode, forKey: .carrierCode)
    try c.encodeIfPresent(carrierName, forKey: .carrierName)
    try c.encodeIfPresent(status, forKey: .status)
    try c.encode(statusCode, forKey: .statusCode)
    try c.encodeIfPresent(expectedDate, forKey: .expectedDate)
    try c.encodeIfPresent(expectedDateEnd, forKey: .expectedDateEnd)
    try c.encodeIfPresent(expectedAt.map(timestamp), forKey: .expectedAt)
    try c.encodeIfPresent(expectedEndAt.map(timestamp), forKey: .expectedEndAt)
    try c.encodeIfPresent(updatedAt.map(timestamp), forKey: .updatedAt)
    try c.encodeIfPresent(nextCarrierCode, forKey: .nextCarrierCode)
    try c.encodeIfPresent(nextTrackingNumber, forKey: .nextTrackingNumber)
    try c.encodeIfPresent(extraInformation, forKey: .extraInformation)
    try c.encode(events, forKey: .events)
  }
}

// A carrier from Parcel's published list.
struct CarrierRecord: Encodable, Sendable {
  let code: String
  let name: String
  enum CodingKeys: String, CodingKey { case code, name }
}

// What a read serves: the deliveries, which copy they came from, and how current it is.
struct DeliveryData: Sendable {
  let deliveries: [DeliveryRecord]
  let source: DataSource
  // Parcel's last successful refresh for the local store; the fetch time for the web API.
  let updatedAt: Date?
  // True when the copy served is older than the server would like and no fresher one
  // could be had.
  let stale: Bool
  // The store's last write on this Mac, when it could be read.
  let databaseModified: Date?
  // Parcel's lifetime count of deliveries per carrier; from the local store only.
  let carrierUsage: [String: Int]?

  func delivery(id: String) -> DeliveryRecord? { deliveries.first { $0.id == id } }
}

// Counts for one status.
struct StatusSummary: Encodable, Sendable {
  let status: DeliveryStatus?
  let statusCode: Int
  let deliveries: Int
  enum CodingKeys: String, CodingKey { case status, statusCode, deliveries }
}
struct DeliverySummary: Encodable, Sendable {
  let deliveries: Int
  let activeDeliveries: Int
  let statuses: [StatusSummary]
  let source: DataSource
  let updatedAt: Date?
  let stale: Bool
  let databaseModified: Date?

  init(_ data: DeliveryData) {
    deliveries = data.deliveries.count
    activeDeliveries = data.deliveries.filter(\.active).count
    statuses = Dictionary(grouping: data.deliveries, by: \.statusCode)
      .map { StatusSummary(status: DeliveryStatus(code: $0), statusCode: $0, deliveries: $1.count) }
      .sorted { $0.statusCode < $1.statusCode }
    source = data.source
    updatedAt = data.updatedAt
    stale = data.stale
    databaseModified = data.databaseModified
  }
  enum CodingKeys: String, CodingKey {
    case deliveries, activeDeliveries, statuses, source, updatedAt, stale, databaseModified
  }
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(deliveries, forKey: .deliveries)
    try c.encode(activeDeliveries, forKey: .activeDeliveries)
    try c.encode(statuses, forKey: .statuses)
    try c.encode(source, forKey: .source)
    try c.encodeIfPresent(updatedAt.map(timestamp), forKey: .updatedAt)
    try c.encode(stale, forKey: .stale)
    try c.encodeIfPresent(databaseModified.map(timestamp), forKey: .databaseModified)
  }
}
