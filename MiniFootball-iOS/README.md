# Mini Football (iOS)

A two-player, air-hockey-style football game for iPhone, rebuilt in Swift from my 2020 Unity game.
Each player takes one end of the phone and drags their player to knock the ball into the other goal.

## Features
- **Modes**: Classic (first to 3/5/7/10), Blitz (timed, golden goal if tied), Chaos (3 balls, no breaks), Sudden Death (one goal; the ball speeds up with every hit)
- **Opponents**: local 2-player multi-touch, or CPU at Easy / Medium / Hard / Pro
- **Nearby**: two phones play each other over the local network or peer-to-peer Wi-Fi, without the internet;
  the match is hosted by a player with Premium, joining is free
- **Customization**: team names, colours (presets, swatches or any colour), kit patterns, 6 pitch themes (Stadium, Night Match, Synthwave, Ice Rink, Beach, Original 2020), 6 ball styles
- **Liquid Glass UI**: the system `glassEffect` (iOS 26); there is no frosted fallback for older systems
- **Three graphics tiers** (Settings → Graphics, stored per device): **Low** (60 fps, flat HUD, no glows, trails or
  live pitch effects), **Medium** (the classic look) and **High** (the frame goes through the game's own Metal post
  chain: bloom, dynamic lights, soft shadows, shockwaves, a rolling 3D ball). High falls back to Medium by itself
  when Metal is unavailable, in Low Power Mode or when the phone runs hot.
- **Centre line fouls** for two players on one phone (Settings → Game feel, on by default): a finger that stays in
  the other player's half makes the centre line pulse, then is whistled for a foul, and its player is frozen for
  2 s (3 s, then 4 s for repeat fouls in the same match).
- **No goal camping** (Settings → Game feel, on by default, every kind of match): a player whose centre stays in
  their own penalty area is warned after 1.5 s (the box lights amber) and shrinks by 40% after 3 s (the box turns
  red). Stepping out does not cancel it: the count holds for 1 s outside (every return starts that wait
  again), then drains at half speed, so hopping in and out or hovering on the line still ends in a shrink. A shrunk
  player grows back after 4 s out without a break. The
  CPU knows the rule and guards from the edge of the box. In Nearby play the host runs the rule (protocol 3).
- Stats, win streaks, rematch series, sounds, haptics, ball trails, 120 Hz on ProMotion

## Requirements
- macOS with **Xcode 26** or later
- iOS / iPadOS **26.0+** device or simulator
- No Metal Toolchain needed: the shaders are Swift strings compiled at run time (there are no `.metal` files)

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
- [ ] **App Privacy** ("nutrition label"): **Data Not Collected**. The app has no accounts, analytics, ads or servers;
      settings and stats stay on the device and in the user's private iCloud; Nearby play talks only to the other
      phone over the local network (Local Network permission). `PrivacyInfo.xcprivacy` declares the only required-reason API
      used (UserDefaults, reason `CA92.1`).
- [ ] **Export compliance**: answered automatically (`ITSAppUsesNonExemptEncryption = NO` in `Config/Info.plist`)
- [ ] **App Review notes**: explain that Nearby needs two devices on the same Wi-Fi (or close together with Wi-Fi and
      Bluetooth on), that iOS asks for Local Network access when the Nearby screen opens, and that the hosting side
      needs Premium
- [ ] **Age rating**: answer "None" to every content question → **4+**
- [ ] **Screenshots**: 6.9" iPhone (1320 × 2868 or 1290 × 2796) is required; add 13" iPad (2064 × 2752) because the app
      also runs on iPad. Show the home menu, a match in progress, customisation and a result screen.
- [ ] App name, subtitle, description, keywords, support URL (a GitHub page is fine) and a **privacy policy URL**
      (required for every app — a one-paragraph "we collect no data" page is enough)
- [ ] Copyright line, e.g. "2026 Your Name"
- [ ] Test the Release build on a real device (TestFlight is the easiest way) before submitting for review

## Legal pages
The public Privacy Policy, Terms of Service and Support pages are generated from the in-app texts by
`docs/legal/make_legal.py` and hosted with GitHub Pages from the public repo `pestizd/airfootball-legal`:
- Privacy: https://pestizd.github.io/airfootball-legal/privacy.html
- Terms: https://pestizd.github.io/airfootball-legal/terms.html
- Support: https://pestizd.github.io/airfootball-legal/

## Credits
- Sound effects: **Dustyroom – Casual Game Sounds** (CC0 / public domain), carried over from the original 2020
  project and re-encoded as 16-bit mono WAV with trailing silence trimmed.
- App icon and all in-game art are drawn procedurally by the app.

## Code layout
- `Engine/` – platform-independent physics, match rules and CPU AI (pure Swift)
- `Game/` – SpriteKit scene, procedural textures, sound and haptics, match controller
- `Graphics/` – the High tier: Metal post chain, its shaders (as Swift strings) and the Metal match host
- `Nearby/` – two-phone play: lobby, transport and packets
- `Models/` – game options, themes, kits, graphics tiers, persisted settings and stats
- `Views/` – SwiftUI menus, HUD, pause and results screens, glass components
- `Resources/` – asset catalog (app icon with dark and tinted variants, accent colour), sounds, privacy manifest
- `Config/Info.plist` – extra Info.plist keys merged into the generated one

