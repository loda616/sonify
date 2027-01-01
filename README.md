# Sonify

Sonify is a free, open-source, fully offline text-to-speech app built with Flutter. It turns written text into spoken audio entirely on your device — no account, no cloud synthesis, and your text never leaves your phone.

## Features

- Offline text-to-speech powered by Piper voice models running through [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx)
- Bundled offline voice:
  - **Kareem (كريم)** — Arabic (Jordan), male
- Downloadable voice model catalog with a built-in model manager:
  - **Lessac** — English (US), female
  - **Ryan** — English (US), male
- Adjustable speech rate
- Save, play, share, and export generated audio
- Arabic and English interface
- Light and dark themes

## Getting started

Requirements: Flutter SDK (Dart ^3.7) and a device or emulator.

```bash
git clone https://github.com/loda616/sonify.git
cd sonify
flutter pub get
flutter run
```

## Privacy

Sonify synthesizes speech on-device. The only network use is downloading
optional voice models you explicitly choose from the model catalog.

## Architecture

Sonify uses a direct **Services + Provider** architecture:

- `TtsEngine` + `IsolateTtsBackend` run Piper synthesis via `sherpa-onnx` on a dedicated background isolate.
- `TTSService` serializes model switching and speech generation and exposes progress/state via `ChangeNotifier`.
- `ModelDownloaderService` manages downloadable voices with `background_downloader` and `archive`.
- `AudioStorageService` handles saving, listing, renaming, sharing, and exporting WAV files.
- `GetIt` (`sl`) owns app-lifetime service singletons; `Provider` exposes them to screens with `ChangeNotifierProvider.value`, while `ThemeProvider` is created and disposed by `Provider`.

## License

Sonify's source code is licensed under the
[GNU General Public License v3.0 or later](LICENSE).
Copyright © 2026 Khalid Omar.

Why GPL? Sonify bundles eSpeak NG data and works with Piper voices; the
Piper engine and eSpeak NG are GPL-3.0-or-later, so GPL keeps the whole
project's licensing consistent and guarantees the app stays free and open.

Voice models are not covered by Sonify's GPL license. Each bundled or
downloadable voice keeps the license of its own training data. See
[NOTICE](NOTICE) and [docs/licenses/VOICE_LICENSES.md](docs/licenses/VOICE_LICENSES.md)
before redistributing voices or using generated audio commercially.

Sonify is a free, non-commercial project.

## Documentation

All project documents are indexed in [docs/README.md](docs/README.md),
including [fix investigations](docs/fixes/README.md) and
[voice licenses](docs/licenses/VOICE_LICENSES.md).

## Contributing

Contributions are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md) and our
[Code of Conduct](CODE_OF_CONDUCT.md). Found a security issue? See
[SECURITY.md](SECURITY.md).

## Release signing

Release builds are signed with the maintainer's upload keystore, which is not in this repository. Release builds fail loudly if `android/key.properties` is absent so an accidental Play upload cannot be signed with the debug key. For a local debug-signed release test build on a fork, pass `-PallowDebugReleaseSigning=true`. Maintainer: back up the keystore and its passwords outside the repo; losing them means losing the ability to update the Play listing.
