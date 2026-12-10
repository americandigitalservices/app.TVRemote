<p align="center">
  <img src="docs/app-icon.png" width="128" alt="Dan's TV Remote App Icon" />
</p>

<h1 align="center">Dan's TV Remote for macOS</h1>

<p align="center">
  A lightweight, <strong>100% pure native Swift</strong> macOS menu bar & floating remote for Apple TV (tvOS 15+) — zero external dependencies, speaking Companion Link and AirPlay 2 / MRP natively over your local Wi-Fi.
</p>

<p align="center">
  <img src="docs/screenshot-remote.png" width="320" alt="Dan's TV Remote Screenshot" />
</p>

---

## Features

* **Menu bar popover + always-on-top floating remote** (toggle from anywhere with **`⌥⌘T`**; remembers window position across Spaces)
* **60Hz continuous touchpad + D-pad** with velocity-based inertia scrolling
* **Full Mac keyboard support** — hold Arrow keys to scroll continuously, `Return` (Select), `Esc` (Back / hold for Home), `Space` (Play/Pause), `+`/`-` (Volume), `M` (HDMI-CEC Mute), `K` (Live Keyboard)
* **Live incremental keyboard typing** — streams characters straight into Apple TV search bars as you type, with atomic backspace replacement and TV focus detection
* **Now Playing** — live artwork, title, playback state, and interactive scrub bar via native AirPlay 2 / MRP
* **Visual App Launcher** — grid of installed tvOS apps with App Store icons (cached locally) and drag-to-reorder
* **Single-PIN pairing** — automatically reuses Companion Link credentials on AirPlay/MRP when allowed (falling back to a second PIN only if required)
* **Auto-reconnect & Launch at Login** — stays alive in the background and reconnects to your last Apple TV automatically

---

## Why This Finds Apple TVs That `itsytv` Misses

Many home routers, mesh Wi-Fi networks, and Wi-Fi ↔ Ethernet bridges filter or drop **multicast mDNS (Bonjour)** packets.

Tools like `itsytv` rely exclusively on multicast `_companion-link._tcp.local.` browsing (and require the `rpFl` TXT flag `0x4000` to resolve within a 5-second retry window) with no manual IP or unicast fallback — so on networks that drop multicast mDNS, the Apple TV never appears at all.

This app uses a **4-layer native discovery pipeline** ([`DeviceDiscovery.swift`](Sources/DansTVRemote/DeviceDiscovery.swift)):

1. **Dual Bonjour browsing** — listens for both `_airplay._tcp.` and `_companion-link._tcp.` simultaneously (without discarding devices on missing TXT flags).
2. **Automatic ARP neighbor probing** — reads active local IPv4 neighbors from the Mac's ARP cache and probes them directly over unicast TCP.
3. **Direct unicast RTSP `/info` probe (port `7000`)** — fetches the Apple TV's real name, model (`AppleTV14,1`, etc.), tvOS version, and device ID directly from the device without needing multicast mDNS.
4. **Manual IP entry + saved known hosts** — enter an IP once (e.g. `192.168.1.50`) and it is remembered in `~/.config/apple-tv-remote/known_hosts.json` for instant discovery on every launch.

---

## Build & Run

Requires **macOS 14+** and **Xcode 16+** (optional: `brew install xcodegen` if editing `project.yml`).

```bash
# Open in Xcode
open DansTVRemote.xcodeproj

# Build signed local Release app (DansTVRemote.app)
make

# Build and launch (replaces any running instance)
make test

# Build signed drag-to-Applications DMG (dist/DansTVRemote-1.0.0.dmg)
make dmg
```

> **Note:** Update `DEVELOPMENT_TEAM` in `project.yml` (and `SIGN_IDENTITY` when running `./build_dmg.sh`) to your own Apple Development team if building on another Mac.

---

## Architecture

Zero SwiftPM dependencies — built entirely on Apple system frameworks (`SwiftUI`, `AppKit`, `Network`, `CryptoKit`, `Carbon`, `ServiceManagement`):

* [`Sources/DansTVRemote/Protocol/BigUInt.swift`](Sources/DansTVRemote/Protocol/BigUInt.swift) & [`HAPCrypto.swift`](Sources/DansTVRemote/Protocol/HAPCrypto.swift) — 3072-bit SRP-6a, TLV8, Curve25519/Ed25519, ChaCha20-Poly1305, HKDF-SHA512, and HAPSession framing
* [`Sources/DansTVRemote/Protocol/OPACK.swift`](Sources/DansTVRemote/Protocol/OPACK.swift) & [`CompanionClient.swift`](Sources/DansTVRemote/Protocol/CompanionClient.swift) — Companion Link protocol (HID buttons, 60Hz touch streaming, live RTI keyboard, apps, keep-alive)
* [`Sources/DansTVRemote/Protocol/MiniProtobuf.swift`](Sources/DansTVRemote/Protocol/MiniProtobuf.swift) & [`AirPlayMRPClient.swift`](Sources/DansTVRemote/Protocol/AirPlayMRPClient.swift) — AirPlay 2 RTSP/Event/DataStream tunnel + MRP Protobuf Now Playing, artwork, seek, and HDMI-CEC mute
* [`Sources/DansTVRemote/DeviceDiscovery.swift`](Sources/DansTVRemote/DeviceDiscovery.swift) — Bonjour + ARP + unicast `/info` discovery
* [`Resources/AppIcon.svg`](Resources/AppIcon.svg) & [`Resources/DMGIcon.svg`](Resources/DMGIcon.svg) — Scalable vector icon sources

---

## Thank You & Acknowledgements

Huge thanks to the open-source projects whose ideas and protocol work made this possible:

* **[itsytv-macos](https://github.com/nickustinov/itsytv-macos)** & **[itsytv-core](https://github.com/nickustinov/itsytv-core)** by [@nickustinov](https://github.com/nickustinov) — huge inspiration for several great UX & protocol ideas we adopted here, including reusing Companion credentials on AirPlay for 1-PIN setup, 60Hz continuous touchpad streaming with inertia, atomic live RTI text replacement, iTunes Lookup app icons in a reorderable grid, true keyboard press-and-hold, HDMI-CEC Mute over MRP HID, and Carbon global hotkeys.
* **[pyatv](https://github.com/postlund/pyatv)** by [@postlund](https://github.com/postlund) — the foundational open-source protocol documentation and reference implementation for Apple TV Companion Link, HAP, OPACK, AirPlay 2, and MRP.
