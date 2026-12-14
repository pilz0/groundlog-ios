# Groundlog for iOS

A native field journal for documenting pills, blister packs, and packaging. Browse community finds or log your own on iOS 17 or later.

| Explore | Find details | Map |
| :---: | :---: | :---: |
| ![Photo grid with reported substances and doses](docs/screenshots/explore.jpg) | ![A find with its packaging photo and label details](docs/screenshots/detail.jpg) | ![Finds plotted on a regional map](docs/screenshots/map.jpg) |

## Features

- **Browse photos or all entries.** Cached finds and images appear while the feed refreshes.
- **Inspect a find.** Swipe between entries, pinch and drag to examine a photo, then release to zoom back out.
- **Explore the map.** Tap a pin to open a find, or add a location to your own entry using a place name, map pin, or photo GPS data.
- **Log and manage finds.** Save drafts, use Anodyne autocomplete, and edit or delete your posts in My Finds.
- **Read labels with optional AI.** Review suggested substance, dose, and brand before applying them. The app sends text extracted on-device to your chosen provider, or a metadata-stripped image if the text is unreadable.

## Get started

In **Settings**, enter a [Groundlog server](https://github.com/pilz0/groundlog-server) HTTPS address to browse publicly. To post, add your username and a device token from the server’s account page.

## Build

Open `Groundlog.xcodeproj` in Xcode and run the **Groundlog** scheme. Run `swift test` for the core library.

Inspired by [FreakLog iOS](https://github.com/AnodyneWiki/freaklog-ios), [FreakLog Android](https://github.com/pilz0/freaklog-android), and [Better Sober](https://github.com/pilz0/better-sober).
