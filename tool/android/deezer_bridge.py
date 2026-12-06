"""Мобильный мост для скачивания треков Deezer.

Использует:
  - requests (из bundled wheels)
  - mutagen (из bundled wheels)
  - Android JCA Blowfish

Вход:
  scope['deezer_download'](arl, track_id, quality, output_dir) -> dict

Выход (JSON):
  {"path": "...", "seconds": 180, "format": "mp3", "error": null}
  {"path": null, "seconds": 0, "format": null, "error": "reason"}
"""
import hashlib
import json
import re
from html.parser import HTMLParser
from pathlib import Path

import requests
from java import jclass

# ─── Blowfish (Android JCA) ──────────────────────────────────────────────────

_BF_IV = bytes([0, 1, 2, 3, 4, 5, 6, 7])

def _bf_cbc_stripe_decrypt(data: bytes, key) -> bytes:
    """Расшифрует BF_CBC_STRIPE: каждый третий блок 2048 байт расшифрован отдельно."""
    if isinstance(key, str):
        key = key.encode()
    out = bytearray()
    block_size = 2048
    i = 0
    for offset in range(0, len(data), block_size):
        chunk = data[offset:offset + block_size]
        if i % 3 == 0 and len(chunk) == block_size:
            # Каждый блок расшифровывается как отдельная CBC-сессия с фиксированным IV
            cipher = jclass("javax.crypto.Cipher").getInstance("Blowfish/CBC/NoPadding")
            secret = jclass("javax.crypto.spec.SecretKeySpec")(key, "Blowfish")
            iv = jclass("javax.crypto.spec.IvParameterSpec")(_BF_IV)
            cipher.init(2, secret, iv)
            chunk = bytes(cipher.doFinal(chunk))
        out.extend(chunk)
        i += 1
    return bytes(out)

def _calcbfkey(song_id: int) -> bytes:
    """Рассчитает ключ Blowfish для трека."""
    key_const = b"g4el58wc0zvf9na1"
    songid_md5 = hashlib.md5(str(song_id).encode()).hexdigest()
    return bytes(ord(songid_md5[i]) ^ ord(songid_md5[i + 16]) ^ key_const[i]
                 for i in range(16))

# ─── Сессия Deezer ────────────────────────────────────────────────────────────

USER_AGENT = "Mozilla/5.0 (X11; Linux i686; rv:135.0) Gecko/20100101 Firefox/135.0"

class _ScriptExtractor(HTMLParser):
    def __init__(self):
        super().__init__()
        self.scripts = []
        self._in_script = False

    def handle_starttag(self, tag, attrs):
        if tag.lower() == "script":
            self._in_script = True

    def handle_data(self, data):
        if self._in_script:
            self.scripts.append(data)

    def handle_endtag(self, tag):
        if tag.lower() == "script":
            self._in_script = False

def _get_user_data(session: requests.Session) -> tuple:
    """Получит license_token и web_sound_quality из ARL-куки."""
    resp = session.get(
        "https://www.deezer.com/ajax/gw-light.php?method=deezer.getUserData"
        "&input=3&api_version=1.0&api_token="
    )
    resp.raise_for_status()
    options = resp.json()["results"]["USER"]["OPTIONS"]
    return options["license_token"], options["web_sound_quality"]

def _set_quality(quality: str, web_sound_quality: dict) -> str:
    """Выберёт формат: FLAC если premium, иначе MP3."""
    flac_ok = web_sound_quality.get("lossless") is True
    if flac_ok and quality == "flac":
        return "FLAC"
    elif flac_ok:
        return "MP3_320"
    else:
        return "MP3_128"

def _get_track_token(session: requests.Session, track_id: int) -> dict:
    """Извлечёт TRACK_TOKEN и FALLBACK из HTML страницы Deezer."""
    url = f"https://www.deezer.com/us/track/{track_id}"
    resp = session.get(url)
    if resp.status_code == 404:
        raise ValueError(f"Track {track_id} not found (404)")
    if "MD5_ORIGIN" not in resp.text:
        raise PermissionError("Not logged in (no MD5_ORIGIN in response)")

    parser = _ScriptExtractor()
    parser.feed(resp.text)
    parser.close()

    for script in parser.scripts:
        match = re.search(r'\{"DATA":.*', script)
        if match:
            state = json.loads(match.group())
            return state["DATA"]
    raise ValueError("Could not extract track data from Deezer page")

def _get_song_url(session: requests.Session, license_token: str,
                  track_token: str, sound_format: str) -> str:
    """Получит URL для скачивания полного трека."""
    resp = session.post(
        "https://media.deezer.com/v1/get_url",
        json={
            "license_token": license_token,
            "media": [{
                "type": "FULL",
                "formats": [{"cipher": "BF_CBC_STRIPE", "format": sound_format}]
            }],
            "track_tokens": [track_token]
        },
        headers={"User-Agent": USER_AGENT}
    )
    resp.raise_for_status()
    data = resp.json()

    if not data.get("data") or "errors" in data["data"][0]:
        err = data["data"][0].get("errors", [{}])[0].get("message", "unknown")
        raise ValueError(f"Could not get download URL: {err}")
    if len(data["data"][0]["media"]) == 0:
        raise ValueError("No media in API response")

    return data["data"][0]["media"][0]["sources"][0]["url"]

# ─── Скачивание ───────────────────────────────────────────────────────────────

def _download_and_decrypt(session: requests.Session, url: str, key: str,
                          output_path: Path) -> None:
    """Скачает и расшифрует трек в файл."""
    with session.get(url, stream=True) as resp:
        resp.raise_for_status()
        decrypted = _bf_cbc_stripe_decrypt(resp.content, key)
        output_path.write_bytes(decrypted)

def _write_metadata(output_path: Path, song: dict, is_flac: bool) -> int:
    """Запишет метаданные через mutagen. Вернёт длительность в секундах."""
    from mutagen.flac import FLAC, Picture as FlacPicture
    from mutagen.mp3 import MP3
    from mutagen.id3 import ID3, TIT2, TALB, TPE1, TPE2, TPOS, TRCK, TDRC, APIC

    if is_flac:
        audio = FLAC(str(output_path))
    else:
        audio = MP3(str(output_path))

    seconds = int(audio.info.length) if hasattr(audio.info, "length") else 0

    def set_tag(key, value):
        if not value:
            return
        if is_flac:
            audio[key] = value
        else:
            if key == "artist":
                audio["TPE1"] = TPE1(encoding=3, text=value)
            elif key == "title":
                audio["TIT2"] = TIT2(encoding=3, text=value)
            elif key == "album":
                audio["TALB"] = TALB(encoding=3, text=value)
            elif key == "albumartist":
                audio["TPE2"] = TPE2(encoding=3, text=value)
            elif key == "tracknumber":
                audio["TRCK"] = TRCK(encoding=3, text=value)
            elif key == "discnumber":
                audio["TPOS"] = TPOS(encoding=3, text=value)
            elif key == "date":
                audio["TDRC"] = TDRC(encoding=3, text=value)
            else:
                audio[key] = value

    set_tag("artist", song.get("ART_NAME"))
    set_tag("title", song.get("SNG_TITLE"))
    set_tag("album", song.get("ALB_TITLE"))
    set_tag("albumartist", song.get("ALB_ART_NAME") or song.get("ART_NAME"))
    set_tag("tracknumber", str(song.get("TRACK_NUMBER", "")))
    set_tag("discnumber", str(song.get("DISK_NUMBER", "")))

    # Обложка
    pic_id = song.get("ALB_PICTURE")
    if pic_id:
        pic_url = f"https://e-cdns-images.dzcdn.net/images/cover/{pic_id}/1200x1200.jpg"
        try:
            pic_resp = session_get = requests.get(pic_url, timeout=10)
            if pic_resp.status_code == 200:
                if is_flac:
                    audio["metadata_block"] = FlacPicture()
                    audio["metadata_block"].type = 3
                    audio["metadata_block"].data = pic_resp.content
                else:
                    audio["APIC"] = APIC(
                        encoding=3, mime="image/jpeg", type=3,
                        desc="Cover", data=pic_resp.content
                    )
        except Exception:
            pass  # Обложка — необязательна

    if is_flac:
        audio.save()
    else:
        audio.save(v2_version=3)

    return seconds

# ─── Публичное API ─────────────────────────────────────────────────────────────

def deezer_download(arl: str, track_id: int, quality: str, output_dir: str) -> dict:
    """Скачает полный трек с Deezer и запишет в output_dir.

    Args:
        arl: ARL-кука (64+ hex символов)
        track_id: ID трека на Deezer
        quality: "mp3" или "flac"
        output_dir: Каталог для сохранения файла

    Returns:
        dict: {"path": str, "seconds": int, "format": str, "error": str|None}
    """
    try:
        # Валидация
        if len(arl) < 20 or arl == "PASTE_ARL_COOKIE_HERE":
            return {"path": None, "seconds": 0, "format": None,
                    "error": "Invalid ARL cookie"}
        quality = quality.lower().strip()
        if quality not in ("mp3", "flac"):
            quality = "mp3"

        # Сессия
        session = requests.Session()
        session.headers.update({
            "User-Agent": USER_AGENT,
            "Referer": "https://www.deezer.com/",
            "Cookie": f"arl={arl}",
        })

        # Получаем license_token и качество
        license_token, web_sound_quality = _get_user_data(session)
        sound_format = _set_quality(quality, web_sound_quality)
        is_flac = sound_format == "FLAC"
        ext = "flac" if is_flac else "mp3"

        # Получаем данные трека (TRACK_TOKEN, FALLBACK)
        song = _get_track_token(session, track_id)
        track_token = song.get("TRACK_TOKEN")
        if not track_token:
            return {"path": None, "seconds": 0, "format": None,
                    "error": "No track token found"}

        # Получаем URL для скачивания
        try:
            url = _get_song_url(session, license_token, track_token, sound_format)
        except Exception:
            # Fallback
            fallback = song.get("FALLBACK")
            if fallback and fallback.get("TRACK_TOKEN"):
                url = _get_song_url(session, license_token,
                                    fallback["TRACK_TOKEN"], sound_format)
                song = fallback
            else:
                raise

        # Ключ Blowfish
        sng_id = song.get("SNG_ID", track_id)
        bf_key = _calcbfkey(sng_id)

        # Путь к файлу
        out_dir = Path(output_dir)
        out_dir.mkdir(parents=True, exist_ok=True)
        artist = re.sub(r'[<>:"/\\|?*\x00-\x1f]', '', song.get("ART_NAME", "Unknown"))
        title = re.sub(r'[<>:"/\\|?*\x00-\x1f]', '', song.get("SNG_TITLE", "Unknown"))
        stem = f"{artist} - {title}"[:120]
        filename = f"{sng_id}_{stem}.{ext}"
        output_path = out_dir / filename

        # Скачиваем и расшифровываем
        _download_and_decrypt(session, url, bf_key, output_path)

        # Проверяем аудио до объявления успешной загрузки.
        from mutagen.flac import FLAC
        from mutagen.mp3 import MP3
        try:
            audio = FLAC(str(output_path)) if is_flac else MP3(str(output_path))
            seconds = int(audio.info.length)
            if seconds <= 0:
                raise ValueError("Invalid audio duration")
        except Exception as exc:
            output_path.unlink(missing_ok=True)
            raise ValueError("Downloaded audio is invalid") from exc
        try:
            _write_metadata(output_path, song, is_flac)
        except Exception:
            pass  # Метаданные — необязательны

        return {
            "path": str(output_path),
            "seconds": seconds,
            "format": ext,
            "error": None
        }

    except Exception as e:
        return {
            "path": None,
            "seconds": 0,
            "format": None,
            "error": f"{type(e).__name__}: {e}"
        }
