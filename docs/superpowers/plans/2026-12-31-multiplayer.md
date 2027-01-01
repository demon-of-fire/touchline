# Multiplayer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add 2-player multiplayer to Touchline with two modes: 1v1 (each player picks a club, they play a match against each other) and shared world (a shared career where two players each manage a different club, with optional datapacks).

**Architecture:** Phone-hosts-match pattern. The host's phone runs `MatchEngine` and streams match events to the guest over WebSocket, relayed by a lightweight Go server on Oracle Cloud. For shared world mode, the server stores the career save; players take turns advancing the calendar, and when their clubs meet it becomes a live 1v1 match. All simulation runs on-device.

**Tech Stack:** Go 1.22+ (server), `gorilla/websocket` (server WebSocket), Swift 5.9 / SwiftUI / `URLSessionWebSocketTask` (iOS client), JSON over WebSocket (protocol).

**Spec:** Conversation-based (user request + brainstorming discussion).

## Global Constraints

- iOS 17.0 deployment target, Swift 5.9, SwiftUI only (no UIKit views).
- No new dependencies on the iOS side (`URLSessionWebSocketTask` is built in).
- Server must run on Oracle free-tier ARM/AMD (1 vCPU, 1 GB RAM).
- Server binary: single Go module, no database (file-based save storage).
- Existing single-player code paths must not change behaviour. New code lives in `Touchline/Multiplayer/` on iOS and `server/` at the repo root.
- All new types are `Codable` and use the same JSON encoding strategy as the existing codebase.
- VoiceOver accessibility on all new views (labels on buttons, announces state changes).

## Review Focus

1. **WebSocket reconnection mid-match:** If the guest's connection drops for a few seconds and reconnects, the guest must catch up to the host's current minute without missing events or duplicating them. The relay server must buffer the last N events per room.
2. **Simultaneous tactical changes:** If both players submit a tactical change in the same second, the host must apply both deterministically (home first, then away) so the match state never diverges from what the guest reconstructs.
3. **Shared world club collision:** Two players must never pick the same club. The UI must enforce this after the opponent's choice is received, not just on selection.
4. **Save corruption on disconnect during shared world upload:** If the host disconnects mid-upload, the server must not replace the previous valid save. Use atomic write (write to temp, rename).
5. **Back-pressure on slow connections:** If the guest's WebSocket can't keep up with turbo-speed match events, the host must throttle or the relay must drop stale frames, so the connection doesn't OOM.

---

### Task 1: Multiplayer Protocol (shared message types)

**Files:**
- Create: `Touchline/Multiplayer/MultiplayerMessage.swift`

**Interfaces:**
- Consumes: `MatchEvent` from `MatchEngine.swift`, `Tactics` from `Club.swift`, `PlayStyle` from `PlayStyle.swift`
- Produces: `MultiplayerMessage` enum (used by Tasks 2-8), `PlayerRole` enum, `RoomInfo` struct

- [ ] **Step 1: Define `MultiplayerMessage` in `Touchline/Multiplayer/MultiplayerMessage.swift`**

```swift
public enum PlayerRole: String, Codable {
    case host, guest
}

public struct RoomInfo: Codable {
    public var code: String
    public var role: PlayerRole
    public var hostName: String
    public var guestName: String?
}

public enum MultiplayerMessage: Codable {
    // Room lifecycle
    case hello(name: String, role: PlayerRole)
    case opponentJoined(name: String)
    case opponentLeft

    // Club selection (1v1)
    case clubSelected(clubId: UUID, clubName: String, clubShortName: String)
    case ready

    // Match flow (host -> guest)
    case matchConfig(homeClubId: UUID, awayClubId: UUID, seed: UInt64, configJSON: Data)
    case matchMinute(minute: Int, eventsJSON: Data, snapshotJSON: Data)
    case matchPaused(reason: String)
    case matchFinished(resultJSON: Data)

    // Match flow (guest -> host)
    case tacticsUpdate(tacticsJSON: Data)

    // Shared world
    case worldReady(worldId: String)
    case dayResult(dayJSON: Data)
    case turnPassed

    // Utility
    case ping
    case pong
    case error(message: String)
}
```

Use a `type` + `payload` JSON envelope so the Go server can relay without parsing inner fields. Each case encodes as `{"type": "matchMinute", "minute": 42, "eventsJSON": "..."}`.

- [ ] **Step 2: Verify the file compiles by pushing to a preview branch and checking CI**

Push to `preview/multiplayer` and confirm the build passes.

- [ ] **Step 3: Commit**

```bash
git add Touchline/Multiplayer/MultiplayerMessage.swift
git commit -m "add multiplayer message protocol types"
```

---

### Task 2: Go Relay Server

**Files:**
- Create: `server/main.go`
- Create: `server/room.go`
- Create: `server/store.go`
- Create: `server/go.mod`
- Create: `server/Dockerfile`
- Create: `server/main_test.go`

**Interfaces:**
- Consumes: `MultiplayerMessage` JSON envelope format (Task 1)
- Produces: HTTP/WS endpoints consumed by `RoomManager` (Task 3)

Endpoints:
- `POST /rooms` -> `{"code": "123456"}` (creates room)
- `GET /rooms/:code/ws?name=X` -> WebSocket upgrade (joins room, max 2 per room)
- `PUT /worlds/:id` -> stores save JSON body (max 20 MB)
- `GET /worlds/:id` -> returns save JSON
- `DELETE /worlds/:id` -> removes save

- [ ] **Step 1: Write failing test for room creation and WebSocket relay in `server/main_test.go`**

```go
func TestCreateRoomAndRelay(t *testing.T) {
    // POST /rooms -> 200, body has "code" field (6 digits)
    // Two clients connect to /rooms/<code>/ws
    // Client A sends {"type":"ping"}, client B receives it
    // Client B sends {"type":"pong"}, client A receives it
}

func TestRoomMaxTwoClients(t *testing.T) {
    // Third client connecting to a full room gets 403
}

func TestWorldStorage(t *testing.T) {
    // PUT /worlds/test-1 with body -> 200
    // GET /worlds/test-1 -> same body
    // DELETE /worlds/test-1 -> 200
    // GET /worlds/test-1 -> 404
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `cd server && go test -v -run TestCreateRoom`
Expected: compilation errors (no source yet)

- [ ] **Step 3: Implement `server/go.mod`**

Module `github.com/gooners-llc/touchline-server`, require `github.com/gorilla/websocket`.

- [ ] **Step 4: Implement `server/room.go`**

`Room` struct with two `*websocket.Conn` slots, 6-digit random code, 30-minute TTL, message relay goroutine. `RoomManager` with `sync.Map` of rooms. When a message arrives from one client, write it to the other. Buffer the last 50 messages per room for reconnection catch-up.

- [ ] **Step 5: Implement `server/store.go`**

File-based world storage in `./worlds/` directory. `Put(id, []byte)`: write to `<id>.tmp`, rename to `<id>.json` (atomic). `Get(id) -> []byte`. `Delete(id)`. Max file size 20 MB enforced on the HTTP handler.

- [ ] **Step 6: Implement `server/main.go`**

HTTP server on `:8080`. Routes: `POST /rooms`, `GET /rooms/:code/ws`, `PUT /worlds/:id`, `GET /worlds/:id`, `DELETE /worlds/:id`. Room cleanup goroutine every 60 seconds (remove rooms older than 30 minutes with no connections). Graceful shutdown on SIGTERM.

- [ ] **Step 7: Run tests to verify they pass**

Run: `cd server && go test -v ./...`
Expected: all pass

- [ ] **Step 8: Implement `server/Dockerfile`**

Multi-stage: build with `golang:1.22-alpine`, run with `alpine:3.19`. Expose 8080. `CMD ["./server"]`.

- [ ] **Step 9: Commit**

```bash
git add server/
git commit -m "add Go WebSocket relay server with room management and world storage"
```

---

### Task 3: iOS WebSocket Client (`RoomManager`)

**Files:**
- Create: `Touchline/Multiplayer/RoomManager.swift`

**Interfaces:**
- Consumes: `MultiplayerMessage` (Task 1), server endpoints (Task 2)
- Produces: `RoomManager` class with `createRoom() async throws -> String`, `joinRoom(code:) async throws`, `send(_: MultiplayerMessage)`, `messages: AsyncStream<MultiplayerMessage>`, `connectionState: ConnectionState` (used by Tasks 4-8)

- [ ] **Step 1: Implement `RoomManager` in `Touchline/Multiplayer/RoomManager.swift`**

```swift
@Observable
public final class RoomManager {
    public enum ConnectionState { case disconnected, connecting, connected, error(String) }

    public private(set) var state: ConnectionState = .disconnected
    public private(set) var roomCode: String?
    public private(set) var role: PlayerRole?
    public private(set) var opponentName: String?

    // URLSessionWebSocketTask-based connection.
    // createRoom(): POST /rooms, then connect WS.
    // joinRoom(code:): connect WS to /rooms/:code/ws.
    // send(_:): encode MultiplayerMessage to JSON, send as .string.
    // messages: AsyncStream<MultiplayerMessage> fed by receive loop.
    // disconnect(): cancel task, close socket.
    // Automatic ping every 10 seconds.
    // Reconnect on drop: retry 3 times with 1s, 2s, 4s backoff.
}
```

The server URL is read from `Touchline/Multiplayer/ServerConfig.swift` (a one-line file with a static `baseURL` string), so it can be changed without touching networking code.

- [ ] **Step 2: Create `Touchline/Multiplayer/ServerConfig.swift`**

```swift
public enum ServerConfig {
    public static let baseURL = "https://touchline.example.com"
}
```

Placeholder URL; the user sets it to their Oracle server's address.

- [ ] **Step 3: Verify compilation via CI**

- [ ] **Step 4: Commit**

```bash
git add Touchline/Multiplayer/RoomManager.swift Touchline/Multiplayer/ServerConfig.swift
git commit -m "add RoomManager WebSocket client for multiplayer rooms"
```

---

### Task 4: 1v1 Match Coordinator

**Files:**
- Create: `Touchline/Multiplayer/MatchCoordinator.swift`
- Modify: `Touchline/Models/GameState.swift` (add `multiplayerMatch: MultiplayerMatchSession?`)
- Modify: `Touchline/Engine/MatchEngine.swift` (no logic change; make `PausedMatch.snapshot` and `MatchEvent` conform to `Codable` if not already)

**Interfaces:**
- Consumes: `RoomManager` (Task 3), `MatchEngine.kickOff/play` (existing), `MultiplayerMessage` (Task 1)
- Produces: `MatchCoordinator` class (used by Tasks 6-7), `MultiplayerMatchSession` struct

- [ ] **Step 1: Check if `MatchEvent` and `PausedMatch.snapshot` (i.e. `MatchResult`) are already `Codable`**

Grep for their conformances. `MatchResult` is used in `SaveEnvelope` so it should be. `MatchEvent` may or may not be.

- [ ] **Step 2: If `MatchEvent` is not `Codable`, add conformance**

Add `: Codable` to `MatchEvent` in `MatchEngine.swift`. This is an additive change to an existing type.

- [ ] **Step 3: Implement `MatchCoordinator` in `Touchline/Multiplayer/MatchCoordinator.swift`**

```swift
@Observable
public final class MatchCoordinator {
    public enum Phase { case pickingClubs, waitingForOpponent, playing, finished }

    public private(set) var phase: Phase = .pickingClubs
    public private(set) var hostClub: Club?
    public private(set) var guestClub: Club?
    public private(set) var currentMinute: Int = 0
    public private(set) var matchEvents: [MatchEvent] = []
    public private(set) var matchResult: MatchResult?
    public private(set) var latestSnapshot: MatchResult?

    private let room: RoomManager
    private let role: PlayerRole

    // Host flow:
    //   selectClub(club) -> send .clubSelected
    //   receive .clubSelected from guest
    //   both send .ready
    //   startMatch(): build SimulationConfig with both clubs,
    //     config.userClubId = hostClub.id (host controls home),
    //     config.pauseForUserDecisions = true for host side,
    //     kickOff() -> PausedMatch
    //     Timer every tickInterval: play(paused, until: minute+1)
    //       send .matchMinute with events and snapshot
    //       receive .tacticsUpdate from guest, apply to away club
    //     On finish: send .matchFinished

    // Guest flow:
    //   selectClub(club) -> send .clubSelected
    //   receive .clubSelected from host
    //   both send .ready
    //   receive .matchConfig -> build local clubs for display
    //   receive .matchMinute -> update display state
    //   submitTactics(tactics) -> send .tacticsUpdate
    //   receive .matchFinished -> done

    // Both: host makes subs/tactic changes to home club locally.
    // Guest sends tactic changes via .tacticsUpdate, host applies them
    // to away club before the next minute's play() call.
}
```

- [ ] **Step 4: Add `multiplayerMatch` to `GameState`**

Add to `GameState`:
```swift
/// A multiplayer match in progress. Not saved.
@ObservationIgnored public var multiplayerCoordinator: MatchCoordinator?
```

This is `@ObservationIgnored` and not `Codable`; it only exists while a multiplayer session is active.

- [ ] **Step 5: Verify compilation via CI**

- [ ] **Step 6: Commit**

```bash
git add Touchline/Multiplayer/MatchCoordinator.swift Touchline/Models/GameState.swift
git commit -m "add 1v1 match coordinator linking MatchEngine to multiplayer relay"
```

---

### Task 5: Shared World Sync

**Files:**
- Create: `Touchline/Multiplayer/WorldSync.swift`

**Interfaces:**
- Consumes: `RoomManager` (Task 3), `SaveManager` (existing), `GameState` (existing), server `/worlds/` endpoints (Task 2)
- Produces: `WorldSync` class with `upload(gameState:worldId:)`, `download(worldId:) -> GameState`, `advanceDay(result:)` (used by Task 8)

- [ ] **Step 1: Implement `WorldSync` in `Touchline/Multiplayer/WorldSync.swift`**

```swift
public final class WorldSync {
    private let room: RoomManager

    // upload(gameState:worldId:): encode GameState to JSON,
    //   PUT /worlds/:worldId. Use SaveManager.pack() for compression.
    // download(worldId:) -> GameState: GET /worlds/:worldId,
    //   decode with SaveManager.unpack().
    // advanceDay(result:): send .dayResult with the day's simulation
    //   output (match results, transfers, injuries for that day) so
    //   the other player can apply them locally.
    // receiveDayResult(): listen for .dayResult, apply to local GameState.
    // Turn management: a simple flag "myTurn" toggled after each day
    //   advance. The player whose turn it is runs the simulation;
    //   the other waits.
}
```

- [ ] **Step 2: Verify compilation via CI**

- [ ] **Step 3: Commit**

```bash
git add Touchline/Multiplayer/WorldSync.swift
git commit -m "add shared world sync for multiplayer career saves"
```

---

### Task 6: UI — Multiplayer Menu and Room Management

**Files:**
- Create: `Touchline/Multiplayer/Views/MultiplayerMenuView.swift`
- Create: `Touchline/Multiplayer/Views/RoomView.swift`
- Create: `Touchline/Multiplayer/Views/ClubPickerView.swift`
- Modify: `Touchline/App/ContentView.swift` (add `.multiplayer` case)
- Modify: `Touchline/Models/Enums.swift` (add `AppScreen.multiplayer`, `.multiplayerLobby`, `.multiplayerMatch`)

**Interfaces:**
- Consumes: `RoomManager` (Task 3), `MatchCoordinator` (Task 4), club list from `GameState.clubs`
- Produces: Views consumed by the user; navigation to multiplayer match (Task 7)

- [ ] **Step 1: Add `AppScreen` cases in `Enums.swift`**

Add to the `AppScreen` enum:
```swift
case multiplayer
case multiplayerLobby
case multiplayerMatch
```

Add matching `encode`/`decode` cases (follow the existing pattern).

- [ ] **Step 2: Add routing in `ContentView.swift`**

In the `switch gameState.currentScreen` block, add:
```swift
case .multiplayer:
    MultiplayerMenuView()
case .multiplayerLobby:
    RoomView()
case .multiplayerMatch:
    MultiplayerMatchView()
```

- [ ] **Step 3: Implement `MultiplayerMenuView`**

Two buttons: "1v1 Match" and "Shared World". Each sets up a `RoomManager` and navigates to `RoomView`. Style matches existing `MainMenuView` buttons (`.gfOutline` button style, `MenuRowLabel`).

- [ ] **Step 4: Add "Multiplayer" button to `MainMenuView`**

Insert after the Editor button:
```swift
Button { gameState.currentScreen = .multiplayer } label: {
    MenuRowLabel(icon: "person.2.fill",
                 title: "Multiplayer",
                 detail: "Play with a friend")
}
.buttonStyle(.gfOutline)
.accessibilityLabel("Multiplayer. Play with a friend")
```

- [ ] **Step 5: Implement `RoomView`**

Shows "Create Room" and "Join Room" options. Creating shows a 6-digit code to share. Joining shows a text field for the code. Connection status indicator. Once both players are connected, navigates to `ClubPickerView` (1v1) or loads the shared world.

- [ ] **Step 6: Implement `ClubPickerView`**

Reuses the existing club list from `GameState.clubs`. Player picks a club; the choice is sent to the opponent. Shows the opponent's choice when received. Disables clubs the opponent already picked. "Ready" button when both have chosen.

- [ ] **Step 7: Verify compilation via CI**

- [ ] **Step 8: Commit**

```bash
git add Touchline/Multiplayer/Views/ Touchline/App/ContentView.swift Touchline/Models/Enums.swift
git commit -m "add multiplayer menu, room creation/joining, and club picker UI"
```

---

### Task 7: UI — 1v1 Match View

**Files:**
- Create: `Touchline/Multiplayer/Views/MultiplayerMatchView.swift`

**Interfaces:**
- Consumes: `MatchCoordinator` (Task 4), existing `MatchScene`, commentary/stats/lineup display components
- Produces: The in-match multiplayer view

- [ ] **Step 1: Implement `MultiplayerMatchView`**

This view mirrors `LiveMatchView` but is driven by `MatchCoordinator` instead of `GameState.liveMatch`:

- Scoreboard (reuse existing scoreboard pattern from `LiveMatchView`)
- Tabs: Commentary, Stats, Lineups (same `Pane` enum)
- Commentary cards show events from `MatchCoordinator.matchEvents`
- Stats show from `MatchCoordinator.latestSnapshot`
- Controls differ by role:
  - **Host:** Play/Pause, speed selector, substitutions and tactics (opens same sheets as `LiveMatchView`)
  - **Guest:** Substitutions and tactics only (sends `.tacticsUpdate` to host). No play/pause control. A "Waiting for host..." indicator when paused.
- Match speed is controlled by host only. Guest sees events as they arrive.
- Goal flash banner (reuse existing pattern).
- "Full Time" overlay when finished, with result and ratings.
- Back button disconnects from room and returns to main menu.

- [ ] **Step 2: Verify compilation via CI**

- [ ] **Step 3: Commit**

```bash
git add Touchline/Multiplayer/Views/MultiplayerMatchView.swift
git commit -m "add 1v1 multiplayer match view with host/guest controls"
```

---

### Task 8: UI — Shared World Mode

**Files:**
- Create: `Touchline/Multiplayer/Views/SharedWorldView.swift`
- Create: `Touchline/Multiplayer/SharedWorldCoordinator.swift`

**Interfaces:**
- Consumes: `WorldSync` (Task 5), `RoomManager` (Task 3), `GameState` (existing), `MatchCoordinator` (Task 4)
- Produces: Shared world lobby and in-career multiplayer flow

- [ ] **Step 1: Implement `SharedWorldCoordinator`**

```swift
@Observable
public final class SharedWorldCoordinator {
    public enum Phase { case lobby, pickingClubs, playing, waitingForOpponent, yourTurn }

    // Host creates a new career (normal GameState.makeFreshWorld flow),
    //   optionally from a datapack.
    // Host picks their club, uploads world via WorldSync.
    // Guest downloads world, picks a different club.
    // Turn-based calendar: whichever player has the turn advances one day.
    //   If the day has a match between the two players' clubs,
    //   it becomes a live 1v1 (use MatchCoordinator from Task 4).
    //   Otherwise, the advancing player simulates the day locally
    //   and sends the results via WorldSync.advanceDay().
    // After each day, the turn passes to the other player.
    // Either player can save the world (uploads to server).
    // The career's GameState is loaded into the app's normal GameState
    //   so existing views (dashboard, squad, tactics) work as-is.
    //   The only difference: calendar advance is gated by turn.
}
```

- [ ] **Step 2: Implement `SharedWorldView`**

Shows:
- Whose turn it is (with a "Your turn" / "Waiting for opponent..." indicator)
- An "Advance Day" button (enabled only on your turn)
- When a 1v1 match triggers, transitions to `MultiplayerMatchView`
- "Save World" button (uploads current state)
- "Leave" button (disconnects, returns to menu)
- The rest of the career UI (dashboard, squad, etc.) works through the existing `ContentView` routing since `GameState` is loaded normally.

- [ ] **Step 3: Verify compilation via CI**

- [ ] **Step 4: Commit**

```bash
git add Touchline/Multiplayer/SharedWorldCoordinator.swift Touchline/Multiplayer/Views/SharedWorldView.swift
git commit -m "add shared world mode coordinator and view"
```

---

### Task 9: Server Deployment Config

**Files:**
- Create: `.github/workflows/deploy-server.yml`
- Create: `server/.env.example`

**Interfaces:**
- Consumes: `server/Dockerfile` (Task 2)
- Produces: CI workflow that builds and pushes the server Docker image

- [ ] **Step 1: Implement `.github/workflows/deploy-server.yml`**

```yaml
name: Deploy Server
on:
  push:
    branches: [main]
    paths: [server/**]
  workflow_dispatch: {}
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: docker/setup-buildx-action@v3
      - uses: docker/build-push-action@v5
        with:
          context: server
          push: false
          tags: touchline-server:latest
          outputs: type=docker,dest=/tmp/server.tar
      - uses: actions/upload-artifact@v4
        with:
          name: server-image
          path: /tmp/server.tar
```

The user loads the image onto their Oracle instance manually (`docker load < server.tar`, `docker run -d -p 8080:8080 touchline-server`). A full CD pipeline is out of scope for now.

- [ ] **Step 2: Create `server/.env.example`**

```
PORT=8080
WORLDS_DIR=./worlds
ROOM_TTL_MINUTES=30
MAX_WORLD_SIZE_MB=20
```

- [ ] **Step 3: Commit**

```bash
git add .github/workflows/deploy-server.yml server/.env.example
git commit -m "add server deployment workflow and config"
```

---

### Task 10: XcodeGen Integration

**Files:**
- Modify: `project.yml` (add `Touchline/Multiplayer` to sources)

**Interfaces:**
- Consumes: all new files from Tasks 1, 3-8
- Produces: updated Xcode project that includes multiplayer sources

- [ ] **Step 1: Add multiplayer sources to `project.yml`**

The existing `sources` block under the `Touchline` target includes `path: Touchline`. Since `Touchline/Multiplayer/` is inside `Touchline/`, it should be picked up automatically. Verify by checking `project.yml`'s `excludes` list.

If the `Multiplayer/` folder is not excluded, no change is needed. If it is, remove the exclusion.

- [ ] **Step 2: Verify full build passes via CI**

Push all tasks to `preview/multiplayer` and confirm the GitHub Actions build succeeds.

- [ ] **Step 3: Commit (if project.yml changed)**

```bash
git add project.yml
git commit -m "include multiplayer sources in XcodeGen project"
```
