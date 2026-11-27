# parcel-server

A Swift HTTP server for the deliveries in [Parcel](https://parcelapp.net) on macOS,
through GraphQL and MCP, with Prometheus metrics for delivery counts. It reads
Parcel's local store directly and never writes to it, falls back to Parcel's web
API when the store is not current, and adds deliveries through that API.

| Endpoint        | Documentation                                             |
| --------------- | --------------------------------------------------------- |
| `POST /graphql` | [GraphQL](docs/GRAPHQL.md), [schema](docs/parcel.graphql) |
| `POST /mcp`     | [MCP](docs/MCP.md), [tool catalog](docs/mcp-tools.json)   |
| `GET /metrics`  | [Metrics](docs/METRICS.md), [example](docs/metrics.prom)  |

## Running

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.github.josh.parcel-server</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/local/bin/parcel-server</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PARCEL_API_KEY_FILE</key>
    <string>/Users/you/Library/Application Support/parcel-server/api-key</string>
  </dict>
  <key>Sockets</key>
  <dict>
    <key>Listeners</key>
    <dict>
      <key>SockPathName</key>
      <string>/Users/you/Library/Application Support/parcel-server/server.sock</string>
      <key>SockPathMode</key>
      <integer>384</integer>
    </dict>
  </dict>
</dict>
</plist>
```

The API key is optional; without it the server reads only the local store and
makes no network requests. See [Server](docs/SERVER.md) for setup, the macOS grant
it needs, sockets, and configuration.
