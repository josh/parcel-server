# Agents

- Never write to Parcel's store, and never open it any way but read-only. Its persistent history feeds Parcel's sync; a foreign write corrupts it.
- `.snapshot/` holds a copy of a real store for development, with real tracking numbers and descriptions. Never commit it, the API key, web API responses, or rows from any of them. Examples in docs use made-up deliveries.
- Develop against the copy by setting `PARCEL_DATABASE_PATH` in a dev LaunchAgent; reading the real container needs Full Disk Access for the binary, and a rebuilt binary is ad-hoc signed and loses it. Copy Parcel's shared preferences to `.snapshot/Library/Preferences/` beside it for the refresh date.
- The web API key allows 20 reads an hour and 20 adds a day, shared with everything else using it, and a refusal can lock it out for an hour. Test rate-limit and error handling against a local stand-in through `PARCEL_API_URL` and a throwaway `PARCEL_CACHE_DIRECTORY`, never by provoking the real API.
- `PARCEL_REFRESH_AFTER_SECONDS` brings Parcel forward and takes focus. Never enable it on the user's own Mac; test it on the headless Mac that runs the server.
- A live add creates a real delivery that only the Parcel app can remove, and spends the daily quota. Never run one without the user's go-ahead for that add.
- Column names move between Parcel versions; select only columns that exist, as `Shared/LocalStore.swift` does, and record what a new version changes in `docs/DATABASE.md`.
- `parcel_deliveries_count` is a contract with existing dashboards. Do not rename it or change its labels or label values.
- Prefer existing dependencies. Do not add permanent unit/integration tests unless requested.

Regenerate the GraphQL schema and MCP tool catalog after changing either:

    swift run parcel-server --dump-graphql-schema >docs/parcel.graphql
    swift run parcel-server --dump-mcp-tools >docs/mcp-tools.json
    prettier --write docs/parcel.graphql docs/mcp-tools.json
