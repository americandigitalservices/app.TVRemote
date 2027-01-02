<p align="center">
  <img src="docs/app-icon.png" width="128" alt="Dan's TV Remote App Icon" />
</p>

<h1 align="center">Dan's TV Remote</h1>

<p align="center">
  <a href="https://danstvremote.app"><strong>Website: danstvremote.app</strong></a> &nbsp;·&nbsp;
  <a href="https://github.com/americandigitalservices/app.TVRemote/releases/latest"><strong>macOS Direct DMG</strong></a> &nbsp;·&nbsp;
  <a href="https://play.google.com/store/apps/details?id=com.americandigitalservices.DansTVRemote"><strong>Android on Google Play</strong></a>
</p>

<p align="center">
  A fast, <strong>100% pure native Swift</strong> universal Wi-Fi TV remote for <strong>macOS, iPhone, iPad, and Apple Watch</strong> — zero third-party protocol dependencies, zero ads, zero tracking, controlling 13 smart TV ecosystems and 6 audio/AVR brands directly over your local network.
</p>

<p align="center">
  Also available for Android phones, tablets &amp; Wear OS watches: <a href="https://github.com/americandigitalservices/app.TVRemoteAndroid"><strong>Dan's TV Remote for Android</strong></a> (native Kotlin &amp; Jetpack Compose)
</p>

---

## Why I Built This

I'm [Dan Horning](https://danhorning.com), owner of [American Digital Services](https://americandigitalservices.com), and I've worked in technology, church media, and live sound production for many years. Every sanctuary, lobby, green room, and office I step into runs a different mix of TVs, streaming boxes, and audio receivers—and controlling Apple TVs from Android was practically nonexistent.

I originally tried **ItsyTV** (a great tool), but network quirks kept it from working across all of my Apple TVs. What began as wanting to build on that idea grew into **Dan's TV Remote**: one fast, private, local Wi-Fi remote across Apple and Android phones, tablets, desktops, and watches—built to make tech directors' and media teams' lives easier, and everyone else's at home too.

---

## Screenshots

### macOS — Menu Bar Popover, Floating Remote & Side-by-Side TV Controls
<p align="center">
  <img src="docs/screenshot-macos.png" height="440" alt="Dan's TV Remote on macOS" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/screenshot-macos-extras.png" height="440" alt="Dan's TV Remote on macOS with Side-by-Side Extended TV Controls" />
</p>

### iPhone — Responsive Layout & Extended TV Controls
<p align="center">
  <img src="docs/screenshot-iphone.png" height="460" alt="Dan's TV Remote on iPhone 17 Pro Max" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/screenshot-iphone-tv.png" height="460" alt="Dan's TV Remote Extended TV Controls on iPhone" />
</p>

### iPad — Adaptive 3-Column Landscape Dashboard *(2 Columns in Portrait)*
<p align="center">
  <img src="docs/screenshot-ipad.png" width="760" alt="Dan's TV Remote 3-Column Landscape Dashboard on iPad Pro" />
</p>

---

## Supported TV Platforms

| Platform | Protocol | Pairing | Now Playing | App Grid | Extended TV Controls | Wake-on-LAN |
| :--- | :--- | :--- | :---: | :---: | :---: | :---: |
| **Apple TV** *(tvOS 15+)* | Companion Link + AirPlay 2 / MRP | 1-PIN (HAP SRP-6a) | Live + Scrubbing | Full + Icons | — | Wake via Companion |
| **Samsung Smart TV** *(Tizen 2016+)* | Local WebSocket (`:8001` / `:8002`) | On-TV Allow | — | Curated + Launch | Full (HDMI, Ch, Num, Color) | Yes |
| **Samsung Smart TV** *(2014–2015 H/J)* | Encrypted SmartView (`:8080` / `:8000`) | 4-Digit PIN (SPC) | — | Curated + Launch | Full (HDMI, Ch, Num, Color) | Yes |
| **Samsung Smart TV** *(2011–2013 D/E/F)* | Legacy Binary TCP (`:55000`) | On-TV Allow | — | — | Full (HDMI, Ch, Num, Color) | Yes |
| **LG webOS** *(2014+)* | SSAP WebSocket (`:3000` / `:3001`) | On-TV Allow | Active App | Full + TV Icons | Full (Inputs, Ch, Num, Color) | Yes |
| **LG NetCast** *(2012–2014)* | ROAP / UDAP XML (`:8080`) | 6-Digit PIN | — | — | Full (Inputs, Ch, Num, Color) | Yes |
| **Roku** | ECP-2 WebSocket + ECP HTTP (`:8060`, works in OS 14.1+ Limited Mode) | None (Instant) | Active App | Full + TV Icons | Full (HDMI, Ch, Playback) | — |
| **Amazon Fire TV** *(Sticks, Cubes & Fire TV Edition — Insignia, Toshiba, Omni)* | Native Lightning HTTPS (`:8080`) + DIAL Wake (`:8009`) + Optional ADB | 4-Digit PIN / ADB Auth | ADB Mode | Full + Live TV Icons | Guide, Options, Playback *(+ Inputs/Ch/CC via ADB)* | Yes (SSDP MAC) |
| **Google TV / Android TV** | Android TV Remote v2 TLS + Optional ADB | 6-Char Hex PIN | ADB Mode | Full | Full (Inputs, Ch, Num, Color) | — |
| **Vizio SmartCast** | Local REST HTTPS (`:7345`) | 4-Digit PIN | — | Curated + Launch | Full (Inputs, Ch, Num, CC) | — |
| **Sony Bravia** | IRCC SOAP + REST (`:80`) | Pre-Shared Key (PSK) | — | Full + Icons | Full (HDMI, Ch, Num, Color) | Yes |
| **Hisense VIDAA OS** *(2016+)* | Pure-Swift MQTTS (`:36669`) | 4-Digit PIN | — | Curated + Launch | Full (Inputs, Ch, Num, Color) | Yes |
| **Philips JointSpace** *(Saphi, Android & Titan OS)* | HTTP (`:1925`) / HTTPS Digest (`:1926`) | None / 4-Digit PIN | — | Full (v6) | Full (Inputs, Ch, Num, Color) | Yes |
| **Panasonic VIERA** *(2013–2023)* | UPnP SOAP (`:55000`, Classic & AES/HMAC) | None / 4-Digit PIN | — | — | Full (Inputs, Ch, Num, Color) | Yes |
| **Vestel Smart Center** *(EU Toshiba, JVC, Bush, Hitachi, Finlux)* | HTTP XML (`:56789`) | None (Instant) | — | — | Full (Inputs, Ch, Num, Color) | Yes |
| **Sharp Aquos** *(2012–2016)* | ASCII TCP (`:10002`) | None / TV Login | — | — | Full (HDMI, Ch, Num, Color) | — |

### Supported AV Receivers & Soundbars *(Standalone & Linked TV Audio)*

All 6 local audio ecosystems work **zero-PIN** both as standalone devices and as a **Linked Audio Output** per TV (routing Volume ± and Mute—including Mac keyboard & hardware media keys—directly to your receiver or soundbar while keeping TV controls on your TV):

| Audio Ecosystem | Protocol & Port | Features |
| :--- | :--- | :--- |
| **Denon / Marantz AVR & HEOS** | HTTP AppDirect (`:8080` / `:80`) + Telnet (`:23`) | Power, Volume ±, Mute, HDMI/TV inputs, OSD menu & HEOS transport |
| **Yamaha MusicCast** | YXC HTTP JSON (`:80`) | Power, Volume ±, Mute, HDMI/TV/Optical/BT/AirPlay inputs, NetUSB playback |
| **Sonos Soundbars & Speakers** | UPnP / SOAP (`:1400`) | Volume ±, Mute, Play/Pause/Next/Prev, Live Now Playing, HDMI-ARC/Optical TV switch |
| **Onkyo / Pioneer / Integra** | eISCP Binary TCP (`:60128`) | Power, Volume ±, Mute, HDMI/TV inputs, OSD menu & transport |
| **Samsung Wi-Fi Soundbars** | WAM HTTP XML (`:55001` / `:56001`) | Volume ±, Mute, Play/Pause, HDMI/Optical/BT/Wi-Fi input switching |
| **LG Wi-Fi Soundbars** | Local AES-256-CBC TCP (`:9741`) | Power, Volume ±, Mute, HDMI-ARC/HDMI/Optical/BT/Wi-Fi input switching |

---

## Features

### Built Once, Tailored for Every Apple Device
* **macOS:** Custom monochrome template menu bar icon + always-on-top floating remote (`⌥⌘T` global hotkey across Spaces), side-by-side Extended TV Controls drawer, 2-finger trackpad scrolling over the clickpad, full keyboard navigation (hold arrows to repeat, `Return`, `Esc`, `Space`, `+`/`-`, `M`, `K`), optional Mac hardware media-key capture, Launch at Login, and **Sparkle 2** automatic updates from GitHub Releases.
* **iPhone:** Responsive layout that scales cleanly from compact phones up to Pro Max displays, unified single-finger clickpad (tap edges to navigate, hold to repeat, drag/swipe to scroll), swipeable `Remote | TV | Apps` tabs, pinned compact Navigation & Volume strip above Extended TV Controls, and native inset-grouped TV picker with left/right swipe actions & long-press menus.
* **iPad:** Adaptive **3-column landscape dashboard** (Remote, Extended TV Controls, and Apps visible simultaneously) that automatically collapses into a spacious **2-column portrait layout**, supports Split View / Slide Over, and uses the same swipe + long-press TV picker.
* **Organized Multi-Network TV Picker:** Automatically groups TVs into collapsible `/24` IP blocks (current network pinned first), lets you set custom names for both individual TVs and network groups, and lets you hide/restore unwanted devices.

### Media, Apps & Input
* **Live Now Playing:** Shows current app, artwork, title/artist, playback state, and an interactive scrub bar (with strict FIFO MRP handling on Apple TV so suspended background apps never hijack Now Playing on reload).
* **Visual App Launcher:** Installed app grid with official artwork (fetched directly from LG, Roku, Sony, and Fire TV `appsV2` or Apple's iTunes Lookup API), custom cross-platform icons for built-in tvOS system apps (*Computers*, *Search*, *Settings*, *App Store*, *Sing*), live search filtering, and drag-to-reorder.
* **Extended TV Controls:** Dedicated controls for non-Apple TVs — HDMI 1–4 & Source switching, Menu/Guide/Info/CC/Tools/Exit, Channel ± / Prev CH, dedicated media transport keys, Color A/B/C/D buttons, and a full 0–9 Number Pad.
* **Live Keyboard:** Stream text straight into TV search bars with incremental typing, backspace, and automatic TV keyboard-focus detection.
* **Offline Demo TV Mode:** Try the full remote, Now Playing scrubbing, Extended TV Controls, and App Grid from **Select TV → Try Demo TV** without any TV on your network.

### Multi-Layer Local Discovery
Home routers and mesh Wi-Fi networks frequently drop multicast mDNS packets. [`DeviceDiscovery.swift`](Sources/DansTVRemote/DeviceDiscovery.swift) combines **4 discovery layers** so your TVs are found reliably:
1. **Bonjour (`NWBrowser`):** Browses `_companion-link._tcp`, `_airplay._tcp`, `_raop._tcp`, `_amzn-wplay._tcp`, `_androidtvremote2._tcp`, `_googlecast._tcp`, `_viziocast._tcp`, `_samsungmsf._tcp`, and `_hisense._tcp`.
2. **SSDP Multicast (`239.255.255.250:1900`):** Discovers Roku ECP, Samsung, LG webOS, and DIAL TVs (including Fire OS 7+ / OEM Fire TV Edition `/dd.xml`, `FireTVRemote` DIAL wake, and `WAKEUP: MAC=` capture for Wake-on-LAN).
3. **ARP / Paced Local Subnet Probing:** Probes active LAN neighbors directly over unicast TCP with strict port verification.
4. **Cached Device Metadata & Manual IP:** Remembers paired TVs (brand, model, ports, MAC address for Wake-on-LAN) so sleeping TVs remain reachable and identifiable across scans.

### 100% Local & Private
* No account, no cloud relay, no analytics, and no ads — all commands and credentials remain strictly on your device and local Wi-Fi. See [PRIVACY.md](PRIVACY.md).

---

## Install or Build from Source

Pre-built **Developer ID signed & Apple-notarized macOS DMGs** are published on [GitHub Releases](https://github.com/americandigitalservices/app.TVRemote/releases).

To build locally (requires **macOS 14+**, **Xcode 16+**, and `brew install xcodegen` if editing `project.yml`):

```bash
# Show all make commands
make

# Build signed local macOS Release app (DansTVRemote.app)
make build

# Build and launch macOS app (replaces any running instance)
make test

# Run the XCTest unit test suite
make unit-test

# Build iOS/iPadOS app for iOS Simulator
make ios

# Build and deploy iOS/iPadOS app to local Wi-Fi / USB developer devices
make ios-deploy

# Build signed macOS drag-to-Applications DMG
make dmg VERSION=1.15.0

# Build notarized & stapled Release DMG and publish to GitHub Releases
make release publish VERSION=1.15.0
```

> **Note:** Update `DEVELOPMENT_TEAM` in [`project.yml`](project.yml) (and `TEAM_ID` / `NOTARY_PROFILE` in [`Makefile`](Makefile)) to your own Apple Developer team when signing on another Mac.

---

## Architecture

Zero SwiftPM or CocoaPods dependencies — built purely on Apple system frameworks (`SwiftUI`, `Network`, `CryptoKit`, `CommonCrypto`, `Security`, `AppKit` / `UIKit`, `Carbon`, `ServiceManagement`):

* **Apple TV:** [`BigUInt.swift`](Sources/DansTVRemote/Protocol/BigUInt.swift), [`HAPCrypto.swift`](Sources/DansTVRemote/Protocol/HAPCrypto.swift), [`OPACK.swift`](Sources/DansTVRemote/Protocol/OPACK.swift), [`CompanionClient.swift`](Sources/DansTVRemote/Protocol/CompanionClient.swift), [`MiniProtobuf.swift`](Sources/DansTVRemote/Protocol/MiniProtobuf.swift), [`AirPlayMRPClient.swift`](Sources/DansTVRemote/Protocol/AirPlayMRPClient.swift)
* **Samsung (Modern, H/J & Legacy D/E/F):** [`SamsungTVClient.swift`](Sources/DansTVRemote/Protocol/SamsungTVClient.swift), [`SamsungEncryptedClient.swift`](Sources/DansTVRemote/Protocol/SamsungEncryptedClient.swift), [`SamsungLegacyClient.swift`](Sources/DansTVRemote/Protocol/SamsungLegacyClient.swift)
* **LG (webOS & NetCast), Roku, Fire TV, Android TV, Vizio, Sony:** [`LGTVClient.swift`](Sources/DansTVRemote/Protocol/LGTVClient.swift), [`LGNetCastClient.swift`](Sources/DansTVRemote/Protocol/LGNetCastClient.swift), [`RokuTVClient.swift`](Sources/DansTVRemote/Protocol/RokuTVClient.swift), [`FireTVClient.swift`](Sources/DansTVRemote/Protocol/FireTVClient.swift), [`AndroidTVClient.swift`](Sources/DansTVRemote/Protocol/AndroidTVClient.swift), [`ADBClient.swift`](Sources/DansTVRemote/Protocol/ADBClient.swift), [`VizioTVClient.swift`](Sources/DansTVRemote/Protocol/VizioTVClient.swift), [`SonyBraviaClient.swift`](Sources/DansTVRemote/Protocol/SonyBraviaClient.swift)
* **Hisense VIDAA, Philips JointSpace, Panasonic VIERA, Vestel, Sharp:** [`HisenseVIDAAClient.swift`](Sources/DansTVRemote/Protocol/HisenseVIDAAClient.swift), [`PhilipsTVClient.swift`](Sources/DansTVRemote/Protocol/PhilipsTVClient.swift), [`PanasonicVieraClient.swift`](Sources/DansTVRemote/Protocol/PanasonicVieraClient.swift), [`VestelTVClient.swift`](Sources/DansTVRemote/Protocol/VestelTVClient.swift), [`SharpAquosClient.swift`](Sources/DansTVRemote/Protocol/SharpAquosClient.swift)
* **AV Receivers & Soundbars (Denon/Marantz, Yamaha, Sonos, Onkyo/Pioneer, Samsung & LG Audio):** [`AudioReceiverClients.swift`](Sources/DansTVRemote/Protocol/AudioReceiverClients.swift)
* **Discovery, Persistence & Icons:** [`DeviceDiscovery.swift`](Sources/DansTVRemote/DeviceDiscovery.swift), [`CredentialStore.swift`](Sources/DansTVRemote/CredentialStore.swift), [`AppIconFetcher.swift`](Sources/DansTVRemote/AppIconFetcher.swift), [`PlatformCompat.swift`](Sources/DansTVRemote/PlatformCompat.swift)
* **UI & Input:** [`RemoteView.swift`](Sources/DansTVRemote/RemoteView.swift), [`TVExtrasSheet.swift`](Sources/DansTVRemote/Views/TVExtrasSheet.swift), [`RemoteControls.swift`](Sources/DansTVRemote/Views/RemoteControls.swift), [`AppGridComponents.swift`](Sources/DansTVRemote/Views/AppGridComponents.swift), [`NowPlayingArtworkView.swift`](Sources/DansTVRemote/Views/NowPlayingArtworkView.swift), [`Input/`](Sources/DansTVRemote/Input)
* **Vector Artwork:** [`AppIcon.svg`](Resources/AppIcon.svg), [`DMGIcon.svg`](Resources/DMGIcon.svg), [`MenuBarIcon.svg`](Resources/MenuBarIcon.svg)

---

## Inspired By & Acknowledgements

Dan's TV Remote started out as a lightweight macOS menu bar remote for Apple TV and grew into a full multi-platform universal smart TV remote across macOS, iPhone, and iPad. Huge thanks to the open-source projects that inspired early ideas and documented local TV protocols:

* **[itsytv-macos](https://github.com/nickustinov/itsytv-macos)** & **[itsytv-core](https://github.com/nickustinov/itsytv-core)** by [@nickustinov](https://github.com/nickustinov) — early inspiration for the original macOS menu bar Apple TV remote concept, including 1-PIN Companion/AirPlay credential reuse, 60Hz touchpad inertia streaming, atomic RTI live typing, reorderable app icons, HDMI-CEC mute over MRP HID, and Carbon global hotkeys (before this project expanded to multi-layer unicast/SSDP discovery, 8 TV brands, extended TV controls, and native iPhone/iPad support).
* **[pyatv](https://github.com/postlund/pyatv)** by [@postlund](https://github.com/postlund) — foundational open-source protocol documentation and reference implementation for Apple TV Companion Link, HAP, OPACK, AirPlay 2, and MRP.
* The broader open-source smart TV protocol community (`samsungctl`, `samygo`, `aiowebostv`, `androidtvremote2`, and `pyvizio`) for documenting local-network smart TV control protocols.
