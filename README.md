# Rockstar for macOS

A tactile, skeuomorphic iPod Classic music controller for macOS with zero-background-mic `Fn` push-to-talk voice search across Spotify, Apple Music, and YouTube Music.

## Features
- **5 Hardware Finishes:** Classic White, U2 Black & Red, Anodized Silver, Space Gray, and Gold.
- **Zero-Background-Mic Voice Control:** Hold `Fn` to search and play tracks silently in the background via Apple's on-device Speech framework—no always-on microphone listener.
- **3D Cover Flow & Synced Lyrics:** Interactive Click Wheel navigation with LRCLIB time-synced lyrics.
- **100% Open Source & Local:** Native Swift/SwiftUI—zero analytics, telemetry, or external servers.

## Installation
1. Download `Rockstar.dmg` from the [Latest Release](https://github.com/sumve2/Rockstar-Mac/releases).
2. Drag **Rockstar** into your **Applications** folder.
3. **First Launch (Gatekeeper):** Because Rockstar is indie-built without a $99 Apple Developer ID yet, macOS will pause first launch. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**.

## Build from Source
```bash
git clone [https://github.com/sumve2/Rockstar-Mac.git](https://github.com/sumve2/Rockstar-Mac.git)
cd Rockstar-Mac
./build.sh
