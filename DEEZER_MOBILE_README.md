# Deezer Mobile Download Integration

## Что было добавлено

### 1. Python-мост (`tool/android/deezer_bridge.py`)

Скачивает **полный трек** с Deezer через:
- `requests` — HTTP-запросы (из bundled wheels)
- `pycryptodome` — Blowfish-дешифрование (C-расширение, добавлено в requirements)
- `mutagen` — запись метаданных (из bundled wheels)

**Функция:** `deezer_download(arl, track_id, quality, output_dir) -> dict`

**Возвращает:**
```json
{
  "path": "/path/to/downloaded.mp3",
  "seconds": 180,
  "format": "mp3",
  "error": null
}
```

### 2. Kotlin-обёртка (`tool/android/CaveyDeezer.kt`)

Запускает Python-скрипт через Chaquopy (как `CaveyLocalAudio`).

### 3. MethodChannel (`MainActivity.kt`)

Новый channel `cavey/deezer` с методом `download`.

### 4. Dart-мост (`lib/mobile/mobile_deezer_download.dart`)

Обёртка над MethodChannel для вызова из Dart.

### 5. Интеграция в `deezer_mobile_download.dart`

Заменён старый путь (`cdns-preview-1.deezer.com/streamer/{id}.mp3`) на новый
(`MobileDeezerDownload.download`).

## Как работает

1. Пользователь задаёт ARL-куку в настройках
2. При скачивании трека вызывается `MobileDeezerDownload.download`
3. Dart передаёт ARL, track_id, quality в Kotlin через MethodChannel
4. Kotlin запускает Python-скрипт через Chaquopy
5. Python:
   - Получает `license_token` из ARL
   - Скачивает трек через `get_url` API
   - Расшифровывает Blowfish (BF_CBC_STRIPE)
   - Пишет метаданные через mutagen
   - Возвращает путь к файлу
6. Dart получает путь и загружает файл в библиотеку

## Требования

- **ARL-кука** (Deezer premium или free)
- **pycryptodome** в `diagnostic-requirements.txt` (C-расширение)
- **Chaquopy** в Android-приложении

## Ограничения

- Только **один трек за раз** (Python-воркер сериализован)
- **Blowfish** — чистый Python (медленный, но рабочий)
- **Нет параллельных загрузок** (как в YouTube)

## Тестирование

```bash
# Проверить, что скрипт работает:
python -c "
import importlib.util
spec = importlib.util.spec_from_file_location('bridge', 'tool/android/deezer_bridge.py')
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)
result = bridge.deezer_download('INVALID', 12345, 'mp3', '/tmp')
print(result)
"
```
