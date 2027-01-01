# Why Sonify closed after the splash screen on Android

Sonify would show the splash screen for a few seconds and then drop you back on the home screen. There was no error dialog. Opening the app again gave the same result.

The clue was a line in the phone's log that seemed wrong at first. Sherpa said the digit `3` appeared twice in the voice's token list. When we opened the file, we could only see it once.

**A Windows line ending made Sherpa read the space character as the digit `3`.** The fix is to keep the token file in LF format, preserve the spaces at the beginning of the first line, and refresh the copy already on the phone.

## How we found it

Android recorded several foreground exits with `EXIT_SELF` and status `255`. That told us the process had ended itself. It didn't tell us which part of the app made the call.

We first suspected the recent change that removed unused eSpeak dictionaries. We restored the full dataset and tried again. The app still closed. The next two launches on January 1, 2027 gave us the same sequence in Logcat, at 18:27:48 and 18:29:35.

```text
piper-phonemize-lexicon.cc:ReadTokens:114
Duplicated token 3. Line 3 133
```

The stack went through `SherpaOnnxCreateOfflineTts`. On both attempts the process ID matched the exit Android recorded a fraction of a second later. [Sherpa's token reader](https://github.com/k2-fsa/sherpa-onnx/blob/v1.12.31/sherpa-onnx/csrc/piper-phonemize-lexicon.cc#L80-L120) calls `SHERPA_ONNX_EXIT(-1)` when it finds a duplicate. Android reports that exit as 255. It ends the whole process, including Flutter, so a Dart catch block never gets a chance to show an error.

## Where the second 3 came from

The [Kareem voice](../../assets/tts-model/vits-piper-ar_JO-kareem-medium/ar_JO-kareem-medium.onnx.json) assigns ID 3 to a space and ID 133 to the digit 3. Both entries belong in [tokens.txt](../../assets/tts-model/vits-piper-ar_JO-kareem-medium/tokens.txt). Here are the two rows with the normally invisible characters spelled out.

| Row | File contents | Meaning |
| --- | --- | --- |
| First | `[space][space]3[LF]` | The first space is the symbol. The second separates it from ID 3. |
| Later | `3[space]133[LF]` | The symbol is the digit 3. Its ID is 133. |

Sherpa reads the first word on each line. On the first row it skips both spaces and reads `3`. If it has reached the end of the line, it knows that number is the ID for a space.

The Windows checkout had changed LF to CRLF. On Android the line reader removed LF and left CR behind. When Sherpa checked whether the line had ended, that extra character was still there. Sherpa treated `3` as the symbol. By the time it reached `3 133`, it had already registered that digit.

We reproduced this with the file extracted from the earlier APK. It was 1,113 bytes and yielded 158 distinct symbols. Removing one carriage return from each of the 159 rows brought it down to 954 bytes. All 159 mappings then matched the voice configuration. Those byte counts apply to this particular Kareem model.

## What changed

- [Git checkout rules](../../.gitattributes) keep bundled token files on LF even when a developer uses Windows. Git already stored the file with LF, which is why reviewing the file on GitHub alone didn't reveal the problem.
- [The speech engine](../../lib/services/tts_engine.dart) normalizes line endings before loading a voice and rejects duplicate symbols. The earlier cache version is retired so an upgrade refreshes the files on the phone.
- [Startup recovery](../../lib/services/tts_service.dart) handles an interrupted native initialization. If the app closes during that step, the next launch offers Retry. Retry rebuilds the bundled files and switches back to Kareem after a successful load. Downloaded voices and saved audio stay on the device.

The full eSpeak dataset is still included in this build. Restoring it was an earlier troubleshooting step and adds about 16 MiB of uncompressed data. We can revisit that separately.

## How to check the fix

From the project root, run these commands before building.

```powershell
git ls-files --eol -- "assets/tts-model/*/tokens.txt"
flutter test test/services/tts_startup_recovery_test.dart
```

Look for `i/lf` and `w/lf`. The second value tells you what Flutter will actually package. Avoid calling `trim()` on the rows or deleting the first line. Both would damage the space mapping.

After building the ARM64 release, check the bytes inside the APK. This PowerShell snippet reads the bundled file without changing it.

```powershell
Add-Type -AssemblyName System.IO.Compression.FileSystem
$apk = Resolve-Path 'build/app/outputs/flutter-apk/app-arm64-v8a-release.apk'
$zip = [IO.Compression.ZipFile]::OpenRead($apk.Path)
try {
    $entry = $zip.GetEntry('assets/flutter_assets/assets/tts-model/vits-piper-ar_JO-kareem-medium/tokens.txt')
    if (!$entry) { throw 'Kareem tokens.txt is missing' }
    $reader = [IO.StreamReader]::new($entry.Open())
    try { $rows = $reader.ReadToEnd() } finally { $reader.Dispose() }
    if ($rows.Contains("`r") -or !$rows.StartsWith("  3`n") -or !$rows.Contains("`n3 133`n")) {
        throw 'Check line endings and the space and digit mappings'
    }
    "Kareem tokens passed the line ending check ($($entry.Length) bytes)"
} finally {
    $zip.Dispose()
}
```

Install over the affected version on an ARM64 phone so the test covers the existing cache. Keep the app data intact.

```powershell
adb install -r build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
adb shell am start -W -n com.sonifyapp.sonify/.MainActivity
```

Wait for Home, generate a short Arabic sentence with Kareem, then close and reopen Sonify. If it closes again, capture the new messages immediately. Check the timestamps because Android keeps older exits too.

```powershell
adb logcat -d -v time | Select-String 'sherpa-onnx|ReadTokens|Duplicated token|com.sonifyapp.sonify'
adb shell dumpsys activity exit-info com.sonifyapp.sonify
```

## What we verified

All 50 Flutter tests passed. Dart analysis reported no issues. We verified the signed ARM64 APK and checked its token file against the model. The build used a local workaround for the older Android Gradle plugin and skipped release lint reporting. **A successful launch and playback on the affected phone still need confirmation.**

## References

- [Sherpa-ONNX 1.12.31 token parser](https://github.com/k2-fsa/sherpa-onnx/blob/v1.12.31/sherpa-onnx/csrc/piper-phonemize-lexicon.cc#L80-L120) shows the order of the end-of-line and duplicate checks.
- [Git attributes and line endings](https://git-scm.com/docs/gitattributes#_eol) explains how to keep LF on checkout.
- [Android process exit information](https://developer.android.com/reference/android/app/ApplicationExitInfo#REASON_EXIT_SELF) explains what Android records when a process exits itself.
- [Android Logcat](https://developer.android.com/tools/logcat) covers log capture and filtering.
