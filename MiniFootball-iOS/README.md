# Mini Football (iOS)

A two-player, air-hockey-style football game for iPhone, rebuilt in Swift from my 2020 Unity game.
Each player takes one end of the phone and drags their player to knock the ball into the other goal.

## Features
- **Modes**: Classic (first to 3/5/7/10), Blitz (timed, golden goal if tied), Chaos (3 balls, no breaks), Sudden Death (one goal; the ball speeds up with every hit)
- **Opponents**: local 2-player multi-touch, or CPU at Easy / Medium / Hard / Pro
- **Customization**: team names, colours (presets, swatches or any colour), kit patterns, 6 pitch themes (Stadium, Night Match, Synthwave, Ice Rink, Beach, Original 2020), 6 ball styles
- **Liquid Glass UI**: system `glassEffect` on iOS 26, with a frosted-material fallback on iOS 17–18
- Stats, win streaks, rematch series, sounds, haptics, ball trails, 120 Hz on ProMotion

## Requirements
- macOS with **Xcode 16** or later (**Xcode 26** recommended — it enables the Liquid Glass UI)
- iOS / iPadOS **17.0+** device or simulator

## Build & run
1. Clone the repo and open `MiniFootball.xcodeproj` (the shared **MiniFootball** scheme is included).
2. Select the **MiniFootball** target → **Signing & Capabilities** → tick *Automatically manage signing* and pick your **Team**.
3. The bundle identifier is `com.pestizd.minifootball`. If Xcode reports it is unavailable (bundle IDs are unique
   across all developers), change it to something you own, e.g. `com.<yourname>.minifootball`.
4. Choose an iPhone simulator or your device and press **Run** (⌘R). Two-player mode needs a real device (multi-touch).

Version numbers live in the target's build settings: `MARKETING_VERSION` (shown on the App Store) and
`CURRENT_PROJECT_VERSION` (build number — increase it for every upload).

## App Store submission checklist
- [ ] Apple Developer Program membership; app record created in App Store Connect with the same bundle ID
- [ ] **Product → Archive** (destination *Any iOS Device*) → *Distribute App* → *App Store Connect*
- [ ] Bump `CURRENT_PROJECT_VERSION` before each new upload
- [ ] **Category**: Games → Sports (secondary: Games → Family or Arcade)
- [ ] **App Privacy** ("nutrition label"): **Data Not Collected**. The app has no accounts, analytics, ads or network
      access; settings and stats stay on the device. `PrivacyInfo.xcprivacy` declares the only required-reason API
      used (UserDefaults, reason `CA92.1`).
- [ ] **Export compliance**: answered automatically (`ITSAppUsesNonExemptEncryption = NO` in `Config/Info.plist`)
- [ ] **Age rating**: answer "None" to every content question → **4+**
- [ ] **Screenshots**: 6.9" iPhone (1320 × 2868 or 1290 × 2796) is required; add 13" iPad (2064 × 2752) because the app
      also runs on iPad. Show the home menu, a match in progress, customisation and a result screen.
- [ ] App name, subtitle, description, keywords, support URL (a GitHub page is fine) and a **privacy policy URL**
      (required for every app — a one-paragraph "we collect no data" page is enough)
- [ ] Copyright line, e.g. "2026 Your Name"
- [ ] Test the Release build on a real device (TestFlight is the easiest way) before submitting for review

## Credits
- Sound effects: **Dustyroom – Casual Game Sounds** (CC0 / public domain), carried over from the original 2020
  project and re-encoded as 16-bit mono WAV with trailing silence trimmed.
- App icon and all in-game art are drawn procedurally by the app.

## Code layout
- `Engine/` – platform-independent physics, match rules and CPU AI (pure Swift)
- `Game/` – SpriteKit scene, procedural textures, sound and haptics, match controller
- `Models/` – game options, themes, kits, persisted settings and stats
- `Views/` – SwiftUI menus, HUD, pause and results screens, glass components
- `Resources/` – asset catalog (app icon with dark and tinted variants, accent colour), sounds, privacy manifest
- `Config/Info.plist` – extra Info.plist keys merged into the generated one

