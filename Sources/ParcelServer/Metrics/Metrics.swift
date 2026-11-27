import Foundation

import struct os.OSAllocatedUnfairLock

private let processStart = Date()
private struct RequestKey: Hashable { let route: String, code: Int }
private let requestCounts = OSAllocatedUnfairLock<[RequestKey: Int]>(initialState: [:])

func recordRequest(route: String, code: Int) {
  requestCounts.withLock { $0[RequestKey(route: route, code: code), default: 0] += 1 }
}

// Prometheus metric types the exposition uses.
enum MetricType: String { case counter, gauge }
private func familyHeader(_ name: String, _ type: MetricType, _ help: String) -> [String] {
  ["# HELP \(name) \(help)", "# TYPE \(name) \(type.rawValue)"]
}

// Served even when the delivery gauges are not: a failed read must not blank the request,
// liveness, and web API series that explain it.
func runtimeMetrics() -> String {
  var lines: [String] = []
  lines += familyHeader(
    "process_start_time_seconds", .gauge,
    "Start time of the process since the Unix epoch; a change is a restart.")
  lines.append("process_start_time_seconds \(Int(processStart.timeIntervalSince1970))")
  lines += familyHeader(
    "parcel_http_requests_total", .counter,
    "HTTP requests answered, by route and status code.")
  let counts = requestCounts.withLock { $0 }
  for (key, count) in counts.sorted(by: {
    ($0.key.route, $0.key.code) < ($1.key.route, $1.key.code)
  }) {
    lines.append(
      "parcel_http_requests_total{route=\"\(metricEscape(key.route))\",code=\"\(key.code)\"} \(count)"
    )
  }
  lines += familyHeader(
    "parcel_main_actor_heartbeat_age_seconds", .gauge,
    "Seconds since the main actor last ran a watchdog heartbeat; the process exits past \(mainActorWatchdogLimit.components.seconds)."
  )
  lines.append(
    "parcel_main_actor_heartbeat_age_seconds \(mainActorHeartbeatAge() / .seconds(1))")
  lines += familyHeader(
    "parcel_database_up", .gauge,
    "1 when the last read of Parcel's local store succeeded; 0 also while Full Disk Access is missing."
  )
  lines.append("parcel_database_up \(localStoreUp() ? 1 : 0)")

  let web = webAPIMetrics()
  lines += familyHeader(
    "parcel_web_api_requests_total", .counter,
    "Requests sent to Parcel's web API, by endpoint and outcome; reads count against 20 an hour and adds against 20 a day."
  )
  for endpoint in WebEndpoint.allCases {
    for outcome in WebOutcome.allCases {
      lines.append(
        "parcel_web_api_requests_total{endpoint=\"\(endpoint.rawValue)\",outcome=\"\(outcome.rawValue)\"} \(web.requests[endpoint]?[outcome] ?? 0)"
      )
    }
  }
  lines += familyHeader(
    "parcel_app_refreshes_total", .counter,
    "Times the server brought Parcel forward to make it refresh, by outcome: refreshed, not_refreshed when Parcel recorded no refresh in time, or failed."
  )
  let refreshes = appRefreshMetrics()
  for outcome in AppRefreshOutcome.allCases {
    lines.append(
      "parcel_app_refreshes_total{outcome=\"\(outcome.rawValue)\"} \(refreshes[outcome] ?? 0)")
  }
  lines += familyHeader(
    "parcel_web_api_backoff_until_timestamp_seconds", .gauge,
    "When the server may call the endpoint again after Parcel refused it as rate limited, since the Unix epoch; 0 when not backing off."
  )
  for endpoint in [WebEndpoint.deliveries, .addDelivery] {
    let until = web.backoffUntil[endpoint].map { $0 > Date() ? Int($0.timeIntervalSince1970) : 0 }
    lines.append(
      "parcel_web_api_backoff_until_timestamp_seconds{endpoint=\"\(endpoint.rawValue)\"} \(until ?? 0)"
    )
  }
  return lines.joined(separator: "\n") + "\n"
}

func metricEscape(_ text: String) -> String {
  text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
    .replacingOccurrences(of: "\"", with: "\\\"")
}
actor MetricsCollector {
  private(set) var exposition: String?

  func run(interval: Duration) async {
    var failed = false
    var delay = interval
    while !Task.isCancelled {
      do {
        exposition = try await collectMetrics()
        if failed { serverLogger.info("Metrics collection recovered") }
        failed = false
        delay = interval
      } catch {
        logFailure("Metrics collection failed", error: error)
        exposition = nil
        // Retry after a minute, doubling toward the interval so a lasting failure stays quiet.
        delay = failed ? min(delay * 2, interval) : min(.seconds(60), interval)
        failed = true
      }
      do { try await Task.sleep(for: delay) } catch { return }
    }
  }
}

// Delivery gauges. Aggregates only: tracking numbers and descriptions never become labels.
// The name, labels, and label values of parcel_deliveries_count are a contract with
// existing dashboards and do not change.
func collectMetrics() async throws -> String {
  let now = Date()
  let data = try await currentDeliveries()
  var lines: [String] = []
  func family(_ name: String, _ help: String) { lines += familyHeader(name, .gauge, help) }
  family(
    "parcel_observation_timestamp_seconds",
    "When the delivery gauges were read, since the Unix epoch.")
  lines.append("parcel_observation_timestamp_seconds \(Int(now.timeIntervalSince1970))")
  if let updated = data.updatedAt {
    family(
      "parcel_last_update_timestamp_seconds",
      "How current the served copy is, since the Unix epoch: Parcel's last successful refresh of its local store, or when the web API was read."
    )
    lines.append("parcel_last_update_timestamp_seconds \(Int(updated.timeIntervalSince1970))")
  }
  if let modified = data.databaseModified {
    family(
      "parcel_database_modified_timestamp_seconds",
      "When Parcel last wrote its local store on this Mac, since the Unix epoch; it stops advancing when nothing changes, even while Parcel refreshes."
    )
    lines.append(
      "parcel_database_modified_timestamp_seconds \(Int(modified.timeIntervalSince1970))")
  }
  family("parcel_source", "1 for the copy the delivery gauges came from: local or web.")
  for source in DataSource.allCases {
    lines.append(
      "parcel_source{source=\"\(source.rawValue.lowercased())\"} \(data.source == source ? 1 : 0)")
  }
  family(
    "parcel_stale",
    "1 when no current copy could be had and the gauges come from an older one.")
  lines.append("parcel_stale \(data.stale ? 1 : 0)")

  var counts: [String: [String: Int]] = [:]
  var events: [String: Int] = [:]
  for delivery in data.deliveries {
    let status = delivery.status?.metricLabel ?? "unknown"
    counts[delivery.carrierCode, default: [:]][status, default: 0] += 1
    events[delivery.carrierCode, default: 0] += delivery.events.count
  }
  family(
    "parcel_deliveries_count",
    "Deliveries by carrier code and status. Every known status is emitted for each carrier with a delivery; unknown appears only for codes this server does not know."
  )
  for carrier in counts.keys.sorted() {
    let byStatus = counts[carrier]!
    for status in DeliveryStatus.allCases.map(\.metricLabel) {
      lines.append(
        "parcel_deliveries_count{carrier=\"\(metricEscape(carrier))\",status=\"\(status)\"} \(byStatus[status] ?? 0)"
      )
    }
    if let unknown = byStatus["unknown"] {
      lines.append(
        "parcel_deliveries_count{carrier=\"\(metricEscape(carrier))\",status=\"unknown\"} \(unknown)"
      )
    }
  }
  family("parcel_delivery_events", "Tracking events across the deliveries of each carrier.")
  for carrier in events.keys.sorted() {
    lines.append(
      "parcel_delivery_events{carrier=\"\(metricEscape(carrier))\"} \(events[carrier]!)")
  }
  if let usage = data.carrierUsage {
    family(
      "parcel_carrier_deliveries",
      "Deliveries Parcel has ever tracked with each carrier on this account, as Parcel counts them; from the local store only."
    )
    for carrier in usage.keys.sorted() {
      lines.append(
        "parcel_carrier_deliveries{carrier=\"\(metricEscape(carrier))\"} \(usage[carrier]!)")
    }
  }
  return lines.joined(separator: "\n") + "\n"
}
