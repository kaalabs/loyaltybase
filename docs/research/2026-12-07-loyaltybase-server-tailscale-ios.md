# Architecture Specification & Engineering Research: `loyaltybase-server` over Tailscale for iOS

- **Date:** 2026-12-07
- **Branch:** `lb-server`
- **Status:** Locked Architecture Specification (All Design Decisions Finalized)
- **Reference Pattern:** [Superlogical Rex](https://www.superlogical.com/rex/docs/) (Built-in Tailscale `tsnet` + QR Pairing + Embedded iOS `TailscaleKit`)
- **Companion Plan:** [`docs/superpowers/plans/2026-12-07-loyaltybase-server.md`](../superpowers/plans/2026-12-07-loyaltybase-server.md)

---

## 1. Executive Summary & Finalized Decision Record

LoyaltyBase is a native macOS SwiftUI application (`Swift 6`, `SwiftData`, zero external SwiftPM dependencies) storing loyalty cards in `~/Library/Application Support/LoyaltyBase/`. This specification defines how to embed a **`loyaltybase-server`** directly inside `LoyaltyBase.app` so it can securely serve loyalty cards over **Tailscale** to a future offline-first **`LoyaltyBaseClient`** iOS app—delivering the zero-port-forwarding, built-in Tailscale, QR-paired experience popularized by Superlogical's **Rex**.

### Finalized Design Decisions

| # | Decision Area | Locked Choice | Rationale |
| --- | --- | --- | --- |
| 1 | **Server Hosting Model** | **macOS-only, embedded in-process inside `LoyaltyBase.app`** | Single process owns SwiftData `CardStore`, `LibrarySession`, images, and Keychain—zero multi-process SQLite contention or migration rewrite required. |
| 2 | **Mac Tailscale Transport** | **Bundled tiny Go `tsnet` edge helper** (`LoyaltyBase.app/Contents/Helpers/loyaltybase-tsnet-edge`) | Full Rex parity: joins tailnet as a discrete device, native `tsnet.ListenTLS` (auto Let's Encrypt HTTPS), `LocalClient.WhoIs`, Headscale support, zero host `tailscaled` needed, while keeping 100% of API/domain logic in Swift. |
| 3 | **Mac App Lifecycle** | **Keep serving while `LoyaltyBase.app` is running** (even if main window closes) + **optional Menu Bar status indicator** | Closing the main library window won't drop iOS sync; optional `MenuBarExtra` provides online/offline visibility and 1-click QR pairing. |
| 4 | **iOS Client Scope** | **v1: Offline-first read/display wallet** (checkout barcodes, card list, expiry, private notes); **v2: bi-directional create/edit/delete** designed into `/api/v1` from day one | Delivers immediate supermarket checkout value while ensuring monotonic revisions, tombstones, and `If-Match` semantics are ready for v2 writes without breaking changes. |
| 5 | **Security & Auth** | **Single-owner Tailscale `WhoIs` identity + per-device revocable token via QR pairing** | Defense-in-depth: network isolation (WireGuard) + TLS + tailnet identity check + instant per-device revocation if an iPhone is lost or stolen. |
| 6 | **iOS Tailscale Connectivity** | **Embedded `TailscaleKit.xcframework` (`libtailscale`) from v1** behind a `ServerTransport` protocol | Full Rex iOS parity: iOS never requires the separate Tailscale VPN app installed or active (no conflict with corporate VPNs). |
| 7 | **Tailscale Sign-In & Control URL** | **Interactive browser sign-in by default** on Mac & iOS + **Advanced toggle for Headscale (`controlURL`) and optional auth key** | Clean consumer-grade default with full self-hosted Headscale support. |
| 8 | **Storage & Private Notes** | **In-process SwiftData with lightweight schema additions** (`revision`, `imageSha256`, tombstones, paired devices); **sync private notes to iOS** | Preserves existing `CardStore` architecture; notes display in iOS detail view only and are never rendered onto card artwork. |
| 9 | **In-Process Swift HTTP Server** | **Zero SwiftPM dependencies** — focused HTTP/1.1 + SSE server on Apple's **`Network.framework`** (`NWListener` on private `0600` Unix socket) | Preserves fast, dependency-free SwiftPM builds; Go `tsnet` edge handles external TLS, HTTP/2, and connection hardening. |
| 10 | **Repository Structure** | **Single monorepo** (`Sources/LoyaltyBaseCore`, `Sources/LoyaltyBase`, `Tools/tsnet-edge`, `Apps/LoyaltyBaseClient`) | Keeps protocol DTOs, barcode rendering, card validation, and edge headers in exact lockstep. |

---

## 2. Reference Study: Superlogical's Rex vs. LoyaltyBase

Superlogical's **Rex** (Mitchell Hashimoto) popularized embedded Tailscale for personal Mac-to-iOS workflows:
- **Discrete tailnet device via `tsnet`:** The server joins the user's tailnet directly (e.g., `rex.<tailnet>.ts.net`) without requiring a separate system `tailscaled` daemon.
- **Automated HTTPS & caller identity:** Uses Tailscale MagicDNS + Let's Encrypt HTTPS (`tsnet.ListenTLS`) and `LocalClient.WhoIs` so clients never deal with self-signed certificates or exposed public ports.
- **QR code pairing & built-in iOS Tailscale:** Desktop/CLI renders a pairing QR code; the iOS app scans it and signs into Tailscale (or Headscale via custom control URL) directly inside the app.

### Domain Differences That Shape LoyaltyBase

| Dimension | Superlogical Rex | LoyaltyBase | Design Implication |
| --- | --- | --- | --- |
| **Offline usability** | Live interactive terminal (requires active network). | **Offline-first checkout wallet** (grocery stores/garages often lack reception). | iOS maintains a local SQLite + artwork cache and renders barcodes locally via `LoyaltyBaseCore`. Sync runs opportunistically when Mac + network are reachable. |
| **Wire workload** | Continuous bidirectional PTY byte streams. | Small JSON records (~1 KB/card) + immutable artwork images (0.1–2 MB). | **HTTPS REST + JSON + SSE** over Tailscale—simple, cacheable (`ETag` / `immutable`), native to `URLSession`. |
| **Process ownership** | Standalone Go daemon (serves terminals across app restarts). | Embedded inside `LoyaltyBase.app` (single Swift process owns SwiftData). | No multi-process SQLite locks; UI edits immediately bump sync revision and notify connected iOS SSE listeners in real time. |

---

## 3. Codebase Audit Summary

An audit of the current repository (`Swift 6.0`, `Package.swift`, zero external dependencies) established:

1. **`LoyaltyBaseCore` is already iOS-ready.** All 25 files in `Sources/LoyaltyBaseCore/` import only cross-Apple frameworks (`Foundation`, `CoreGraphics`, `CoreImage`, `CoreText`, `ImageIO`, `SwiftData`, `Security`, `Vision`) with **zero `AppKit` imports** or macOS-only APIs. Even `CardRenderer.swift` uses `CoreText` (`Menlo` and system UI font) and `CoreImage` (`CIEAN13BarcodeGenerator`, `CICode128BarcodeGenerator`), all available on iOS 18+.
2. **Existing `CardStore.swift` invariants to preserve:**
   - Storage root: `~/Library/Application Support/LoyaltyBase/` (`store.sqlite`, `images/`, `tmp/`).
   - Sort order: `programName` (`localizedStandardCompare`), then `memberName`, then canonical `id.uuidString`.
   - Validation rules in `CardValidation.swift`: `programName` 1..80, `memberName` 1..80, `cardNumber` 1..48 printable ASCII, `expiryMonth`/`expiryYear` paired optional, `note` <= 2000, readable image required.
   - Packaging in `scripts/package-app.sh`: self-contained `.app` bundle built with `swift build -c release` + `codesign` (must sign `Contents/Helpers/loyaltybase-tsnet-edge` inside-out before signing `LoyaltyBase.app`).
3. **Toolchain note:** `go` is not installed by default on every Mac; `Tools/tsnet-edge/` will include a deterministic build script (supporting pinned Go toolchain / CI build) and `LoyaltyBase.app` will gracefully disable Remote Access UI with a clear diagnostic if the helper binary is not bundled in local dev builds.

---

## 4. Target System Architecture

### 4.1 System Topology

```mermaid
flowchart LR
    subgraph Mac["macOS — LoyaltyBase.app (Single Swift Process + Supervised Edge Helper)"]
        UI["SwiftUI Library, Settings & Optional MenuBarExtra"]
        Session["LibrarySession + CardStore (SwiftData)"]
        Images["Local Image Store\n(images/<filename>)"]
        SwiftHTTP["In-Process HTTP/1.1 + SSE Server\n(Network.framework NWListener)"]
        Sock["Private Unix Socket (0600)\n~/Library/Application Support/LoyaltyBase/run/edge.sock\n+ Per-Launch X-LB-Edge-Secret"]
        Edge["Bundled Go Helper\nContents/Helpers/loyaltybase-tsnet-edge\n(tsnet.ListenTLS :443 + LocalClient.WhoIs)"]

        UI <--> Session
        Session <--> Images
        SwiftHTTP <--> Session
        SwiftHTTP <--> Images
        SwiftHTTP <--> Sock
        Sock <--> Edge
    end

    subgraph Tailnet["Tailscale / Headscale Tailnet (WireGuard + Auto Let's Encrypt TLS)"]
        FQDN["https://loyaltybase.<tailnet>.ts.net"]
    end

    subgraph iOS["iOS / iPadOS — LoyaltyBaseClient (SwiftUI + LoyaltyBaseCore)"]
        iOSUI["Wallet List, Detail View & Full-Screen Barcode\n(Shared LoyaltyBaseCore CardRenderer)"]
        Cache["Local Offline Mirror\n(App Group SQLite/SwiftData + Image Cache)"]
        Sync["Sync Engine\n(Delta /changes + Immutable Images + SSE)"]
        TSKit["TailscaleKitTransport\n(Embedded TailscaleNode + Loopback SOCKS5\nForeground-Only Lifecycle)"]

        iOSUI <-->|"Instant <100ms Offline Read"| Cache
        Cache <--> Sync
        Sync <--> TSKit
    end

    Edge <--> FQDN
    TSKit <-->|"HTTPS + SSE"| FQDN
```

### 4.2 Process & Security Boundary Between Swift App and Go `tsnet` Edge Helper

`loyaltybase-tsnet-edge` is intentionally minimal (~150–250 lines of Go) with **zero access to the card database, images, or user Keychain**:

1. **Startup & Supervision (`EdgeSupervisor` in `LoyaltyBase`):**
   - Generates a fresh 256-bit random `edgeSecret` per launch.
   - Starts the in-process `Network.framework` `NWListener` on a private Unix domain socket (`~/Library/Application Support/LoyaltyBase/run/edge.sock`, parent directory `0700`, socket `0600`).
   - Spawns `Contents/Helpers/loyaltybase-tsnet-edge` passing configuration via stdin/env/flags:
     - `--upstream-unix <path/to/edge.sock>`
     - `--state-dir ~/Library/Application Support/LoyaltyBase/tailscale-state` (`0700`)
     - `--hostname <configured-hostname>` (default: `loyaltybase`)
     - `--control-url <optional-headscale-url>`
     - `LB_EDGE_SECRET=<hex>` (via environment, never CLI args)
     - Optional `LB_TS_AUTHKEY=<key>` (via stdin pipe or temporary `0600` fd, never CLI args)
   - Reads newline-delimited JSON status events from the helper's `stdout`:
     - `{"event":"needs_login","authURL":"https://login.tailscale.com/a/..."}`
     - `{"event":"running","fqdn":"loyaltybase.tail1234.ts.net","ownerLogin":"user@example.com","httpsEnabled":true,"tailscaleIPs":["100.x.y.z"]}`
     - `{"event":"https_disabled","message":"Enable MagicDNS and HTTPS Certificates in your Tailscale admin console."}`
     - `{"event":"error","message":"..."}`
   - Cleanly terminates the helper (`SIGTERM`, escalating to `SIGKILL` after 2s) on app quit or when Remote Access is toggled off; helper also monitors parent stdin EOF so it **never leaks as an orphan process** if `LoyaltyBase.app` crashes.

2. **Request Forwarding & Identity Header Injection:**
   - `tsnet.Server` listens with `srv.ListenTLS("tcp", ":443")` (automatic Tailscale HTTPS cert).
   - For every incoming connection/request, the Go helper calls `lc.WhoIs(r.Context(), r.RemoteAddr)` and **strips any client-supplied `X-LB-*` headers** before injecting trusted headers:
     - `X-LB-Edge-Secret: <per-launch secret>`
     - `X-LB-TS-User-Login: <WhoIs.UserProfile.LoginName>`
     - `X-LB-TS-User-ID: <WhoIs.UserProfile.ID>`
     - `X-LB-TS-Node-ID: <WhoIs.Node.StableID>`
     - `X-LB-TS-Node-Name: <WhoIs.Node.ComputedName>`
     - `X-LB-TS-Is-Tagged: true|false`
   - Reverse-proxies HTTP/1.1 (with streaming flush support for SSE `/api/v1/events`) to the Swift `NWListener` over `edge.sock`.
   - The Swift server **rejects any request** lacking the exact `X-LB-Edge-Secret`, rejecting tagged nodes (`X-LB-TS-Is-Tagged == true`), and verifying `X-LB-TS-User-Login == ownerLogin` (captured when the Mac server was first signed into Tailscale, stored in server metadata).

### 4.3 QR Code Pairing & Revocation Flow

```mermaid
sequenceDiagram
    actor User
    participant MacUI as LoyaltyBase.app (Settings / MenuBar)
    participant Server as In-Process Swift Server
    participant Edge as loyaltybase-tsnet-edge
    participant iOS as LoyaltyBaseClient (iOS + TailscaleKit)

    User->>MacUI: Click "Pair iOS Device"
    MacUI->>Server: createPairingSession(ttl: 300s)
    Server-->>MacUI: PairingCode (32B random) + QR URI
    MacUI-->>User: Display QR Code + 5:00 countdown

    User->>iOS: Scan QR Code
    alt iOS TailscaleNode not yet signed in
        Note over iOS: Pre-fill controlURL if present in QR URI
        iOS->>User: Open ASWebAuthenticationSession / Tailscale LoginURL
        User-->>iOS: Approve iOS node on same tailnet
    end
    iOS->>Edge: POST /api/v1/pair/claim { code, deviceName, platform: "ios" }
    Edge->>Server: Forward + X-LB-TS-User-Login + X-LB-TS-Node-ID
    Note over Server: 1. Verify X-LB-TS-User-Login == ownerLogin<br/>2. Verify single-use code matches & unexpired<br/>3. Consume code & persist PairedDeviceEntity (SHA-256 of 256-bit token)
    Server-->>iOS: 200 OK { deviceId, deviceToken, serverId, serverVersion, latestRevision }
    Note over iOS: Store deviceToken + serverId + fqdn in iOS Keychain
    iOS->>Edge: GET /api/v1/changes?since=0 (Authorization: Bearer <deviceToken>)
    Edge->>Server: Forward (WhoIs + Bearer token verified)
    Server-->>iOS: Full card snapshot + latestRevision
    iOS->>Edge: GET /api/v1/images/<sha256> (parallel)
    Note over iOS: Local offline cache populated; ready for offline checkout!
```

#### QR Pairing Payload Format

```text
loyaltybase://pair?v=1&url=https%3A%2F%2Floyaltybase.tail1234.ts.net&code=<base64url-32B>&fp=<server-uuid>[&control=<headscale-url>]
```

- Single-use `code` expires after **5 minutes** (immediately burned on claim or when user closes the pairing sheet / regenerates).
- `fp` (`serverId`) pins the logical library identity so iOS warns if a tailnet hostname is later reused by a different Mac library.
- Optional `control` automatically configures the iOS `TailscaleNode` for a custom Headscale server.

---

## 5. Storage Schema & Wire Protocol (`/api/v1`)

### 5.1 Lightweight SwiftData Schema Additions (Mac `CardStore`)

Existing `CardEntity` stays in-place inside `~/Library/Application Support/LoyaltyBase/store.sqlite` using SwiftData lightweight migration (default values on all new properties so existing databases upgrade seamlessly without data loss):

1. **Additions to `CardEntity`:**
   - `revision: Int64 = 0` — bumped to `nextRevision()` on every save/update.
   - `imageSha256: String = ""` — SHA-256 hex digest of the stored image file (lazily backfilled once on startup for pre-existing cards).
   - `imageByteCount: Int = 0` — byte size of the stored image file.
2. **New `DeletedCardEntity` (`@Model`):**
   - `id: UUID` (original card ID)
   - `deletedAt: Date`
   - `revision: Int64` (monotonic revision at delete time)
   - Enables exact delta tombstones in `GET /api/v1/changes?since=N`!
3. **New `PairedDeviceEntity` (`@Model`):**
   - `id: UUID`
   - `name: String` (e.g., `"Remco's iPhone"`)
   - `platform: String` (`"ios"`, `"ipados"`)
   - `tailscaleLogin: String`
   - `tailscaleNodeID: String`
   - `tokenHash: String` (SHA-256 of the bearer token; raw token is never persisted on Mac)
   - `createdAt: Date`
   - `lastSeenAt: Date`
   - `revokedAt: Date?` (non-nil immediately rejects all API calls from that device)
4. **New `ServerStateEntity` (`@Model`, singleton row):**
   - `serverID: UUID` (stable library identity)
   - `latestRevision: Int64` (strictly monotonic sequence counter)
   - `ownerTailscaleLogin: String?` (locked on first Tailscale sign-in; cleared if user explicitly resets/signs out of Tailscale)

*Live UI & SSE integration:* Whenever `CardStore` mutates any card (create, update, delete), it increments `latestRevision` inside the same `context.save()` transaction and emits the new `revision` to an in-process `SyncEventBroadcaster` (`AsyncStream<Int64>`), which immediately pushes SSE updates to connected iOS clients.

### 5.2 Shared Wire DTOs (`LoyaltyBaseCore`)

All wire types live in `LoyaltyBaseCore` (`Codable, Equatable, Sendable`), using ISO-8601 UTC dates and canonical UUID strings:

```swift
public struct CardSyncDTO: Codable, Equatable, Sendable {
    public var id: UUID
    public var programName: String
    public var memberName: String
    public var cardNumber: String
    public var expiryMonth: Int?
    public var expiryYear: Int?
    public var note: String              // Synced for detail view; NEVER drawn on card face
    public var imageSha256: String
    public var imageExtension: String    // jpg | png | gif | tif | heic
    public var imageByteCount: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var revision: Int64
}

public struct TombstoneSyncDTO: Codable, Equatable, Sendable {
    public var id: UUID
    public var deletedAt: Date
    public var revision: Int64
}

public struct ChangesResponseDTO: Codable, Equatable, Sendable {
    public var serverID: UUID
    public var latestRevision: Int64
    public var upserted: [CardSyncDTO]
    public var deleted: [TombstoneSyncDTO]
}
```

### 5.3 HTTP/JSON + SSE API Contract

Every endpoint except `POST /api/v1/pair/claim` requires:
1. Valid `X-LB-Edge-Secret` (from Go `tsnet` helper)
2. `X-LB-TS-Is-Tagged == "false"` and `X-LB-TS-User-Login == ownerTailscaleLogin`
3. `Authorization: Bearer <deviceToken>` matching a non-revoked `PairedDeviceEntity`

| Method & Path | Version | Description |
| --- | --- | --- |
| `POST /api/v1/pair/claim` | **v1** | Exchanges single-use pairing `code` + `WhoIs` identity for `{ deviceID, deviceToken, serverID, serverVersion, latestRevision, capabilities }`. |
| `GET /api/v1/info` | **v1** | Returns `{ serverID, serverVersion, protocolVersion: 1, latestRevision, capabilities }`. Used for connectivity check and server-ID verification. |
| `GET /api/v1/changes?since=<rev>` | **v1** | Returns `ChangesResponseDTO` containing all active cards with `revision > since` and tombstones with `revision > since`. `since=0` returns full snapshot. |
| `GET /api/v1/cards` | **v1** | Full sorted list of active `CardSyncDTO`s with `ETag: "rev-<N>"` (`304 Not Modified` supported). |
| `GET /api/v1/images/:sha256` | **v1** | Streams raw card artwork bytes (`Content-Type` matched to extension, `ETag: "<sha256>"`, `Cache-Control: public, max-age=31536000, immutable`). Returns `404` if hash not referenced by any active card (prevents arbitrary file traversal). |
| `GET /api/v1/events` | **v1** | `text/event-stream` SSE pushing `event: revision\ndata: {"revision":42}\n\n` plus `: keepalive\n\n` every 25s. |
| `PUT /api/v1/images` | **v2** | Uploads validated image (`<= 25 MB`), returns `{ imageSha256, imageExtension, imageByteCount }`. |
| `POST /api/v1/cards` | **v2** | Creates card with client-generated `UUID` (idempotent retry) + `CardValidation`. |
| `PUT /api/v1/cards/:id` | **v2** | Updates card requiring `If-Match: "<revision>"` (returns `409 Conflict` with latest `CardSyncDTO` if stale). |
| `DELETE /api/v1/cards/:id` | **v2** | Soft-deletes card, writes `DeletedCardEntity` tombstone, bumps revision. |

---

## 6. In-Process Swift HTTP/1.1 + SSE Server Design (Zero Dependencies)

Because `loyaltybase-tsnet-edge` sits directly in front of the Swift server over a private `0600` Unix domain socket:
- The Go `net/http/httputil.ReverseProxy` already normalizes HTTP/2 → clean HTTP/1.1, enforces TLS, timeouts, request size caps, and rejects malformed internet traffic.
- Inside `LoyaltyBase`, a compact, thoroughly unit-tested `LocalHTTPServer` (~350–450 lines of pure Swift using `Network.framework` `NWListener` with `NWParameters.tcp` + `NWEndpoint.unix(path:)`, or loopback `127.0.0.1` fallback for XCTest) parses HTTP/1.1 requests, routes `/api/v1/...`, enforces auth headers, streams binary images, and holds open SSE connections via `NWConnection.send`.
- **Unit testing without Go or Tailscale:** All routing, auth (`WhoIs` + bearer token + revocation), pairing TTL/single-use enforcement, delta sync, image streaming, `ETag` / `304`, and SSE delivery can be tested deterministically in `LoyaltyBaseTests` by injecting mock `X-LB-*` headers over a temporary Unix socket or in-memory router!

---

## 7. iOS Client (`LoyaltyBaseClient`) & Embedded `TailscaleKit` Architecture

### 7.1 Dual-Layer Design (Instant Offline UX + Embedded Tailscale)

1. **Zero-Latency Cold Launch:**
   - On launch, `LoyaltyBaseClient` immediately loads cards from its local App Group SQLite/SwiftData mirror and cached artwork files—rendering the wallet list and crisp EAN-13/Code 128 barcodes (via shared `LoyaltyBaseCore`'s `CardRenderer`) in **<100 ms**, even in airplane mode.
2. **Embedded `TailscaleKit` (`libtailscale`) Lifecycle:**
   - `TailscaleKitTransport` wraps `TailscaleNode` (`TailscaleKit.xcframework`) behind a `ServerTransport` protocol:
     - Stores Tailscale node state in app-private `Application Support/tailscale-state/` (excluded from iCloud backup via `URLResourceValues.isExcludedFromBackup = true`).
     - Supports interactive browser login (`LoginURL` opened in `ASWebAuthenticationSession` / `SFSafariViewController`), plus an **Advanced** toggle for custom `controlURL` (Headscale) and optional auth key.
     - Routes `URLSession` requests through `URLSessionConfiguration.tailscaleSession(node)` (loopback SOCKS5 proxy).
   - **Strict iOS Resource & Lifecycle Rules:**
     - Bring `TailscaleNode` up **only while the main app is in `.active` foreground**; cleanly suspend/shut down on transition to `.background` so iOS doesn't kill the process over suspended background sockets.
     - **Never link or initialize `TailscaleKit` inside any future iOS Widget, App Intent, or Share Extension** (strict 30 MB jetsam limit; extensions read exclusively from the App Group offline mirror).
     - **App Store Compliance (`ITMS-91053`):** Packaging pipeline for `TailscaleKit.xcframework` must inject a valid `PrivacyInfo.xcprivacy` into the iOS slice and strip stray symlinks before embedding.
3. **Sync Algorithm (v1 Read Wallet):**
   - Triggered on foreground appearance (throttled), manual pull-to-refresh, or live SSE `revision` event while foregrounded.
   - Step 1: `GET /api/v1/info` → verify `serverID` matches paired `fp` (if mismatch, pause sync and alert user).
   - Step 2: `GET /api/v1/changes?since=<localRevision>`:
     - For each upserted card whose `imageSha256` is not in local image cache, fetch `GET /api/v1/images/<sha256>` (bounded concurrency, verify SHA-256 before writing atomically).
     - Apply card upserts + tombstone deletions + new `localRevision` in one atomic local transaction.
     - Prune cached image files no longer referenced by any local card.
   - If the Mac is asleep or `LoyaltyBase.app` is closed, sync silently sets a subtle non-intrusive status badge (`"Offline · Last synced 2h ago"`) while keeping every cached card 100% usable.
4. **Checkout Display UX:**
   - Shared `CardRenderer.drawCard` for card faces.
   - Tap any card to open a **Checkout Barcode Sheet**: renders the full-width crisp barcode (EAN-13 or Code 128) + display number on a pure white card with proper quiet zones, automatically boosts `UIScreen.main.brightness` to maximum while displayed, and restores the user's previous brightness on dismiss or backgrounding.
   - Detail view displays `programName`, `memberName`, `displayNumber`, `expiryDisplay`, and `note` (labeled `"Private note"`, never drawn onto the card graphic).

---

## 8. Monorepo Layout

```text
loyaltybase/
├── Package.swift                             # platforms: [.macOS(.v15), .iOS(.v18)]
├── Sources/
│   ├── LoyaltyBaseCore/                      # Shared macOS + iOS (CardStore, CardRenderer, SyncDTOs, Validation, Vision)
│   └── LoyaltyBase/                          # macOS App (LibraryView, SettingsView, MenuBarExtra, Server/, EdgeSupervisor)
├── Tests/
│   └── LoyaltyBaseTests/                     # Unit & integration tests (including HTTP/SSE/pairing/sync tests)
├── Tools/
│   └── tsnet-edge/                           # Tiny Go tsnet TLS/WhoIs reverse proxy + build-tsnet-edge.sh
├── Apps/
│   └── LoyaltyBaseClient/                    # Future iOS SwiftUI app (Xcode project/XcodeGen + TailscaleKit.xcframework)
├── scripts/
│   ├── package-app.sh                        # Builds Swift app + bundles & signs Contents/Helpers/loyaltybase-tsnet-edge
│   └── build-tailscalekit.sh                 # Builds/validates TailscaleKit.xcframework with PrivacyInfo.xcprivacy for iOS
└── docs/
    ├── research/2026-12-07-loyaltybase-server-tailscale-ios.md
    └── superpowers/plans/2026-12-07-loyaltybase-server.md
```

---

## 9. Key Risks & Mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| **Tailnet lacks MagicDNS or HTTPS Certificates enabled** | `tsnet.ListenTLS` fails to issue cert; iOS ATS rejects HTTP | Go helper checks `CertDomains()` on startup and emits structured `https_disabled` event; Mac Settings shows exact 1-step instructions linking to Tailscale Admin → DNS. |
| **Mac is asleep or `LoyaltyBase.app` is closed when user is at a store** | iOS cannot reach server | iOS is strictly **offline-first**; all synced cards & images render locally with zero network dependency. |
| **Orphaned `loyaltybase-tsnet-edge` helper on Mac crash** | Port/state lock leak | Helper monitors stdin pipe EOF (`os.Stdin.Read`) and exits immediately if parent `LoyaltyBase.app` dies; `EdgeSupervisor` also sends `SIGTERM` on clean quit. |
| **Lost or stolen iPhone on same tailnet** | Unauthorized access to card numbers/notes | Per-device bearer token in `PairedDeviceEntity` can be revoked in one click from Mac Settings/Menu Bar without removing the iPhone from Tailscale. |
| **App Store rejection for `TailscaleKit.xcframework` (`ITMS-91053`)** | Build rejected on TestFlight/App Store upload | `scripts/build-tailscalekit.sh` embeds `PrivacyInfo.xcprivacy` into the iOS framework slice and runs an automated bundle verification check. |
| **Local dev machine without Go installed** | Developers unable to build Mac app locally | `package-app.sh` and `swift test` remain runnable without Go; `Tools/tsnet-edge` is built via an explicit script (or prebuilt helper check) and Mac app degrades cleanly when helper is absent. |

---

## 10. References

- Superlogical Rex Docs: [https://www.superlogical.com/rex/docs/](https://www.superlogical.com/rex/docs/)
- Tailscale `tsnet`: [https://tailscale.com/kb/1244/tsnet](https://tailscale.com/kb/1244/tsnet)
- Tailscale `libtailscale` & `TailscaleKit`: [https://github.com/tailscale/libtailscale](https://github.com/tailscale/libtailscale)
- LoyaltyBase Core Design Spec: [`docs/superpowers/specs/2026-11-24-loyaltybase-design.md`](../superpowers/specs/2026-11-24-loyaltybase-design.md)
- Implementation Plan: [`docs/superpowers/plans/2026-12-07-loyaltybase-server.md`](../superpowers/plans/2026-12-07-loyaltybase-server.md)
