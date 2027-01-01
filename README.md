# Bling

Bling is a macOS menu-bar app for discovering the cameras and doorbells on your
Ring account. It talks directly to Ring's cloud using an unofficial API, which
can change or stop working. The menu lists devices; it doesn't play video.

## Build and launch

Use an Apple Silicon Mac running macOS 15 or later. Install and select Apple’s
Command Line Tools with a macOS 15 or newer SDK (`xcode-select --install`).
The build was verified with Command Line Tools 27.3 and the macOS 27.3 SDK,
targeting macOS 15. The build script downloads and verifies the pinned Blood
0.0.30 toolchain on first use. The first dependency build needs network access.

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
3. After sign-in, click the camera icon again. The menu shows each device’s
   name and whether it is a doorbell or camera. Use **Refresh Cameras** to
   reload. If loading fails, the menu explains the problem and offers a retry.
4. **Quit Bling** keeps the saved session so the app can restore it on its
   next launch. **Sign Out** removes the saved session; if Keychain refuses
   the deletion, the menu offers **Retry Sign Out**.

Bling keeps the password, verification code, and access token in memory
only. It stores the refresh token and a stable device identifier in macOS
Keychain. The device identifier remains after sign-out. Bling does not log
credentials or response bodies and does not send data to a Bling server.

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

The tests use synthetic data and do not contact Ring. To check real-account
interoperability separately on your Mac, launch the bundle and sign in. If
Ring requests a code, try an invalid code, then the current one. Check the
listed names and device types, refresh, and quit and relaunch to confirm
session restore. Sign out, then relaunch again and confirm the menu returns
to **Sign In**.
