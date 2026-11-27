# Server

Requires macOS 14+. Serves `POST /graphql`, `POST /mcp`, and `GET /metrics`.
`swift build -c release` produces `.build/release/parcel-server`.

## Setup

launchd owns the sockets and starts the server on connection, including after
exit. Direct launch is refused. Use absolute executable/socket paths (`~` is not
expanded); Unix socket paths have a 104-byte limit. Adjust this LaunchAgent to
the installed binary and user, and create its socket directory:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.github.josh.parcel-server</string>
  <key>ProgramArguments</key>
  <array><string>/usr/local/bin/parcel-server</string></array>
  <key>EnvironmentVariables</key><dict>
    <key>PARCEL_API_KEY_FILE</key><string>/Users/you/Library/Application Support/parcel-server/api-key</string>
  </dict>
  <key>Sockets</key><dict>
    <key>Listeners</key><dict>
      <key>SockPathName</key><string>/Users/you/Library/Application Support/parcel-server/server.sock</string>
      <key>SockPathMode</key><integer>384</integer>
    </dict>
  </dict>
</dict></plist>
```

Save as `~/Library/LaunchAgents/com.github.josh.parcel-server.plist`, then load:

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.github.josh.parcel-server.plist
```

## Access to Parcel's data

Parcel keeps its store in its app group container:

```
~/Library/Group Containers/group.com.mr-brightside.myParcel/ParcelSwiftData.sqlite
```

macOS protects another app's container. Give the executable launchd runs **Full
Disk Access** in System Settings > Privacy & Security; when a wrapper starts the
server, the grant belongs to the wrapper. A rebuilt ad-hoc signed binary is a new
executable to macOS and loses the grant; sign with a stable identity to keep it.

Without the grant, the local store cannot be read: `parcel_database_up` reports 0,
and reads fall back to the web API when a key is configured, else answer
`NOT_AUTHORIZED` with a message naming the setting. The process does not exit,
because launchd would only start it again into the same refusal.

The server never writes to the store. Parcel's widget extension refreshes the store
about every ten minutes even with the app closed, so on a Mac with the widget the
store is normally current; see [Database](DATABASE.md) and [Web API](WEBAPI.md) for
what happens when it is not.

## Keeping Parcel current on a Mac nobody uses

Parcel refreshes when it launches or becomes the active app, and not while it is
hidden, so on a server without its widget the store goes stale and reads fall back
to the web API. `PARCEL_REFRESH_AFTER_SECONDS` has the server make Parcel refresh
once its last refresh is that old:

1. It brings Parcel forward, launching it if it is not running.
2. It waits up to 30 seconds for Parcel to record the refresh in its preferences.
3. It hides Parcel again, unless Parcel was already showing.

While the store is still within `PARCEL_STALE_AFTER_SECONDS`, this happens behind
the read that noticed; past it, the read waits for the refresh, then answers from
the store. Attempts are at least five minutes apart. AppKit does all of this
without Apple events, so it needs no Automation grant.

Bringing Parcel forward takes focus from whatever is in front, so leave this unset
on a Mac someone uses. `parcel_app_refreshes_total` counts the attempts.

## Parcel's web API

With `PARCEL_API_KEY_FILE` set to a file holding a key from
[web.parcelapp.net](https://web.parcelapp.net) (a premium feature), the server
also uses Parcel's web API to read deliveries when the local store is missing,
unreadable, or stale, to add deliveries, and to name carriers. Without it, the
server makes no network requests. The key is read on every call, so replacing the
file needs no restart; keep it readable by this user only.

The key allows 20 reads an hour and 20 adds a day, shared with anything else using
it. The server caches reads and stops calling when Parcel refuses it; see
[Web API](WEBAPI.md).

## Sockets

At least one `Sockets` label is required; each may hold multiple sockets. Use
`SockPathName`/`SockPathMode` for Unix or `SockNodeName`/`SockServiceName` for TCP.
Only `TailscaleServe` checks grants; other labels grant fixed access. Excluded
endpoints or missing grants return 403.

| Label            | Access                                                             |
| ---------------- | ------------------------------------------------------------------ |
| `Listeners`      | All endpoints. Restrict who can connect.                           |
| `Metrics`        | `/metrics` only.                                                   |
| `GraphQL`        | `/graphql`.                                                        |
| `MCP`            | `/mcp`.                                                            |
| `TailscaleServe` | Checks `Tailscale-App-Capabilities` for the configured capability. |

For `TailscaleServe`, a Unix socket with `SockPathName` and `SockPathMode` 384 is
recommended:

```sh
tailscale serve --bg --https=443 --accept-app-caps=example.com/cap/parcel unix:/path/to/tailscale-serve.sock
```

`tailscaled` must run as root or as the socket's owner to open it. The sandboxed
Mac App Store build cannot use Unix sockets; use `SockNodeName=127.0.0.1`,
`SockServiceName=8173`, and an `http://127.0.0.1:8173` target instead. Any local
process can reach a loopback port and forge the capability header.

Capability grants are a list of objects mapping `graphql`/`mcp` to `r` or `rw`,
and `metrics` to `r`, under the configured capability key:

```json
{
  "example.com/cap/parcel": [{ "graphql": "r", "mcp": "rw", "metrics": "r" }]
}
```

Combine grants using the greatest access per endpoint; omitted endpoints get none.
Unknown API names/levels, `metrics: "rw"`, malformed headers, or headers over
16 KiB deny access. Accept plain JSON or RFC 2047 UTF-8 Q-encoded header values.
Only a trusted Tailscale Serve proxy may reach this socket: the header is its
assertion of identity and access, not a credential the server verifies independently.

An `r` grant reads; adding a delivery needs `rw`.

No built-in authentication or TLS beyond socket access: keep direct sockets private
and use Tailscale Serve remotely.

## Configuration

Configuration comes only from the plist's `EnvironmentVariables`. Invalid values
prevent startup; other environment variables are ignored.

| Variable                          | Default                           | Value                                                                        |
| --------------------------------- | --------------------------------- | ---------------------------------------------------------------------------- |
| `PARCEL_TAILSCALE_APP_CAPABILITY` | None                              | `domain/path`; required for `TailscaleServe`.                                |
| `PARCEL_ALLOWED_ORIGINS`          | None                              | Space-separated `http(s)://host[:port]` origins.                             |
| `PARCEL_EXIT_WHEN_IDLE_SECONDS`   | Stay running                      | 1–86400 seconds without open connections.                                    |
| `PARCEL_LOG_LEVEL`                | `info`                            | Minimum: `trace`, `debug`, `info`, `notice`, `warning`, `error`, `critical`. |
| `PARCEL_METRICS_INTERVAL_SECONDS` | `600`                             | Delay after collection, 1–604800 seconds.                                    |
| `PARCEL_DATABASE_PATH`            | Parcel's store                    | Absolute path of a `ParcelSwiftData.sqlite` to read instead, such as a copy. |
| `PARCEL_STALE_AFTER_SECONDS`      | `3600`                            | 60–604800 seconds after Parcel's last refresh before the store is stale.     |
| `PARCEL_REFRESH_AFTER_SECONDS`    | Never                             | 60–604800 seconds, less than the stale window, before making Parcel refresh. |
| `PARCEL_API_KEY_FILE`             | None                              | Absolute path of a file holding the web API key.                             |
| `PARCEL_API_URL`                  | `https://api.parcel.app/external` | Base URL of the web API, for testing against a stand-in.                     |
| `PARCEL_CACHE_DIRECTORY`          | `~/Library/Caches/parcel-server`  | Absolute path where web API reads and refusals are kept across restarts.     |

## HTTP

HTTP/1.1 supports concurrent requests, keep-alive, and chunked bodies. JSON POSTs
require `Content-Type: application/json` (415 otherwise). Bodies over 1 MiB,
including chunked uploads, receive 413.

Host is not validated. An unlisted `Origin` receives 403; allowed origins receive
CORS headers and OPTIONS preflight support. Configured origins cannot contain
paths, queries, fragments, or credentials; default ports are removed.
Repeated `Origin`, `Content-Type`, or `Tailscale-App-Capabilities` headers return
400 rather than choosing a value.

## Deadlines and recovery

GraphQL/MCP handlers have a 60-second deadline after the body is collected.
Expiry cancels their task and returns 504 without waiting for it to finish. Web
API requests time out after 15 seconds.

An independent watchdog checks the main actor every 10 seconds and exits with
status 1 after more than 120 seconds without a heartbeat, so launchd restarts a
stuck process. Store reads run on their own queue and do not hold the actor.
Idle exit counts open connections, including keep-alive connections, rather than
time since the last request.

## Errors

| Code                    | Meaning                                                                                               |
| ----------------------- | ----------------------------------------------------------------------------------------------------- |
| `INVALID_ARGUMENT`      | Invalid input, including a carrier code not on Parcel's list.                                         |
| `NOT_FOUND`             | No store at the configured path, and no web API copy to serve instead.                                |
| `NOT_AUTHORIZED`        | Full Disk Access is missing, or Parcel rejected the API key; the message says which.                  |
| `UNSUPPORTED_OPERATION` | The request needs the web API and `PARCEL_API_KEY_FILE` is not set.                                   |
| `RATE_LIMITED`          | Parcel refused the web API call as rate limited; the message says when the server will try again.     |
| `UPSTREAM_FAILED`       | The web API failed or answered something unreadable; an add's message passes on Parcel's own wording. |
| `INTERNAL`              | Unexpected failure, including a store that cannot be read.                                            |

When neither copy can be had, the code is the web API's, since it says whether
trying again can help, and the message gives both reasons.

## Limits

Parcel has no scripting dictionary, and its Shortcuts actions only look up a
delivery or open the app, so the only write is adding a delivery through the web
API. Editing, archiving, deleting, and marking deliveries delivered are not
possible.

The store is read as a whole and kept as a snapshot. Every request compares the
size and modification time of the store, its write-ahead log, and Parcel's shared
preferences with the snapshot's and reloads when any changed; an unchanged
snapshot is still reloaded after five minutes.

Deliveries Parcel has dropped after delivery are no longer served; neither copy
keeps a history. Amazon order details are not served.
