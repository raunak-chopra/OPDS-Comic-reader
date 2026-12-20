# Koma — Native iPad OPDS Comic Reader

A polished, Panels-inspired native **SwiftUI** comic & manga reader built specifically for iPadOS 17+ and **Komga / OPDS 1.2** servers.

## Features
- **Panels-style iPad UI:** Dark-first design, "Reading Now" hero carousel with resume progress, adaptive Library cover grid (Compact / Comfortable / Large), filters, sorting, and long-press actions.
- **Komga & OPDS 1.2 Native Engine:**
  - Supports **HTTP Basic Auth** and **Komga API Keys (`X-API-Key`)** stored in the iPad Keychain.
  - **Instant Page Streaming (OPDS-PSE):** Read comics straight from Komga without downloading the full archive first.
  - **Offline Downloads:** Download `.cbz` / `.zip` and `.cbr` / `.rar` issues with live progress and automatic cover caching.
  - **Catalog Search & Pagination:** OpenSearch support and paginated browsing.
- **Immersive iPad Comic Reader:**
  - **Single Page**, **Landscape Double-Page Spread** (with first-page cover offset), and **Vertical Scroll (Webtoon)** modes.
  - **Left-to-Right** and **Right-to-Left (Manga)** reading directions.
  - Native `UIScrollView` pinch-to-zoom & double-tap zoom that never fights page swiping.
  - Floating translucent HUD, page scrubber, visual **Page Thumbnails** jump sheet, screen brightness control, and **Magic Keyboard** shortcuts (`←`, `→`, `Space`, `Esc`).

## Building `Koma.ipa` (No Mac Required)
See [SIDESTORE_GUIDE.md](SIDESTORE_GUIDE.md) for the exact step-by-step guide to build `Koma.ipa` via GitHub Actions and install it onto your iPad Air 4 using SideStore.
