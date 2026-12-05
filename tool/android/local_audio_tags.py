"""Independent local-file tag editing based on the metadata operation in the
user-supplied deezer-downloader 2.15.0. No service-engine imports or network.
"""
import json
import math
import re
import shutil
import sys
import unicodedata
from pathlib import Path

FIELDS = ("artist", "title", "album", "albumartist", "tracknumber", "discnumber", "date")


def safe_filename(value):
    clean = re.sub(r'[<>:"/\\|?*\x00-\x1f\x7f]', " ", unicodedata.normalize("NFC", value))
    clean = " ".join(clean.split()).strip(" .")
    while len(clean.encode("utf-8")) > 180:
        clean = clean[:-1]
    clean = clean.rstrip(" .")
    if not clean or clean.split(".")[0].upper() in (
        {"CON", "PRN", "AUX", "NUL"} | {f"COM{i}" for i in range(1, 10)} | {f"LPT{i}" for i in range(1, 10)}
    ):
        clean = "_" + clean
    return clean


def _cover(path):
    if not path.is_file() or path.stat().st_size > 8 * 1024 * 1024:
        return None
    data = path.read_bytes()
    if data.startswith(b"\xff\xd8\xff"):
        return "image/jpeg", data
    if data.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png", data
    return None


def prepare_local(input_path, output_directory, tags_json, expected_seconds, cover_path, dependency_zip=None):
    if dependency_zip and dependency_zip not in sys.path:
        sys.path.append(dependency_zip)
    from mutagen import File as open_audio
    from mutagen.mp3 import MP3
    from mutagen.flac import FLAC, Picture
    from mutagen.id3 import TPE1, TIT2, TALB, TPE2, TRCK, TPOS, TDRC, APIC, PictureType

    source = Path(input_path)
    output = Path(output_directory)
    raw = json.loads(tags_json)
    tags = {key: raw[key].strip() for key in FIELDS
            if isinstance(raw.get(key), str) and raw[key].strip() and len(raw[key]) <= 1024}
    if not tags.get("artist") or not tags.get("title"):
        return json.dumps({"error": "metadata"})
    try:
        original = open_audio(source)
        if not isinstance(original, (MP3, FLAC)):
            return json.dumps({"error": "format"})
        duration = original.info.length
        if not math.isfinite(duration) or duration <= 0:
            return json.dumps({"error": "format"})
    except Exception:
        return json.dumps({"error": "format"})
    if expected_seconds > 0 and abs(duration - expected_seconds) > 3:
        return json.dumps({"error": "duration"})
    ext = ".mp3" if isinstance(original, MP3) else ".flac"
    dest = output / (safe_filename(tags["artist"] + " - " + tags["title"]) + ext)
    if dest.exists():
        raise FileExistsError("Output already exists")
    artwork = _cover(Path(cover_path))
    try:
        shutil.copyfile(source, dest)
        audio = open_audio(dest)
        if isinstance(audio, MP3):
            if audio.tags is None:
                audio.add_tags()
            frames = dict(artist=TPE1, title=TIT2, album=TALB, albumartist=TPE2,
                          tracknumber=TRCK, discnumber=TPOS, date=TDRC)
            for name, value in tags.items():
                frame = frames[name]
                audio.tags.setall(frame.__name__, [frame(encoding=3, text=[value])])
            if artwork:
                for picture in list(audio.tags.getall("APIC")):
                    if picture.type == PictureType.COVER_FRONT:
                        del audio.tags[picture.HashKey]
                audio.tags.add(APIC(encoding=3, mime=artwork[0], type=PictureType.COVER_FRONT,
                                    desc="Cavey cover", data=artwork[1]))
            audio.save(v2_version=3)
        else:
            for name, value in tags.items():
                audio[name] = value
            if artwork:
                other_pictures = [p for p in audio.pictures if p.type != PictureType.COVER_FRONT]
                audio.clear_pictures()
                for picture in other_pictures:
                    audio.add_picture(picture)
                picture = Picture()
                picture.type = PictureType.COVER_FRONT
                picture.mime, picture.data = artwork
                picture.desc = "Cavey cover"
                audio.add_picture(picture)
            audio.save()
        verified = open_audio(dest)
        if type(verified) is not type(original) or abs(verified.info.length - duration) > 0.05:
            raise ValueError("Audio duration changed")
        if isinstance(verified, MP3):
            if any(str(verified.tags[frames[key].__name__]) != value for key, value in tags.items()):
                raise ValueError("Tag verification failed")
        elif any(verified[key] != [value] for key, value in tags.items()):
            raise ValueError("Tag verification failed")
        return json.dumps({"path": str(dest), "seconds": duration, "format": ext[1:]})
    except Exception:
        dest.unlink(missing_ok=True)
        raise
