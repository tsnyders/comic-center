# Yomi for macOS (native SwiftUI)

A native SwiftUI app for macOS 26, with Apple's Liquid Glass and the Yomi Glass design.
Android stays Flutter; nothing here touches `lib/`, `android/`, `ios/` or `pubspec.yaml`.

```
macos-native/
  project.yml            XcodeGen spec: target and scheme `Yomi`, bundle id com.comiccenter.yomi.mac
  Yomi/                  the app (SwiftUI, AppKit, WebKit): scenes, design tokens, assets, fonts
  YomiCore/              the engine as a Swift package: no SwiftUI or AppKit, builds and tests on Linux
  scripts/generate_assets.py   rebuilds icons, colours, app icon and fonts from the design export
  PORTING.md             plan for porting the Dart engine
```

## CI contract

The Ops agent builds from exactly this. Run on a macOS runner with Xcode 26 (macOS 26 SDK) selected,
with XcodeGen installed (`brew install xcodegen`).

From `macos-native/`:

```sh
xcodegen generate
xcodebuild -project Yomi.xcodeproj -scheme Yomi -configuration Release -derivedDataPath build CODE_SIGN_IDENTITY=- build
swift test --package-path YomiCore
```

The product is `macos-native/build/Build/Products/Release/Yomi.app`.

- `Yomi.xcodeproj` is generated and git-ignored; never commit it.
- The build is ad-hoc signed (`-`), sandboxed, not notarized. Zip it with
  `ditto -c -k --keepParent Yomi.app Yomi.zip` so symlinks and the signature survive the trip to Google Drive.
- First launch on the Mac: Gatekeeper blocks an un-notarized download. Open it once, then
  System Settings → Privacy & Security → Open Anyway (or `xattr -dr com.apple.quarantine Yomi.app`).

## App settings

- Deployment target macOS 26.0, Swift 6 language mode.
- Library database: `~/Library/Containers/com.comiccenter.yomi.mac/Data/Library/Application Support/Yomi/yomi.sqlite`
  (GRDB, WAL), opened once at launch by `AppModel`.
- App Sandbox with `network.client` and `files.user-selected.read-write` (`Yomi/Yomi.entitlements`).
- Fonts: Hanken Grotesk (variable) and Space Mono, copied into `Contents/Resources/Fonts` and
  registered by `ATSApplicationFontsPath` in `Yomi/Info.plist`.

## Design in code

- `YomiTheme.Palette`: every colour token as an asset colour; Any = `glass`, Dark = `glass-dark`.
- `YomiTheme.Radius`: the Glass radii (xs 8, sm 10, cover 10, md 14, lg 20, xl 28, pill, window 12).
- `YomiTheme.displayM` … `.metaSm` with `.yomiText(_:)`: the type scale with Glass weights.
- `YomiIcon`: the 30 UI icons, `Image(YomiIcon.search)`; template images that take the foreground style.
- Where system Liquid Glass and the CSS disagree, use the system material (`.glassEffect`,
  `GlassEffectContainer`, `.buttonStyle(.glass)`, the NavigationSplitView sidebar) and keep the
  design's layout, type, colours and icons.

To apply a new design export (needs `pip install pillow picosvg`):

```sh
python3 scripts/generate_assets.py <path to yomi-design>
```

## Working on YomiCore on Linux

Install Swift 6.x with [swiftly](https://www.swift.org/install/linux/) (user level). GRDB needs
the SQLite headers; without root, extract `libsqlite3-dev` into your home and pass its paths:

```sh
apt-get download libsqlite3-dev && dpkg -x libsqlite3-dev_*.deb ~/.local/opt/sqlite3-dev
S=~/.local/opt/sqlite3-dev/usr
ln -sf /usr/lib/x86_64-linux-gnu/libsqlite3.so.0 $S/lib/x86_64-linux-gnu/libsqlite3.so
swift test --package-path YomiCore -Xcc -I$S/include -Xlinker -L$S/lib/x86_64-linux-gnu
```

With `libsqlite3-dev` installed system-wide, plain `swift build` / `swift test` work.
Keep YomiCore free of SwiftUI, AppKit, WebKit and CryptoKit, and wrap networking imports:

```swift
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
```
