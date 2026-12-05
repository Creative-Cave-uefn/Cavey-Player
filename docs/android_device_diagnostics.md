# Android device diagnostics

Settings → Updates and version → tap the installed version row five times
within five seconds → Secret settings.

## Run tests
The offline diagnostic runs inside the existing serialized embedded Python
worker. It refuses to run while the native YouTube worker is busy.
No credentials, account information, arbitrary scripts, external network
downloads or protected audio operations are involved.

The APK contains a pinned pure-Python diagnostic wheel archive (Requests,
Mutagen, and Requests' dependencies). The build host downloads universal
wheels via pip; Windows setup now requires Python 3 + pip too. The asset is
copied into a private version-keyed code cache and appended to Python's search
path, without overriding existing modules. No downloader engine is installed.
CI runs the actual diagnostic script against this asset in a clean host venv.
Device execution remains a separate verification step.

The report includes Android metadata probes for MP3/FLAC, Python file/config
and WAV round trips, offline HTTP request preparation/CA loading, Mutagen tag
round trips, 12-job comparisons, 100/500/500-job stress runs, per-run Python
tracemalloc statistics and whole-process PSS before/after and sampled every
500 ms. Stress timings include tracing overhead; PSS is not an exact peak
or isolated Python memory. A repeated run cannot prove absence of leaks.

## Test background (20 s)
Tap the separate button, press Home, wait 25 seconds, and return to Cavey.
The report includes a fixed 20-tick heartbeat and overlap with Flutter's
observed paused interval. It marks the observation passed only when the
worker finished during at least five seconds of overlap. Other outcomes
are inconclusive. This does not implement a foreground service, wake lock,
process restart recovery, or guarantee operation under OS process killing.

Copy each JSON report and share it separately. The hidden gesture is a
discovery mechanism, not access control.
