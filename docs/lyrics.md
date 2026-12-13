# Тексты и загрузчик

Основной онлайн-источник: Better Lyrics (https://docs.betterlyrics.org).
Плеер отправляет /getLyrics четыре поля: название, исполнителя, альбом и целые секунды.
Сохраняет исходный TTML локально, сохраняя пробелы между слогами.
Для ранее сохранённого текста нажмите обновление в панели песни.
Локальные тексты сохраняют приоритет. Если Better Lyrics не нашёл текст или недоступен,
плеер проверяет публичный AMLL TTML API (https://amll.dev/reference/http-api/native)
по названию и исполнителю; затем использует LRCLIB. Совпадение проверяется по
метаданным, предпочтение отдаётся альбому трека, слишком поздние тайминги отклоняются.
Исходный TTML AMLL кэшируется отдельно; старые отрицательные записи перепроверяются.
Уже сохранённый текст LRCLIB можно обновить кнопкой в панели песни.
Автоматические запросы к неработающему desktop API Musixmatch отключены.
Старые проверенные тексты из кэша по-прежнему читаются.

Без API-ключа Better Lyrics обслуживает публичный кэш. Cache miss может вернуть 401;
ключи новым пользователям сейчас не выдаются. Эта ситуация показывается отдельно
и не считается доказательством отсутствия текста. Низкая уверенность совпадения,
невалидный TTML, сетевые ошибки и 429 также не подменяются «успешным» текстом.
Ссылку на Better Lyrics можно открыть в настройках. Кнопка проверки делает свежий
запрос и показывает статус кэша и число сегментов.

## Дополнительные источники

Если Better Lyrics TTML и AMLL не дали результата, Cavey параллельно проверяет QQ Music (QRC), KuGou (LRC), LiriQo и LRCLIB. Из резервных результатов выбирается наивысший уровень настоящих таймингов, без искусственной разбивки слов. LiriQo даёт доступ к NetEase и другим провайдерам через один запрос. Передаются только метаданные песни и случайный постоянный идентификатор установки; исходный провайдер сохраняется и отображается. Сетевые ошибки не записываются как отсутствие текста. Старые отрицательные записи проверяются повторно. Ранее сохранённые тексты остаются доступными, для повторного поиска используйте кнопку обновления текста.

Документация: https://docs.betterlyrics.org/docs/providers и https://github.com/AlFarrizi-Studio/LiriQo (условия: https://github.com/AlFarrizi-Studio/LiriQo/blob/main/TERMS_OF_SERVICE.md). Используйте тексты с соблюдением применимых прав и условий источников.

### Stable karaoke rendering and metadata projection

The vsync/grapheme iteration could cut shaped glyphs, duplicate ink and clip blur at moving selection rectangles. Karaoke now shapes a paragraph once, renders a bounded color sweep, and applies one paragraph alpha mask. Native timing rectangles only control color; they never independently scale or translate glyphs. Rhythm and adaptive envelopes use a bounded coherent line transform (scale capped at 4.5% and available horizontal space), rather than individual letter deformation. Glow is a single low-energy halo. This deliberately prioritizes clean typography over per-letter geometric animation. Cached completed pictures use the same paint path; completion callbacks validate the current layout and playback position. Color transitions no longer rebuild the karaoke paragraph. TTML non-vocal roles and explicit credits/metadata/section headers are filtered on the existing cached and live projection path, preserving raw caches and retained vocal timings; origin labels are no longer shown in the normal lyric options menu. No audio, provider timing, server or background-shader changes. Windows visual verification is still necessary.
