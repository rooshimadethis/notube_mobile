# NoTube Mobile

## ✨ Feature Overview

- **Cross‑platform Flutter app** mirroring the NoTube Chrome extension functionality.
- **Firebase Auth & Firestore sync** for seamless storage of curated and user‑added alternatives.
- **Offline caching** ensures the app works without network connectivity.
- **AI‑generated descriptions** for custom sites via a Cloudflare worker (Groq API).
- **Robust sync logic** using Firestore transactions to avoid race conditions.
- **Shared library (`notube_shared`)** provides common models and default alternatives.
- **Read** shows one newest-first timeline from all enabled RSS and Atom sources. The app opens with cached articles and adds articles as publishers respond. Feed checks start at least 250 ms apart, with at most two in flight. Opening Read or pulling to refresh only checks feeds due for their hourly refresh, and failed checks also wait an hour before retrying across app launches. If newer articles arrive above your current position, use **New articles** or scroll to the top to see them. Scrolled-past and opened articles stay compact across launches. The **Hide negative articles** option in the feed menu uses the title and summary to filter strongly negative language.
- **Discover** lets you browse unfollowed publishers from the bundled OPML catalog, preview their articles, and follow them to add their posts to **Read**. **Sources → Add source** accepts a direct feed or a website that advertises its feeds. Sources and article read history are stored on the device.
- The [Kagi Small Web directory](https://github.com/kagisearch/smallweb) supplies a daily batch of up to five independent publishers in **Discover**. NoTube checks the feeds and keeps the last batch available offline.
- NoTube defaults to a high-contrast light theme. The **Dark mode** switch in **Settings** saves the choice on the device.
- **Gratitude Journal** is a toggleable prompt on the **Saved sites** tab.

## 🛠️ Implementation Highlights

- State management with **Riverpod** and immutable data classes via **freezed**.
- **Firestore transactions** guarantee atomic updates when merging local and cloud data.
- Edge‑secure **Cloudflare worker** proxies Groq API calls, keeping keys out of the client.
- **Unit & widget tests** integrated via `flutter_test` for core sync and UI components.

## 🚀 Quick Start

```bash
# Install dependencies
flutter pub get

# Run analysis (ensures code quality)
flutter analyze

# Launch the app (optional)
flutter run
```

*The app is ready to be built and deployed to iOS/Android.*
