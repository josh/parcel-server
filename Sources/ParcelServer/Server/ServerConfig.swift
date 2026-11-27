import Foundation
import Logging

// Environment variables the launchd plist sets in EnvironmentVariables.
enum ConfigVariable: String, CaseIterable {
  case tailscaleAppCapability = "PARCEL_TAILSCALE_APP_CAPABILITY"
  case allowedOrigins = "PARCEL_ALLOWED_ORIGINS"
  case exitWhenIdleSeconds = "PARCEL_EXIT_WHEN_IDLE_SECONDS"
  case logLevel = "PARCEL_LOG_LEVEL"
  case metricsIntervalSeconds = "PARCEL_METRICS_INTERVAL_SECONDS"
  case databasePath = "PARCEL_DATABASE_PATH"
  case staleAfterSeconds = "PARCEL_STALE_AFTER_SECONDS"
  case refreshAfterSeconds = "PARCEL_REFRESH_AFTER_SECONDS"
  case apiKeyFile = "PARCEL_API_KEY_FILE"
  case apiURL = "PARCEL_API_URL"
  case cacheDirectory = "PARCEL_CACHE_DIRECTORY"
}

// Server configuration, read once at startup. An invalid value stops the server; other
// environment variables are ignored.
struct ServerConfig: Sendable {
  var tailscaleAppCapability: String?
  var allowedOrigins: [String] = []
  var exitWhenIdle: Duration?
  var logLevel: Logger.Level = .info
  var metricsInterval: Duration = .seconds(600)
  // Parcel's own store unless a copy is named, which is how the server is developed.
  var databasePath = defaultDatabasePath
  // How long after Parcel's last successful refresh the store still counts as current.
  var staleAfter: TimeInterval = 3600
  // When set, how long after Parcel's last refresh the server brings Parcel forward to make
  // it refresh. Off by default: it takes focus, so it suits a Mac nobody sits at.
  var refreshAfter: TimeInterval?
  // The web API key, read on every call so a rotated key needs no restart. Without one the
  // server reads only the local store and cannot add deliveries.
  var apiKeyFile: String?
  var apiURL = URL(string: "https://api.parcel.app/external")!
  var cacheDirectory = NSHomeDirectory() + "/Library/Caches/parcel-server"

  init(environment: [String: String]) throws {
    for variable in ConfigVariable.allCases {
      guard let value = environment[variable.rawValue] else { continue }
      switch variable {
      case .tailscaleAppCapability:
        let parts = value.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty,
          !value.contains(where: { $0.isWhitespace })
        else { throw invalid(variable, "must be a domain/path capability name") }
        tailscaleAppCapability = value
      case .allowedOrigins:
        allowedOrigins = try value.split(separator: " ").map { try origin(String($0)) }
      case .exitWhenIdleSeconds:
        guard let seconds = Int(value), (1...86400).contains(seconds) else {
          throw invalid(variable, "must be between 1 and 86400 seconds")
        }
        exitWhenIdle = .seconds(seconds)
      case .logLevel:
        guard let level = Logger.Level(rawValue: value) else {
          throw invalid(
            variable, "must be trace, debug, info, notice, warning, error, or critical")
        }
        logLevel = level
      case .metricsIntervalSeconds:
        guard let seconds = Int(value), (1...604800).contains(seconds) else {
          throw invalid(variable, "must be between 1 and 604800 seconds")
        }
        metricsInterval = .seconds(seconds)
      case .databasePath:
        guard value.hasPrefix("/") else { throw invalid(variable, "must be an absolute path") }
        databasePath = value
      case .staleAfterSeconds:
        guard let seconds = Int(value), (60...604800).contains(seconds) else {
          throw invalid(variable, "must be between 60 and 604800 seconds")
        }
        staleAfter = TimeInterval(seconds)
      case .refreshAfterSeconds:
        guard let seconds = Int(value), (60...604800).contains(seconds) else {
          throw invalid(variable, "must be between 60 and 604800 seconds")
        }
        refreshAfter = TimeInterval(seconds)
      case .apiKeyFile:
        guard value.hasPrefix("/") else { throw invalid(variable, "must be an absolute path") }
        apiKeyFile = value
      case .apiURL:
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme ?? ""),
          url.host?.isEmpty == false, url.query == nil, url.fragment == nil
        else { throw invalid(variable, "must be an http or https URL without a query") }
        apiURL = url
      case .cacheDirectory:
        guard value.hasPrefix("/") else { throw invalid(variable, "must be an absolute path") }
        cacheDirectory = value
      }
    }
    if let refreshAfter, refreshAfter >= staleAfter {
      throw invalid(
        .refreshAfterSeconds, "must be less than \(ConfigVariable.staleAfterSeconds.rawValue)")
    }
  }
}

private func invalid(_ variable: ConfigVariable, _ rule: String) -> ServerError {
  .internalError("\(variable.rawValue) \(rule)")
}

// Normalizes one allowed browser origin to scheme://host[:port], dropping a default port.
private func origin(_ value: String) throws -> String {
  guard let url = URL(string: value),
    let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
    let host = url.host?.lowercased(), !host.isEmpty,
    url.path.isEmpty, url.query == nil, url.fragment == nil,
    url.user == nil, url.password == nil,
    let components = URLComponents(string: value),
    components.percentEncodedPath.isEmpty
  else {
    throw invalid(
      .allowedOrigins,
      "entries must be http://host[:port] or https://host[:port], without a path, query, or fragment"
    )
  }
  let defaultPort = scheme == "https" ? 443 : 80
  let port = url.port.flatMap { $0 == defaultPort ? nil : ":\($0)" } ?? ""
  return "\(scheme)://\(host)\(port)"
}
