# Tsuzuki

A manga reader for iPhone and iPad, made for iOS 26. "Tsuzuki" (続き) means "to be continued".

- **Sources:** MangaDex, Suwayomi (runs Tachiyomi extensions on your own computer), Komga and Kavita
- **Your own files:** CBZ, ZIP, PDF and folders of pictures, kept in the Files app under Tsuzuki, Manga
- **Reader:** right to left, left to right, vertical and webtoon, with two-page spreads, zoom, border cropping, color filters, swipe to close and hands-free scrolling
- **Pages:** hold one to bookmark, save, share or use it as the cover, and jump back after moving too far
- **Library:** categories, smart categories that fill themselves, filters, new-chapter updates, history, reading insights and a calendar of expected chapters
- **Migrate:** move a manga to another source and keep your progress
- **Offline:** download queue that resumes where it stopped
- **Sync:** progress with your servers, and optional AniList tracking
- **Private:** no ads, analytics or accounts; optional Face ID lock

Tsuzuki hosts no content and isn't affiliated with any of these services.

The look is black by default, with light and dark themes in Appearance. Automatic backups are kept in the Files app.

## Install

1. Download `Tsuzuki.ipa` from [Releases](https://github.com/Bypse/tsuzuki/releases).
2. Import it with [iloader](https://github.com/nab138/iloader). On Windows, iloader needs iTunes installed.
3. If iOS asks, turn on Developer Mode in Settings > Privacy & Security, and trust your Apple ID in Settings > General > VPN & Device Management.

With a free Apple ID the app stops opening after 7 days. Install it again over the top to renew it; your library stays.

## Build

Needs a Mac with Xcode 26 and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
xcodegen generate && open Tsuzuki.xcodeproj
```

| Folder | Contents |
|---|---|
| `Packages/SourceKit` | Networking and the four online sources |
| `Packages/LibraryKit` | Database, progress rules and backups |
| `App` | The app itself |

`scripts/start-servers.sh` starts real Komga, Kavita and Suwayomi servers in Docker for the contract tests.
