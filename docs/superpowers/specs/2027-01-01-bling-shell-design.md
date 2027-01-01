# Bling: Ring sign-in and camera discovery

**Approved 2027-01-01.** Give Apple Silicon Mac users a menu-bar path to their
Ring cameras without a Bling account, proxy, analytics, or hosted service.
Ring's cloud is required. Its private API can change.

## Approaches

Use **Blood + URLSession**. Blood owns the UI, Ring requests, response parsing,
authentication and session state. A small native bridge transports HTTPS using
macOS trust evaluation. Blood 0.0.30's HTTP package cautions against production
use of its TLS stack. Moving the whole Ring client to Swift would simplify
reuse of OpenRing patterns but put core behavior outside Blood. Supabase Auth
would add an unrelated identity without granting access to Ring devices.

## First build

- Target macOS 15+ arm64, pin Blood 0.0.30 and `blood-menubar` 0.7.0. Use
  `ui` and `ui.app` for a native sign-in panel and `ui.desktop` for Keychain.
- Open the menu-bar item, sign in to Ring, answer a 2FA challenge when
  needed, and see the account's cameras and doorbells. Provide refresh,
  sign-out and quit. Distinguish an empty list from a failed request.
- Keep passwords, verification codes and access tokens in memory only.
  Persist the refresh token and stable device identifier in Keychain. Restore
  the session on launch and save rotated tokens. Clear session data on
  sign-out. Do not log credentials or response bodies.
- Verify authentication, device parsing and event parsing with synthetic
  fixtures. Package a locally launchable `.app` without distribution signing.
  Real-account checks are separate from automated tests.

## Boundaries

This milestone ends at camera discovery. Live WebRTC playback, two-way talk,
alerts, timeline, controls and opt-in AI follow later. No streaming or AI
requests run in the shell. No Intel, Alarm, sync or multi-account support.
The builder chooses the bridge ABI, error presentation and test layout.

References: [Blood](https://github.com/anomalyco/blood/releases/tag/v0.0.30),
[menu bar](https://github.com/lucilu1320/blood-menubar/tree/v0.7.0),
[OpenRing](https://github.com/abracadabra50/open-ring/tree/main/app/OpenRingPackage/Sources/RingClient).
