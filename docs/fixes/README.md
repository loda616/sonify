# Fixes and investigations

Each document explains one problem end to end: the symptom, how it was
found, the root cause, what changed, and how to verify the fix. Read these
before re-investigating a similar failure.

| Document | Problem | Root cause |
| --- | --- | --- |
| [android-startup-crash.md](android-startup-crash.md) | App closed after the splash screen on Android with no error | CRLF line endings in a Piper `tokens.txt` made Sherpa read the space token as the digit `3`, register it twice, and exit the process |

Back to the [documentation index](../README.md).
