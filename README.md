# Groundlog for iOS

Native SwiftUI field journal for observations of pills, blister packs, and packaging. Browse a photo gallery, open a find, or publish a text-only entry. A find records its author and reported substance, with optional printed strength, brand, approximate area, and photograph. iOS 17 or later.

## Connect to a journal

1. Open Settings and enter the HTTPS address of a Groundlog server and your Anodyne base URL. The public Anodyne catalogue defaults to `https://anodyne.wiki`. Catalogue URLs use the HTTPS default port and fit in the 240-character source field. The journal and vision endpoints also support custom HTTPS ports.
2. Open the account link for your server. Sign up with an emailed sign-in link (no password), Google, or a Mastodon instance supported by that server, choose a local username, and create a named device token.
3. Enter the username and device token in the iOS app and test the connection. Public browsing works with the server address alone. My Finds, editing, reporting, and blocking use the signed-in account.

Autocomplete queries the configured journal’s `/v1/substances` route with the selected catalogue URL. A form retains its draft during connection failures and uses a stable request ID when retrying. Enter Unknown for unlabeled items. Location is a supplied area plus an optional map pin: tap the map, type a place and choose **Find place on map** (Apple geocoder), or choose **Use current location** (when-in-use permission). Without a pin, the server geocodes the text. The **Map** tab shows every find with coordinates in MapKit.

## Photo label reading

In Settings, choose Gemini, Anthropic, or an OpenAI-compatible provider, enter a vision-capable model and your own API key, then save the profile. The base URL includes the API version prefix, such as `https://api.anthropic.com/v1`. A custom compatible endpoint must implement image input in Chat Completions. Current model availability depends on your provider account. Test using the built-in sample label.

Select a photo with Apple’s picker. The app re-encodes a bounded image and strips source metadata before transmission. Tap the provider’s Read label button to run on-device OCR first and send only the extracted text to the configured endpoint to sort into fields; if OCR is empty or the model flags the text as unreadable, the app falls back to sending the stripped image. Review the proposed substance, dose, and brand alongside their quoted evidence. The app leaves uncertain fields empty. Confirm which suggestions to apply and publish the find separately. Provider data handling and billing follow your own provider account.

Tokens and AI keys use device-only, unlocked Keychain records scoped to the selected destination. The app reuses an ephemeral HTTPS connection pool with platform trust. Each request carries its own credentials, cancellation state and response-size limit. The pool rejects redirects and disables HTTP cookies and disk caching. Local drafts are protected on device. Deleting a published find is an authenticated server operation.

## Build and verification

Open `Groundlog.xcodeproj` and select the Groundlog scheme. The app target links the local GroundlogCore Swift package and uses Apple frameworks. There are no external runtime dependencies.

On macOS with Xcode 16.4 and the iOS 18.5 simulator runtime installed:

```sh
swift test
xcodebuild test -project Groundlog.xcodeproj -scheme Groundlog \
  -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.5'
```

The GitHub Actions workflow runs the core tests, builds the full app, launches it on an iPhone simulator, checks Settings navigation, and attaches an unsigned device archive. For a device or TestFlight, select your Apple developer team and a bundle identifier available to that team, then archive and export using your signing credentials.

Linux can run `swift test` and `swift build -c release` for the portable library. The locked Nix flake exposes a Swift development shell and the portable static library on Linux. Use `nix develop`, `nix flake check`, or `nix build`. On Apple silicon and Intel Macs, `nix develop` selects Swift from your active Xcode installation via `xcrun`. Intel Macs use the pinned 26.05 Darwin package set. Xcode and Apple SDKs build the iOS application.

## Layout

| Directory | Contents |
| --- | --- |
| GroundlogApp | SwiftUI views, protected drafts, Keychain storage, image import and resizing |
| Sources/GroundlogCore | Groundlog API, bounded HTTP transport, provider protocols and label validation |
| Tests/GroundlogCoreTests | API contract and provider fixtures, credential isolation and retry behavior |
| GroundlogUITests | Simulator launch and Settings navigation check |

Native navigation, configurable Anodyne instances, and per-provider credential profiles draw on [FreakLog iOS](https://github.com/AnodyneWiki/freaklog-ios). Companion design and CI references include [FreakLog Android](https://github.com/pilz0/freaklog-android) and [Better Sober](https://github.com/pilz0/better-sober).
