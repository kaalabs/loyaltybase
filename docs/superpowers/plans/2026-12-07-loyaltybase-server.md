# LoyaltyBase Server (Tailscale) & iOS Client Implementation Plan

> **Architecture Specification:** [`docs/research/2026-12-07-loyaltybase-server-tailscale-ios.md`](../../research/2026-12-07-loyaltybase-server-tailscale-ios.md)
> **Branch:** `lb-server`
> **Goal:** Embed a zero-SwiftPM-dependency `loyaltybase-server` inside `LoyaltyBase.app`, expose it securely over Tailscale via a bundled tiny Go `tsnet` TLS/WhoIs edge helper with QR code pairing, and prepare/build the offline-first `LoyaltyBaseClient` iOS app with embedded `TailscaleKit` (`libtailscale`).

---

## Global Constraints

- **SwiftPM dependencies on macOS:** Zero external Swift packages (`Package.swift` stays pure Swift + Apple system frameworks).
- **Platform support:** `Package.swift` targets `[.macOS(.v15), .iOS(.v18)]`. `LoyaltyBaseCore` must remain 100% free of `AppKit` imports.
- **Storage:** Keep in-process SwiftData inside `LoyaltyBase.app` with lightweight schema migration (no breaking data loss for existing `store.sqlite` users).
- **Security:** Every remote request must pass all four layers: Tailscale WireGuard → Tailscale HTTPS (`ListenTLS`) → `X-LB-Edge-Secret` + single-owner `WhoIs` check → non-revoked per-device bearer token. Private notes sync to iOS detail view only and are **never** rendered onto card graphics.
- **Packaging:** `scripts/package-app.sh` continues to produce a signed `LoyaltyBase.app` without requiring Xcode IDE.
- **Tests:** Run `swift test` (with Xcode `DEVELOPER_DIR` for `SwiftDataMacros`) with deterministic, offline tests—no live Tailscale or Brave API calls.

---

## Phase 0 — Multi-Platform Core, Sync Schema & Wire DTOs

**Objective:** Make `LoyaltyBaseCore` compile for both macOS 15+ and iOS 18+, add monotonic revisions + tombstones + SHA-256 image hashing to `CardStore`, and define all shared `/api/v1` `Codable` DTOs.

### Deliverables & Files
- **Modify `Package.swift`:**
  - Add `.iOS(.v18)` to `platforms`.
  - Keep `LoyaltyBase` executable target macOS-scoped cleanly (or gate Mac-only executable target cleanly so iOS Xcode projects import `LoyaltyBaseCore` seamlessly).
- **Create `Sources/LoyaltyBaseCore/SyncProtocol.swift`:**
  - `CardSyncDTO`, `TombstoneSyncDTO`, `ChangesResponseDTO`, `ServerInfoDTO`, `PairClaimRequestDTO`, `PairClaimResponseDTO`, `PairedDeviceSummaryDTO`, `PairingURI` parser/formatter (`loyaltybase://pair?v=1&url=...&code=...&fp=...[&control=...]`).
  - Helper `sha256Hex(_ data: Data) -> String` using `CryptoKit`.
- **Modify `Sources/LoyaltyBaseCore/CardStore.swift`:**
  - Add lightweight-migrated fields to `CardEntity`: `revision: Int64 = 0`, `imageSha256: String = ""`, `imageByteCount: Int = 0`.
  - Add `DeletedCardEntity`, `PairedDeviceEntity`, and `ServerStateEntity` to `ModelContainer` schema.
  - Backfill `serverID`, `latestRevision`, and missing `imageSha256`/`imageByteCount` values once on `CardStore.init` (idempotent, preserves all existing cards).
  - Bump `latestRevision` atomically on every `save(...)` and `delete(ids:)` (writing `DeletedCardEntity` rows on delete).
  - Add sync query & device management methods:
    - `serverInfo() throws -> ServerInfoDTO`
    - `changes(since revision: Int64) throws -> ChangesResponseDTO`
    - `imageData(forSha256 hash: String) throws -> (data: Data, fileExtension: String)?` (only serves hashes referenced by an active `CardEntity`)
    - `registerPairedDevice(...) throws -> PairedDeviceSummaryDTO`
    - `authenticateDevice(bearerToken: String, tailscaleLogin: String, nodeID: String?) throws -> PairedDeviceSummaryDTO?` (updates `lastSeenAt`)
    - `pairedDevices() throws -> [PairedDeviceSummaryDTO]`
    - `revokeDevice(id: UUID) throws`
    - `onRevisionChange: ((Int64) -> Void)?` callback for SSE broadcasting.
- **Tests (`Tests/LoyaltyBaseTests/`):**
  - `SyncProtocolTests.swift`: JSON round-tripping, `PairingURI` encode/decode with and without Headscale `control` URL, rejection of malformed/non-HTTPS URIs.
  - `CardStoreSyncTests.swift`: Monotonic revision increments across create/update/delete, `changes(since:)` delta accuracy, tombstones on delete, image SHA-256 backfill on legacy store, active-card-only image lookup, paired device auth & instant revocation.

### Verification Gate
- `swift test` passes 100% including all existing tests + new sync tests.
- `xcodebuild -scheme LoyaltyBaseCore -destination 'generic/platform=iOS Simulator' build` succeeds cleanly.

---

## Phase 1 — In-Process Swift HTTP/1.1 + SSE Server & Pairing Manager

**Objective:** Build the zero-dependency `Network.framework` HTTP/1.1 + SSE server inside `LoyaltyBase` with full authentication, single-use 5-minute QR pairing sessions, and live revision broadcasting—fully testable locally before Tailscale is wired in.

### Deliverables & Files
- **Create `Sources/LoyaltyBase/Server/PairingManager.swift`:**
  - In-memory actor managing active single-use pairing codes (32-byte `SecRandomCopyBytes` base64url, 5-minute TTL, max 1 active code or small bounded set, rate-limited failed claim attempts).
- **Create `Sources/LoyaltyBase/Server/SyncEventBroadcaster.swift`:**
  - Actor managing connected SSE subscribers (`AsyncStream<Int64>`), broadcasting revision updates from `CardStore` and emitting 25-second `: keepalive` heartbeats.
- **Create `Sources/LoyaltyBase/Server/HTTPWireCodec.swift`:**
  - Minimal, strict HTTP/1.1 request parser (method, path, query items, case-insensitive headers, `Content-Length` body up to 64 KB for JSON / future 25 MB cap for images) and response serializer (status line, headers, `ETag`, `Cache-Control`, chunked/streaming SSE frames).
- **Create `Sources/LoyaltyBase/Server/LoyaltyBaseHTTPServer.swift`:**
  - `NWListener` bound to a private `0600` Unix domain socket (`~/Library/Application Support/LoyaltyBase/run/edge.sock`, also supporting `127.0.0.1:0` in tests).
  - Enforces edge boundary & auth middleware:
    - Validates `X-LB-Edge-Secret` (constant-time compare).
    - Rejects `X-LB-TS-Is-Tagged == "true"`.
    - Validates `X-LB-TS-User-Login == ownerTailscaleLogin`.
    - Validates `Authorization: Bearer <token>` on all routes except `POST /api/v1/pair/claim`.
  - Implements v1 endpoints: `POST /api/v1/pair/claim`, `GET /api/v1/info`, `GET /api/v1/changes?since=N`, `GET /api/v1/cards`, `GET /api/v1/images/:sha256`, `GET /api/v1/events`.
- **Tests (`Tests/LoyaltyBaseTests/HTTPServerTests.swift`):**
  - Spin up `LoyaltyBaseHTTPServer` on a temporary Unix socket / loopback port.
  - Verify missing/wrong `X-LB-Edge-Secret` → `403`.
  - Verify wrong Tailscale user login or tagged node → `403`.
  - Verify QR pairing claim succeeds once, fails on replay (`401`), fails after expiry (`401`).
  - Verify `GET /api/v1/changes?since=0`, incremental `since=N` after create/edit/delete, `GET /api/v1/images/:sha256` + `304`, device revocation immediately returns `401`, and SSE stream receives live `event: revision` when a card is saved.

### Verification Gate
- Full end-to-end HTTP + SSE + auth + revocation test suite passes locally with zero external dependencies.

---

## Phase 2 — Go `tsnet` Edge Helper (`Tools/tsnet-edge`) & macOS Packaging

**Objective:** Build the tiny (~200-line) Go `tsnet` TLS/WhoIs reverse proxy helper and supervise it from `LoyaltyBase.app`, achieving full Rex-style embedded Tailscale serving.

### Deliverables & Files
- **Create `Tools/tsnet-edge/`:**
  - `go.mod` / `go.sum` pinning `tailscale.com/tsnet` and `tailscale.com/client/tailscale`.
  - `main.go`:
    - Configures `tsnet.Server` with `Hostname`, `Dir` (state dir), optional `ControlURL` (Headscale), and optional `AuthKey` (read from env/fd, never CLI args).
    - Watches `LocalClient.WatchIPNBus` to emit structured JSON events on `stdout`: `starting`, `needs_login` (with `authURL`), `running` (with `fqdn`, `ownerLogin`, `httpsEnabled`, `tailscaleIPs`), `https_disabled`, `error`.
    - Starts `srv.ListenTLS("tcp", ":443")` once HTTPS cert domains are available.
    - Wraps `httputil.ReverseProxy` dialing the Swift server's Unix socket (`--upstream-unix`) with `FlushInterval: -1` (critical for instant SSE delivery!).
    - Strips any incoming `X-LB-*` headers and injects verified `X-LB-Edge-Secret` + `WhoIs` headers (`X-LB-TS-User-Login`, `X-LB-TS-User-ID`, `X-LB-TS-Node-ID`, `X-LB-TS-Node-Name`, `X-LB-TS-Is-Tagged`).
    - Exits cleanly on `SIGTERM`/`SIGINT` OR parent stdin EOF (zero orphan risk).
  - `build.sh`: compiles `loyaltybase-tsnet-edge` for current macOS architecture (or universal `arm64`/`x86_64` via `lipo`) into `.build/helpers/loyaltybase-tsnet-edge`.
- **Create `Sources/LoyaltyBase/Server/EdgeSupervisor.swift`:**
  - `@MainActor final class EdgeSupervisor: ObservableObject`
  - Publishes connection state (`stopped`, `starting`, `needsLogin(URL)`, `httpsDisabled(String)`, `running(ServerEndpointInfo)`, `failed(String)`).
  - Starts `LoyaltyBaseHTTPServer`, launches `Contents/Helpers/loyaltybase-tsnet-edge`, parses `stdout` JSON events, records `ownerTailscaleLogin` on first sign-in, auto-restarts on unexpected helper exit with bounded backoff, and terminates cleanly on `NSApplication.willTerminateNotification`.
- **Modify `scripts/package-app.sh`:**
  - If `Tools/tsnet-edge` is built (or `go` is available and `--with-server-edge` / default when `go` present), copy `loyaltybase-tsnet-edge` to `LoyaltyBase.app/Contents/Helpers/loyaltybase-tsnet-edge`.
  - Sign `Contents/Helpers/loyaltybase-tsnet-edge` **before** signing `LoyaltyBase.app` (inside-out codesigning).

### Verification Gate
- Launch `LoyaltyBase.app`, enable Remote Access, complete Tailscale interactive login, and verify `curl https://loyaltybase.<tailnet>.ts.net/api/v1/info` from another tailnet device returns valid Let's Encrypt TLS + `401` (unpaired) and `200` (after pairing claim).

---

## Phase 3 — macOS Remote Access UI, QR Pairing Sheet & Optional Menu Bar Extra

**Objective:** Give Mac users a polished, Rex-grade UI for enabling Tailscale serving, pairing iOS devices by QR code, managing paired devices, and keeping the server alive even when the main window is closed.

### Deliverables & Files
- **Modify `Sources/LoyaltyBase/LoyaltyBaseApp.swift`:**
  - Own `ServerController` (coordinating `LibrarySession`, `LoyaltyBaseHTTPServer`, `PairingManager`, and `EdgeSupervisor`) at app level so closing the main window keeps the server running.
  - Add optional `MenuBarExtra` (toggled via `Settings → Remote Access`, persisted in `UserDefaults`) showing server status dot, Tailscale FQDN, **"Pair iOS Device…"** button, **"Open LoyaltyBase"** window action, and **"Quit"**.
- **Modify `Sources/LoyaltyBase/SettingsView.swift` (or extract `RemoteAccessSettingsView.swift`):**
  - **Remote Access (Tailscale)** section:
    - Enable/disable toggle (`Remote Access over Tailscale`).
    - Live status indicator (`Stopped`, `Sign in required` with clickable button opening `LoginURL` in browser, `Enable HTTPS on Tailscale` helper alert, or `Online at https://<hostname>.<tailnet>.ts.net`).
    - Editable device hostname (default `loyaltybase`).
    - **Advanced** disclosure group: Custom Control URL (Headscale) + optional Auth Key input + Sign Out / Reset Tailscale Node button.
    - Toggle: `Show server status in menu bar`.
    - **Pair iOS Device…** button opening `QRPairingSheet` (renders sharp CoreImage `CIQRCodeGenerator` QR code of `loyaltybase://pair?...`, live 5-minute countdown timer, copy URI fallback, auto-dismisses with confirmation when iOS claims the code!).
    - **Paired Devices** list showing device name, platform icon, Tailscale node, last seen timestamp, and one-click **Revoke** button.

### Verification Gate
- Close the main LoyaltyBase window → confirm server stays reachable over Tailscale and Menu Bar extra shows Online.
- Pair a test client via QR payload, confirm it appears in Paired Devices, click **Revoke**, confirm subsequent requests immediately fail with `401`.

---

## Phase 4 — `LoyaltyBaseClient` iOS App (Offline-First Wallet + Embedded `TailscaleKit`)

**Objective:** Ship the v1 iOS/iPadOS companion app sharing `LoyaltyBaseCore`, embedding `TailscaleKit.xcframework` for standalone Rex-style Tailscale/Headscale sign-in, and providing instant offline checkout barcodes.

### Deliverables & Files
- **Create `scripts/build-tailscalekit.sh`:**
  - Checks out pinned `tailscale/libtailscale` commit, builds `TailscaleKit.xcframework` (`ios-arm64` + `ios-arm64_x86_64-simulator`), injects required `PrivacyInfo.xcprivacy` into the iOS slice (preventing `ITMS-91053`), removes stray symlinks, and verifies bundle structure.
- **Create `Apps/LoyaltyBaseClient/` (Xcode project / `project.yml` for XcodeGen importing `../..` local Swift package + `TailscaleKit.xcframework`):**
  - **`ServerTransport.swift` & `TailscaleKitTransport.swift`:**
    - Protocol `ServerTransport` with `TailscaleKitTransport` implementation wrapping `TailscaleNode` + `URLSessionConfiguration.tailscaleSession(node)`.
    - Stores Tailscale node state in app-private Application Support (excluded from iCloud backup).
    - Foreground-only lifecycle: starts/brings up node on `scenePhase == .active`, cleanly stops on `.background`.
    - Interactive browser login (`ASWebAuthenticationSession`), plus Advanced settings for Headscale `controlURL` and optional auth key.
    - Optional fallback toggle to `DirectURLSessionTransport` (system Tailscale VPN) for troubleshooting.
  - **`OfflineCardCache.swift`:**
    - Local App Group SQLite/SwiftData mirror of `CardSyncDTO` + content-addressed cached artwork files (`images/<sha256>.<ext>`).
    - Atomic batch application of `ChangesResponseDTO` (upserts + tombstone deletes + orphan image cleanup) and `localRevision` tracking.
  - **`SyncEngine.swift`:**
    - Runs delta sync on foreground, pull-to-refresh, and live SSE `event: revision` notifications.
    - Verifies `serverID` matches paired fingerprint (`fp`).
    - Graceful offline degradation (`"Offline · Last synced X ago"` without blocking card display).
  - **iOS Views (`WalletListView`, `CardDetailView`, `CheckoutBarcodeSheet`, `QRScannerView`, `ConnectionSettingsView`):**
    - Instant offline card list sorted identically to macOS `CardStore`.
    - `CardDetailView`: rendered card face via shared `LoyaltyBaseCore.renderCard`, display number (tap to copy), expiry, private note, and "Show Checkout Barcode" button.
    - `CheckoutBarcodeSheet`: full-screen crisp EAN-13 / Code 128 barcode with automatic temporary max screen brightness (restored on dismiss/background).
    - `QRScannerView`: `AVCaptureSession` QR scanner parsing `loyaltybase://pair?...`, guiding Tailscale login if not yet signed in, claiming device token into iOS Keychain, and triggering initial full sync.

### Verification Gate
- Pair physical iPhone (with official Tailscale iOS app **uninstalled or turned off**) to Mac `LoyaltyBase.app` by scanning QR code.
- Confirm initial full sync populates all cards, artwork, and notes.
- Edit/add/delete a card on Mac → confirm live SSE updates iPhone within ~1 second.
- Enable **Airplane Mode** on iPhone → cold-launch `LoyaltyBaseClient` → confirm all cards and full-screen EAN-13 / Code 128 barcodes render crisply in <100 ms and scan cleanly on a barcode reader.

---

## Phase 5 — v2 Forward-Compatibility (Future Follow-Up, Not Blocking v1)

Already enabled cleanly by the v1 schema and `/api/v1` contract without breaking changes:
1. **Bi-directional iOS create/edit/delete:** Enable `PUT /api/v1/images`, `POST /api/v1/cards`, `PUT /api/v1/cards/:id` (`If-Match`), and `DELETE /api/v1/cards/:id` on the Mac server + local `PendingMutation` outbox on iOS.
2. **iOS Camera Card Capture:** Wrap existing `LoyaltyBaseCore` Vision scanning (`CardExtraction`, `CardOutline`, `CardBurstStacker`) in an iOS `AVFoundation` capture sheet.
3. **Optional Server AI/Search Proxy (`/api/v1/assist/*`):** Let iOS invoke the Mac's Brave/Gemini/OpenCodeZen keys over Tailscale so API keys stay on the Mac.
4. **Read-Only Lock Screen / Home Screen Widgets:** Read exclusively from the App Group `OfflineCardCache` (never linking `TailscaleKit`).
