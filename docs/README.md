# Sonify documentation

Start here. Every document in the project is linked from this page.

## Fixes and investigations

Post-mortems for bugs that were hard to find: what happened, why, and how
the fix is verified. See [fixes/README.md](fixes/README.md) for the index.

- [Why Sonify closed after the splash screen on Android](fixes/android-startup-crash.md)
  — a Windows CRLF line ending in a Piper token file made Sherpa read the
  space token as the digit `3` and exit the whole process.

## Licenses

- [Voice licenses](licenses/VOICE_LICENSES.md) — license terms and
  attribution for the bundled Piper voices.

## Project documents

These stay in the repository root, where GitHub surfaces them:

- [README](../README.md) — what Sonify is, features, getting started.
- [CONTRIBUTING](../CONTRIBUTING.md) — how to contribute.
- [CODE_OF_CONDUCT](../CODE_OF_CONDUCT.md) — community rules.
- [SECURITY](../SECURITY.md) — how to report a security issue.
- [LICENSE](../LICENSE) and [NOTICE](../NOTICE) — project license and notices.

## Adding a document

- A bug investigation or fix explanation goes in `docs/fixes/`, named after
  the symptom (for example `android-startup-crash.md`), and gets a line in
  [fixes/README.md](fixes/README.md) and in the list above.
- License and attribution material goes in `docs/licenses/`.
- Link to code and assets with relative paths from the document's folder.
