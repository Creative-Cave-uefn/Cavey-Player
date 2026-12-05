# Catalog-assisted import of owned audio (Android)

Source review: user-supplied deezer-downloader 2.15.0 archive:
- deezer.py lines 250–303: independent MP3/FLAC tag and cover operation;
- web/music_backend.py lines 69–77: filename sanitization;
- threadpool_queue.py lines 9–100: task scheduling;
- configuration.py lines 9–53: standalone application configuration.

The supplied archive has no license file, so these independent operations are
implemented against Mutagen's API rather than copying the upstream source
verbatim. The existing Cavey public catalog, account/folder selection,
upload progress, deduplication and deferred upload queue remain the
application-owned mechanisms. The upstream web/CLI configuration and service
engine are not included.

Open a catalog track, album or playlist; choose "Import with Deezer tags" or
the file icon beside a track. Select the destination folder and exactly one
owned MP3/FLAC matching that track. The original picker file is a private copy.
The fixed native operation validates the media format and duration, applies
known catalog fields and optionally a public catalog artwork, verifies the
tags, and returns a separate file for the existing manual upload workflow.
It never fetches audio or executes an arbitrary script. An unknown duration
is not proof of a matching recording, and a matching duration alone cannot
identify audio. The user's choice is required. Invalid data does not produce
an upload. Only the supplied private local copies are cleaned after upload;
deferred uploads are retained by Cavey's existing UploadQueue.

Limitations: one file per selection; no automatic pairing of album/playlist
files, no replacement of the prior standalone Deezer download service, no
provider-specific acquisition/authorization or protected-stream handling.
The original queue is not vendored: the existing serialized worker and
library upload queue are reused. The existing diagnostic wheel bundle
provides Mutagen. On-device and CI verification are required.
