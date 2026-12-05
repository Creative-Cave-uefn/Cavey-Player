# Android device diagnostics

Settings → Updates and version → tap the installed version row five times
within five seconds → Secret settings → Run tests.

The fixed, offline diagnostic executes inside the same Android process and
serialized Python worker as the existing YouTube adapter. It refuses to run
while the native worker is busy. No credentials, account information, arbitrary
scripts, network downloads or protected audio operations are involved.

The JSON report includes Android SDK, supported ABI list, Python version/machine,
local filesystem and PCM WAV checks, three bounded CPU worker tests, optional
imports of requests and Mutagen, Mutagen MP3/FLAC tag round trips if available,
and native Android metadata tests using repository fixtures. The fixture copies
are deleted afterwards. Memory figures are whole-process PSS snapshots, not peak
Python RAM; worker measurements are not network throughput benchmarks.

Mutagen is not added to the APK by this feature. Missing dependencies are
reported as skipped. Native metadata checks are not a full audio decode test.
No background service or resume test is implemented in this first diagnostic.
The hidden gesture is a discovery mechanism, not an access-control boundary.

Linux and Windows setup scripts both package the fixed script and fixtures.
Copy the JSON report and share it for interpretation.
