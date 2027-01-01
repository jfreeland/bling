# Bling live view

Selecting a camera in the menu bar opens a floating live player showing its
name, a connecting state, and video once it arrives. Doorbell windows start in
portrait; incoming frames preserve their aspect ratio. Selecting another camera
replaces the stream. Closing the player, signing out, or quitting closes the
peer and attempts to end the Ring live session. If the connection fails or no
frames arrive, the player explains the failure and the user can select the
camera again.

## Approach

Use the existing Blood menu and authenticated session, plus a narrow native
bridge for the floating player and a pinned macOS WebRTC framework. Follow
[OpenRing's client-initiated Ring signaling](https://github.com/abracadabra50/open-ring/blob/main/app/OpenRingPackage/Sources/RingClient/LiveViewSession.swift):
send a local SDP offer, apply the answer, activate the camera, and end the
session. Use Ring infrastructure and macOS HTTPS trust. A mixed Blood/AppKit
popover would introduce renderer placement and event-routing risk before the
stream works; a browser player would add a separate runtime and integration.
Use an AWS Kinesis Video STUN endpoint for ICE address discovery only, as in
[ring-client-api](https://github.com/dgreif/ring/blob/main/packages/ring-client-api/streaming/peer-connection.ts).

Build for Apple Silicon macOS 15+. Use the current account and Keychain session
without a new login or backend. Refresh an expired access token before starting.
Only the selected camera is streamed; no recording, microphone capture, video
export, or session data in logs. The sign-in layout, talk and camera wall are
outside this update. Verify with synthetic and local loopback tests before a
real-account check.
