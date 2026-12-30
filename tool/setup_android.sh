#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Generate Android runner for a Flutter project that was originally Windows-only.
if [ ! -f android/app/src/main/AndroidManifest.xml ]; then
  flutter create --no-pub --platforms=android --org app.cavey --project-name cave_player .
fi

python3 - <<'PY'
from pathlib import Path
import xml.etree.ElementTree as ET

manifest = Path("android/app/src/main/AndroidManifest.xml")
ANDROID = "http://schemas.android.com/apk/res/android"
ET.register_namespace("android", ANDROID)
tree = ET.parse(manifest)
root = tree.getroot()
permissions = {p.get(f"{{{ANDROID}}}name") for p in root.findall("uses-permission")}
if "android.permission.INTERNET" not in permissions:
    root.insert(0, ET.Element("uses-permission", {f"{{{ANDROID}}}name": "android.permission.INTERNET"}))
application = root.find("application")
if application is None:
    raise RuntimeError("AndroidManifest.xml has no application")
application.set(f"{{{ANDROID}}}label", "Cavey Player")
# The shared media engine uses HTTP only for its local 127.0.0.1 stream proxy.
application.set(f"{{{ANDROID}}}usesCleartextTraffic", "true")
# Native embedded CPython libraries must remain loadable on Android.
application.set(f"{{{ANDROID}}}extractNativeLibs", "true")
application.set(f"{{{ANDROID}}}icon", "@mipmap/ic_launcher")
# Установка обновлений из приложения
for perm in ("android.permission.REQUEST_INSTALL_PACKAGES", "android.permission.WAKE_LOCK",
             "android.permission.FOREGROUND_SERVICE", "android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK",
             "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
             "android.permission.POST_NOTIFICATIONS"):
    if perm not in permissions:
        root.insert(0, ET.Element("uses-permission", {f"{{{ANDROID}}}name": perm}))
if not any(p.get(f"{{{ANDROID}}}name") == "androidx.core.content.FileProvider" for p in application.findall("provider")):
    prov = ET.SubElement(application, "provider", {
        f"{{{ANDROID}}}name": "androidx.core.content.FileProvider",
        f"{{{ANDROID}}}authorities": "${applicationId}.fileprovider",
        f"{{{ANDROID}}}exported": "false",
        f"{{{ANDROID}}}grantUriPermissions": "true",
    })
    ET.SubElement(prov, "meta-data", {
        f"{{{ANDROID}}}name": "android.support.FILE_PROVIDER_PATHS",
        f"{{{ANDROID}}}resource": "@xml/file_paths",
    })
# Управление плеером из системы: служба воспроизведения и приёмник кнопок наушников (audio_service)
if not any(x.get(f"{{{ANDROID}}}name") == "com.ryanheise.audioservice.AudioService" for x in application.findall("service")):
    svc = ET.SubElement(application, "service", {
        f"{{{ANDROID}}}name": "com.ryanheise.audioservice.AudioService",
        f"{{{ANDROID}}}foregroundServiceType": "mediaPlayback",
        f"{{{ANDROID}}}exported": "true",
    })
    f = ET.SubElement(svc, "intent-filter")
    ET.SubElement(f, "action", {f"{{{ANDROID}}}name": "android.media.browse.MediaBrowserService"})
    rcv = ET.SubElement(application, "receiver", {
        f"{{{ANDROID}}}name": "com.ryanheise.audioservice.MediaButtonReceiver",
        f"{{{ANDROID}}}exported": "true",
    })
    f = ET.SubElement(rcv, "intent-filter")
    ET.SubElement(f, "action", {f"{{{ANDROID}}}name": "android.intent.action.MEDIA_BUTTON"})
# Foreground-сервис на время очереди загрузок: не даёт Android усыпить/убить приложение в фоне
if not any(x.get(f"{{{ANDROID}}}name") == "app.cavey.cave_player.CaveyDownloadService" for x in application.findall("service")):
    ET.SubElement(application, "service", {
        f"{{{ANDROID}}}name": "app.cavey.cave_player.CaveyDownloadService",
        f"{{{ANDROID}}}foregroundServiceType": "dataSync",
        f"{{{ANDROID}}}exported": "false",
    })
# Вход через браузер: возврат в приложение по схеме из Android Client ID (если он задан)
import os
cid = os.environ.get("GOOGLE_ANDROID_CLIENT_ID", "").strip()
if cid:
    scheme = "com.googleusercontent.apps." + cid.replace(".apps.googleusercontent.com", "")
    activity = application.find("activity")
    has = any(d.get(f"{{{ANDROID}}}scheme") == scheme for d in activity.iter("data"))
    if not has:
        f = ET.SubElement(activity, "intent-filter")
        ET.SubElement(f, "action", {f"{{{ANDROID}}}name": "android.intent.action.VIEW"})
        ET.SubElement(f, "category", {f"{{{ANDROID}}}name": "android.intent.category.DEFAULT"})
        ET.SubElement(f, "category", {f"{{{ANDROID}}}name": "android.intent.category.BROWSABLE"})
        ET.SubElement(f, "data", {f"{{{ANDROID}}}scheme": scheme})
        # Ссылка входа не должна уходить в навигацию Flutter как маршрут
        ET.SubElement(activity, "meta-data", {f"{{{ANDROID}}}name": "flutter_deeply_linking_enabled", f"{{{ANDROID}}}value": "false"})
# «Поделиться» → Cavey: ссылки и аудиофайлы из других приложений
activity = application.find("activity")
def has_share(kind):
    for f in activity.findall("intent-filter"):
        if any(d.get(f"{{{ANDROID}}}mimeType") == kind for d in f.findall("data")):
            return True
    return False
for action, kind in (("android.intent.action.SEND", "text/plain"), ("android.intent.action.SEND", "audio/*"),
                     ("android.intent.action.SEND_MULTIPLE", "audio/*")):
    if any(d.get(f"{{{ANDROID}}}mimeType") == kind and f.find("action").get(f"{{{ANDROID}}}name") == action
           for f in activity.findall("intent-filter") for d in f.findall("data")):
        continue
    f = ET.SubElement(activity, "intent-filter")
    ET.SubElement(f, "action", {f"{{{ANDROID}}}name": action})
    ET.SubElement(f, "category", {f"{{{ANDROID}}}name": "android.intent.category.DEFAULT"})
    ET.SubElement(f, "data", {f"{{{ANDROID}}}mimeType": kind})
# Deep links shared from Cavey use the same scheme as desktop.
if not any(d.get(f"{{{ANDROID}}}scheme") == "caveplayer" for d in activity.iter("data")):
    f = ET.SubElement(activity, "intent-filter")
    ET.SubElement(f, "action", {f"{{{ANDROID}}}name": "android.intent.action.VIEW"})
    ET.SubElement(f, "category", {f"{{{ANDROID}}}name": "android.intent.category.DEFAULT"})
    ET.SubElement(f, "category", {f"{{{ANDROID}}}name": "android.intent.category.BROWSABLE"})
    ET.SubElement(f, "data", {f"{{{ANDROID}}}scheme": "caveplayer"})
if not any(m.get(f"{{{ANDROID}}}name") == "flutter_deeply_linking_enabled" for m in activity.findall("meta-data")):
    ET.SubElement(activity, "meta-data", {f"{{{ANDROID}}}name": "flutter_deeply_linking_enabled", f"{{{ANDROID}}}value": "false"})
# Виджеты рабочего стола
for cls, label, info in ((".PlateWidget", "Cavey: плашка", "cavey_widget_plate_info"),
                         (".NowPlayingWidget", "Cavey: сейчас играет", "cavey_widget_now_info"),
                         (".CoverWidget", "Cavey: обложка", "cavey_widget_cover_info"),
                         (".WaveWidget", "Cavey: Моя волна", "cavey_widget_wave_info")):
    if any(r.get(f"{{{ANDROID}}}name") == cls for r in application.findall("receiver")):
        continue
    r = ET.SubElement(application, "receiver", {
        f"{{{ANDROID}}}name": cls,
        f"{{{ANDROID}}}label": label,
        f"{{{ANDROID}}}exported": "true",
    })
    f = ET.SubElement(r, "intent-filter")
    ET.SubElement(f, "action", {f"{{{ANDROID}}}name": "android.appwidget.action.APPWIDGET_UPDATE"})
    ET.SubElement(r, "meta-data", {
        f"{{{ANDROID}}}name": "android.appwidget.provider",
        f"{{{ANDROID}}}resource": f"@xml/{info}",
    })
tree.write(manifest, encoding="utf-8", xml_declaration=True)
print("Android runner ready: app.cavey.cave_player")
PY

# Иконка приложения из assets/icon.png
python3 -m pip install --quiet --break-system-packages pillow 2>/dev/null || python3 -m pip install --quiet pillow
python3 - <<'PY'
from pathlib import Path
from PIL import Image
src = Image.open("assets/icon.png").convert("RGBA")
for name, px in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)):
    d = Path(f"android/app/src/main/res/mipmap-{name}")
    d.mkdir(parents=True, exist_ok=True)
    src.resize((px, px), Image.LANCZOS).save(d / "ic_launcher.png")
PY

# Нативная часть: установщик обновлений, FileProvider, подпись постоянным ключом
mkdir -p android/app/src/main/res/xml
cp tool/android/file_paths.xml android/app/src/main/res/xml/file_paths.xml
for f in android/app/src/main/kotlin/app/cavey/cave_player/MainActivity.kt \
         android/app/src/main/java/app/cavey/cave_player/MainActivity.java; do
  [ -f "$f" ] && rm -f "$f"
done
mkdir -p android/app/src/main/kotlin/app/cavey/cave_player
cp tool/android/MainActivity.kt android/app/src/main/kotlin/app/cavey/cave_player/MainActivity.kt
cp tool/android/CaveyWidgets.kt android/app/src/main/kotlin/app/cavey/cave_player/CaveyWidgets.kt
cp tool/android/CaveyAmbient.kt android/app/src/main/kotlin/app/cavey/cave_player/CaveyAmbient.kt
cp tool/android/CaveyNet.kt android/app/src/main/kotlin/app/cavey/cave_player/CaveyNet.kt
cp tool/android/CaveyAudio.kt android/app/src/main/kotlin/app/cavey/cave_player/CaveyAudio.kt
cp tool/android/CaveyRuntimeDiagnostics.kt android/app/src/main/kotlin/app/cavey/cave_player/CaveyRuntimeDiagnostics.kt
cp tool/android/CaveyLocalAudio.kt android/app/src/main/kotlin/app/cavey/cave_player/CaveyLocalAudio.kt
cp tool/android/CaveyDeezer.kt android/app/src/main/kotlin/app/cavey/cave_player/CaveyDeezer.kt
cp tool/android/CaveyDownloadService.kt android/app/src/main/kotlin/app/cavey/cave_player/CaveyDownloadService.kt
mkdir -p android/app/src/main/assets/cavey_diagnostics
cp tool/android/runtime_diagnostics.py tool/android/local_audio_tags.py tool/android/deezer_bridge.py test/fixtures/a.mp3 test/fixtures/c.flac android/app/src/main/assets/cavey_diagnostics/
python3 tool/build_diagnostic_python.py android/app/src/main/assets/cavey_diagnostics/dependencies.zip
# Виджеты, значки уведомления: разметка и картинки
for d in drawable layout xml values values-v31; do
  mkdir -p "android/app/src/main/res/$d"
  cp tool/android/res/$d/*.xml "android/app/src/main/res/$d/"
done
# Заставка до Android 12: чёрный фон и знак по центру (как первый кадр приложения)
for d in drawable drawable-v21; do
  mkdir -p "android/app/src/main/res/$d"
  cp tool/android/launch_background.xml "android/app/src/main/res/$d/launch_background.xml"
done
mkdir -p "$HOME/.gradle/init.d"
cp tool/android/signing.init.gradle "$HOME/.gradle/init.d/cavey-signing.gradle"

# Install the MIT-licensed Android on-device extractor into the generated
# Flutter Android runner. Only Android gets this dependency; Windows is unchanged.
python3 - <<'PY'
from pathlib import Path

base = Path("android/app")
gradle = next((p for p in (base / "build.gradle.kts", base / "build.gradle") if p.exists()), None)
if gradle is None:
    raise RuntimeError("Android Gradle project has not been generated")
text = gradle.read_text(encoding="utf-8")
artifact = "dev.ffmpegkit-maintained:yt-dlp-android:2.0.2"
if artifact not in text:
    if gradle.suffix == ".kts":
        text += '\n// Cavey Android: on-device YouTube audio extractor.\ndependencies {\n    implementation("' + artifact + '")\n}\n'
    else:
        text += "\n// Cavey Android: on-device YouTube audio extractor.\ndependencies {\n    implementation '" + artifact + "'\n}\n"
    gradle.write_text(text, encoding="utf-8")
print("Android yt-dlp dependency installed")
PY

# Android audio engine (tool/android/CaveyAudio.kt): Media3 ExoPlayer
python3 - <<'PY'
from pathlib import Path

base = Path("android/app")
gradle = next((p for p in (base / "build.gradle.kts", base / "build.gradle") if p.exists()), None)
text = gradle.read_text(encoding="utf-8")
artifact = "androidx.media3:media3-exoplayer:1.4.1"
if artifact not in text:
    if gradle.suffix == ".kts":
        text += "\n// Cavey Android: audio engine.\ndependencies {\n    implementation(\"" + artifact + "\")\n}\n"
    else:
        text += "\n// Cavey Android: audio engine.\ndependencies {\n    implementation '" + artifact + "'\n}\n"
    gradle.write_text(text, encoding="utf-8")
print("Android Media3 dependency installed")
PY

# Flutter 3.27 создаёт проект с Kotlin 1.8.22, AGP 8.1 и SDK 35, а сканеру QR (mobile_scanner, CameraX 1.5)
# и плагинам нужны Kotlin 2.1, AGP 8.6+ и SDK 36. Версии меняем вместе: AGP 8.9.1 требует Gradle 8.11.1
python3 - <<'PY'
from pathlib import Path
import re

def edit(names, rules):
    p = next(x for x in map(Path, names) if x.exists())
    text = p.read_text(encoding="utf-8")
    for pattern, value in rules:
        text, n = re.subn(pattern, lambda m: m.group(1) + value, text)
        if n != 1:
            raise RuntimeError(f"{p}: expected one match for {pattern}, got {n}")
    p.write_text(text, encoding="utf-8")

edit(["android/settings.gradle.kts", "android/settings.gradle"], [
    (r'(org\.jetbrains\.kotlin\.android"\)?\s+version\s+")[^"]+', "2.1.0"),
    (r'(com\.android\.application"\)?\s+version\s+")[^"]+', "8.9.1"),
])
edit(["android/gradle/wrapper/gradle-wrapper.properties"], [(r"(distributions/gradle-)[^\s]+", "8.11.1-all.zip")])
edit(["android/app/build.gradle.kts", "android/app/build.gradle"], [(r"(compileSdk\s*=\s*)[\w.]+", "36")])
print("Kotlin 2.1.0, AGP 8.9.1, Gradle 8.11.1, compileSdk 36")
PY

# Reusable Gradle task outputs; no configuration cache (Flutter/plugin compatibility).
python3 - <<'PY'
from pathlib import Path
p = Path("android/gradle.properties")
text = p.read_text(encoding="utf-8") if p.exists() else ""
lines = [line for line in text.splitlines()
         if line.split("=", 1)[0].strip() not in ("org.gradle.caching", "org.gradle.parallel")]
lines += ["org.gradle.caching=true", "org.gradle.parallel=true"]
p.write_text("\n".join(lines) + "\n", encoding="utf-8")
PY

flutter pub get
