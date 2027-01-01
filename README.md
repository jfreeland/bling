# Bling

Bling is a macOS menu-bar app for watching the cameras and doorbells on your
Ring account. It talks directly to Ring's cloud using an unofficial API, which
can change or stop working.

## Build and launch

Use an Apple Silicon Mac running macOS 15 or later. Install and select Apple’s
Command Line Tools with a macOS 15 or newer SDK (`xcode-select --install`).
The build was verified with Command Line Tools 27.3 and the macOS 27.3 SDK,
targeting macOS 15. The build script downloads and verifies the pinned Blood
0.0.30 toolchain and the pinned WebRTC M159 framework on first use. The first
dependency build needs network access; after that, `BLOOD_OFFLINE=1` uses the
local caches.

```sh
scripts/build-app
open dist/Bling.app
```

The build is ad-hoc signed for local use. Look for the camera icon in the
menu bar; Bling does not open a window at launch.

## Sign in and find your cameras

1. Click the camera icon and choose **Sign In**. Enter your Ring email and
   password. Tab or Return in the email field moves to the masked password
   field before the next keystroke. Click **Sign In** or press Return in the
   password field. Shift-Tab returns to the email field. Tab from the password
   or code field moves to **Sign In** or **Verify**.
2. If Ring asks for a verification code, type the code Ring sent and click
   **Verify** or press Return. **Cancel** or Escape closes the panel and
   abandons an in-progress sign-in.
3. After sign-in, click the camera icon again and select a camera or doorbell
   to open its live video. Select a different camera to switch, or close the
   window to stop. If a stream fails, select the camera again to retry.
   Use **Refresh Cameras** to reload the list.
4. **Quit Bling** keeps the saved session so the app can restore it on its
   next launch. **Sign Out** removes the saved session; if Keychain refuses
   the deletion, the menu offers **Retry Sign Out**.

Bling keeps the password, verification code, and access token in memory
only. It stores the refresh token and a stable device identifier in macOS
Keychain. The device identifier remains after sign-out. Bling does not log
credentials or response bodies and does not send data to a Bling server.
Bling doesn't record video or use the microphone.
Live view uses an AWS Kinesis Video STUN endpoint for WebRTC address discovery.
The STUN service does not receive Ring credentials or video.

## Verification

With dependencies available locally, run the synthetic Blood and native
fixtures and rebuild the bundle:

```sh
BLOOD_OFFLINE=1 BLOOD_NO_VERDICT_CACHE=1 scripts/blood test
scripts/test-native
BLOOD_OFFLINE=1 scripts/build-app
plutil -lint dist/Bling.app/Contents/Info.plist
codesign --verify --strict dist/Bling.app
file dist/Bling.app/Contents/MacOS/Bling
```

The tests use synthetic data, including a local WebRTC video loopback, and do
not contact Ring. To check real-account interoperability, launch the bundle
and sign in. Open a camera, switch to a second camera, and close the player.
Confirm that the camera stops streaming when the player closes. Quit and
relaunch to check session restore; sign out to confirm the menu returns to
**Sign In**.

## After the working prototype

- [ ] Find a good domain for Bling if a dedicated site is needed.
- [ ] Decide how people install Bling: Developer ID signing, notarization,
  and a simple first-install download.
- [ ] Decide how installed copies receive updates: signed releases, update
  checks, and a way to recover from a bad update.

## License

Bling is licensed under [Apache 2.0](LICENSE). The bundled
[WebRTC framework](https://github.com/stasel/WebRTC) retains its own license.
[OpenRing](https://github.com/abracadabra50/open-ring) was the reference for
Ring's unofficial live-view protocol.
