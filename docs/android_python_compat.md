# Android Python audio compatibility

Scope: portable, offline audio processing. This does not install or invoke a
Deezer acquisition engine, access credentials, or implement protected-stream
processing. Existing YouTube runtime and playback paths remain unchanged.

## Evidence

- Desktop adapter pins deezer-downloader 2.15.0.
- The supplied package has a standalone thread queue using Python standard
  library modules. Its queue was exercised offline with 12 computation tasks.
- MP3 and FLAC fixtures in this repository can be inspected with Mutagen.
- The package configuration contains process-exit calls; it cannot safely be
  treated as an application-owned configuration loader without adaptation.
- Android already uses a Python runtime through its existing YouTube dependency.
  The exact runtime ABI/version should be verified from the built APK and on device.

## Reproducible checks

`tool/test_audio_compat.py` exercises local MP3/FLAC tag round trips,
concurrent reads, cooperative cancellation and sandboxed configuration.
The Android CI installs Mutagen 1.47.0 into a temporary **host-only** venv.
The dependency is not added to the APK. No music service is contacted.

`tool/inspect_android_python.py` reports matching native Python/Chaquopy
libraries and asset entries inside the actual assembled APK.

Host test results and APK inspection do not establish device runtime compatibility.
A device-level import/execution test and a lawful audio source are separate
requirements. No changes are made to the existing downloader runtime.
