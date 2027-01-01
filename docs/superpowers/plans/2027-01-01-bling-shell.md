# Bling Shell Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Launch Bling, sign in to Ring, restore a session and see cameras in the menu bar.

**Architecture:** Blood owns the menu, panel and a single-session Ring client. A small Objective-C adapter runs URLSession asynchronously; the Blood loop consumes results and owns Keychain operations.

**Tech Stack:** Blood 0.0.30, ui, ui.app, ui.desktop, blood-menubar 0.7.0, Foundation.

**Spec:** [2027-01-01-bling-shell-design.md](../specs/2027-01-01-bling-shell-design.md)

## Global Constraints

- Apple Silicon macOS 15+; use a locally built app without distribution signing.
- Ring only, no analytics, backend, video or AI. Use synthetic tests, no live credentials.
- No password, access token or code on disk or in logs. Persist only the refresh token and device ID in Keychain.
- No Git checkout exists; record verification in this checklist instead of commits.

## Review Focus

- Unknown device classes and duplicate shared doorbells must not pollute the list.
- Invalid 2FA, session rejection and temporary outages must be distinguishable.
- Redirects must not forward secrets, even to another HTTPS service.
- A late reply after cancellation or sign-out must not restore a session.
- Denied Keychain access must be visible and never trigger plaintext fallback.

---

### Task 1: Pinned shell and bundle

**Files:** `package.blood`, `package.lock`, `scripts/blood`, `scripts/build-app`, `.gitignore`, `src/main.blood`, `src/ui/menubar.blood`, `src/ui/menubar_tests.blood`.

**Interface:** `bling.main()` opens the tray before UI windows. `draw_menu(mut bar: menubar.Bar, mut state: State)` draws the signed-out menu.

- [x] Provision the checksum-verified compiler locally; pin all dependencies. Add `test "sign in opens panel" { ... assert state.panel.open }` using `menubar.press`.
- [x] Run `scripts/blood test` and observe the missing behavior, then implement the tray, panel state and quit action.
- [x] Run `scripts/blood test` and `scripts/build-app`. Verify `dist/Bling.app` has an arm64 executable and `LSUIElement` is true.

### Task 2: Ring protocol and parsing

**Files:** `src/ring/auth.blood`, `src/ring/client.blood`, `src/ring/events.blood`, `src/ring/protocol_tests.blood`.

**Interface:** `login_request(email: str, password: str, code: str, device_id: str) -> Request`, `refresh_request(token: str, device_id: str) -> Request`, `devices_request(token: str, device_id: str) -> Request`, `parse_auth(status: i32, body: str) -> AuthResult`, `parse_devices(body: str) -> buf<Camera>` and `parse_events(body: str) -> buf<Event>` (fallible parsers).

- [x] Add fixtures asserting `challenge != rejected`, `rejected != retryable`, rotated token extraction, escaped password and leading-zero code preservation. Assert `cameras.len() == 2` for duplicate shared/owned IDs, a camera and a chime. Verify empty, malformed, motion and doorbell results.
- [x] Run `scripts/blood test` for red, implement requests and typed parsing against OpenRing's client in Blood, then run it for green.

### Task 3: HTTPS and session lifecycle

**Files:** `native/transport.m`, `src/ring/transport.blood`, `src/ring/session.blood`, `src/ring/session_tests.blood`, `tests/transport_test.m`, `package.blood`.

**Interface:** `start(request: Request)`, `poll() -> Option<Response>`, `cancel()` for one in-flight request. `Session` exposes restore, sign-in, verify, refresh, tick and sign-out to the UI.

- [x] Exercise request cancellation, redirect rejection, bad responses, Keychain denial, token rotation and offline restore with fakes. Assert `session.cameras.len() == 0` after sign-out and late completion, and `saved_token == rotated_token` after refresh.
- [x] Observe red with native fixture checks and `scripts/blood test`. Implement ephemeral URLSession, bounded response handling and a cancellation-safe bridge. Use `CredentialHost.Live` and its memory double for session tests.
- [x] Repeat the fixture checks and Blood suite; expect no live traffic and all passing.

### Task 4: Connect the panel and camera list

**Files:** `src/main.blood`, `src/ui/menubar.blood`, `src/ui/login.blood`, `src/ui/menubar_tests.blood`, `README.md`.

**Interface:** `State` owns `Session` and form state. `ui.app.Runner` drives the tray, login and pending completions.

- [x] Test menu states and actions: `assert signed_in.contains("Front Door")`, `assert !signed_out.contains("Front Door")`; verify loading, empty, failed, retry and cancel work independently.
- [x] Observe red, wire up masked login, 2FA, restore, refresh and sign-out. Document local build, unofficial API, privacy and manual real-account checks.
- [x] Run `scripts/blood test`, native checks and `scripts/build-app`; inspect bundle, launch and stop the test instance, then review changes against the design.
