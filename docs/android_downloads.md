# Android: YouTube и Deezer (mobile/next)

- Native YouTube adapter: single authorized video, public metadata search (15),
  public playlists (first 100 entries); manually select audio to add to queue.
- Durable sequential queue, canonical video ID + folder/account deduplication,
  progress, cooperative cancellation, explicit retry after process restart.
  Exact audio file duplicate check uses the library's existing MD5 records
  and streaming file hashing in a separate Dart isolate.
- Downloaded file checkpoint before uploading to Drive. Deferred broker upload
  is handed off to existing UploadQueue; never mark it as a completed upload.
- Account/hub must match when retrying. Removing history does not remove local files.
- Deezer uses public track, album, playlist metadata and previews, matching
  library audio, and explicitly selected owned-file import. Full audio export
  from Deezer is available via ARL cookie: the user pastes their ARL into the
  downloads settings, and the app downloads the full MP3 stream from Deezer's
  CDN using the native Android HTTP stack, then uploads it to the shared
  library via the same broker as YouTube. No Python or process runner needed.
  Without ARL only the 30-second preview is available.
- Both sources accessible from the new music downloads screen. Deezer-to-YouTube
  lookup is an explicit user choice, not automatic fallback or mislabeled download.
- No Windows pipeline/process runner is embedded; concepts from Host/Job and
  the existing library/cache/upload services are reused. Desktop and mobile
  implementations are not yet a shared Dart package.
- Native background service/WorkManager not implemented: download continues
  after closing the page while Cavey is alive. Running/queued jobs restore
  interrupted on restart, because broker commit status may be unknown.
- Partial native download is discarded on cancellation; retry can reuse a
  fully downloaded file. No HTTP byte-level resume for YouTube.
- Verify on device: search, selection, queue multiple tracks, cooperative
  cancel, restart, retry retained file, deferred Drive, catalog-only Deezer.
