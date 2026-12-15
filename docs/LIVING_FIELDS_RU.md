# «Живой свет» (Living Optical Fields) и микротравлёное стекло

Фон ПК-версии Cavey и стекло панелей. Рисунок «Живой свет» включён по умолчанию
(«Настройки → Внешний вид → Рисунок»). Визуализатор «Рельеф» удалён: у кого он был выбран, тот получает «Живой свет».

## Как устроено

| Подсистема из ТЗ | Где |
|---|---|
| ArtworkAnalyzer | `lib/ui/fields/palette.dart` → `ArtworkInfo`: сетка 32×32 в OKLab, k-means на 6 кластеров (площадь × заметность), насыщенность, светлота, контраст, плотность деталей, центр яркости, симметрия. Считается один раз на обложку по исходнику до размытия (`ambient.dart`, `_blurred`) и кэшируется |
| AdaptivePaletteEngine | `palette.dart` → `FieldPalette.fromArtwork`: роли base / shadow / ambient / primary / secondary / highlight / accent. Gamut mapping в `oklab.dart` (снижение насыщенности, не светлоты). Особые случаи: нет обложки — фирменная палитра, бесцветная — нейтральная, тёплые тени уводятся к красному (без коричневого) |
| VisualStateEngine | `states.dart` → `makeState(FieldKind, FieldDna, variant)`: шесть семейств как наборы параметров одного поля |
| Geometry DNA | `states.dart` → `FieldDna`: seed альбома (общий характер) + seed трека (композиция), мягкое влияние обложки на предпочтения состояний, масштаб, ориентацию, асимметрию, сложность |
| MorphingController | `engine.dart` → критически демпфированные пружины по каждому параметру, `alignTarget` (массы получают ближайшие цели, гаснущие — гаснут на месте, новые появляются там, где будут) |
| GeometryFieldEngine + OpticalRenderer | `shaders/fields.frag`: три анизотропные гауссовы массы с изгибом + отрицательное поле, двухуровневый domain warp, асимметричная кромка, вложенные области (мягкая лестница со сдвигом фазы), цвет в OKLab, широкое рассеивание, ореол, локальная дисперсия только в точке сжатия, мягкое тональное сжатие, виньетка, маска интерфейса |
| GrainRenderer | `shaders/fields_grain.frag`: зерно на каждый физический пиксель, хэш без плитки, неподвижно (не мерцает), в режиме overlay (в чёрном почти нет, в светлом — часть света) |
| AudioMotionController | `engine.dart` → `step()`: бас/середина/верх/уровень из `BeatTracker.bands()`, attack/release, предел 1, доля по профилю |
| CompositionController | `engine.dart` → `frameParams()`: микродвижение (5–15 с), профиль (сдвиг масс к краям, размер, экспозиция), маска под плеером/панелью/шапкой — в шейдере |
| GlassMaterialRenderer | `shaders/glass.frag` + `lib/ui/fields/glass.dart` (`GlassMaterial`, `EtchedGlass`) |
| PerformanceController | `FieldQuality` (Высокое / Сбалансированное / Низкое / Статичное / Выключено), тикер фона (`ambient.dart`), «меньше движения» Windows |

### Кадр

1. Тик фона (`ambient.dart`, `_fieldsFrame`): шаг движка, затем `render()` рисует поле в уменьшенном кадре
   (`toImageSync`, в 2,5–4,5 раза меньше окна) и публикует его в `FieldsEngine.frame`.
2. Фон (`fields_painter.dart`) растягивает кадр на окно и кладёт зерно во всё разрешение.
3. Стекло сэмплирует **тот же кадр без зерна** со своей позиции в окне: двойного шума нет,
   отдельного BackdropFilter у панелей нет.
4. Меню и окна поверх страниц (`GlassPanel`) размывают настоящее содержимое (BackdropFilter), а травлёная
   поверхность ложится сверху.

### Морфинг

- У каждого параметра своя пружина. Смена трека меняет цель и на 6 секунд ускоряет пружину геометрии
  (переход 3–7 с). Палитра идёт своей пружиной (около 2 с), экспозиция — своей (1–2 с).
- Прерванный переход не сбрасывается: пружина продолжает с текущей скоростью к новой цели.
- Палитра интерполируется в OKLCH, оттенок по кратчайшей дуге: противоположные цвета не проходят через серое.
- Состояния сменяются сами каждые 10–25 с (в медиатеке реже, в итогах чаще), без повтора двух последних.
  Первое состояние трека — всегда одно и то же («подпись» трека).
- Фазы микродвижения не зависят от трека, поэтому смена трека не дёргает форму.

### Профили экранов

`fieldProfileFor()` в `engine.dart`: «Сейчас играет» (кинотеатр), «Итоги» (Wrapped), «Главная»
(волна, новое, недавнее) и «Медиатека» (всё остальное). Переход между ними — пружина, форма и цвет не сбрасываются.

## Стекло

Параметры `GlassMaterial`: roughness, microNormalScale, microNormalStrength, refractionStrength, scatteringRadius,
scatteringVariation, transmission, surfaceTint, surfaceReflection, edgeReflection, grainStrength, contrastProtection.

| Профиль | Где | Шероховатость |
|---|---|---|
| `sidebar` — Dark Satin | боковая панель | 0,30 |
| `player` — Micro-Etched | плеер | 0,40 |
| `control` — Fine Frosted | вкладки медиатеки (невыбранные) | 0,20 |
| `menu` — Dense Satin | контекстные меню, подсказки | 0,50 |
| `modal` — Frosted | окна | 0,58 |

Шероховатость видна без зерна: поле микронеровностей смещает выборку (преломление), меняет радиус
рассеивания от точки к точке (6 выборок по повёрнутой спирали) и даёт микротень. Рисунок неровностей
привязан к координатам панели. Текст и иконки рисуются поверх и не преломляются.

## Настройка

**Лаборатория**: пять раз быстро нажать на шестерёнку в шапке → «Секретные настройки» → «Лаборатория
«Живого света»». В ней:

- выбор состояния, цели морфинга, ручной прогресс перехода, автоморфинг, seed;
- тестовые обложки и просмотр семи ролей палитры;
- профиль экрана;
- плотность, деформация, экспозиция, рассеивание, дисперсия, зерно, негативное пространство;
- стекло: шероховатость, преломление, рассеивание и отдельные выключатели зерна, преломления и рассеивания,
  а также гладкое стекло для сравнения;
- кадры в секунду, время подготовки кадра, уровни звука.

**Где менять значения по умолчанию:**

- характер состояний — `makeState()` в `states.dart`;
- профили экранов — `_ProfileVals` в `engine.dart`;
- скорость переходов — `_geoOmega`, `_geoBoost`, пружина палитры (2,1) и экспозиции (2,6) в `engine.dart`;
- тон и оптика — `shaders/fields.frag` (экспозиция, атмосфера, ореол, дисперсия);
- профили стекла — константы в `glass.dart`.

## Проверка

- `flutter test test/fields_test.dart`: палитры (нейтральные обложки, узнаваемый основной цвет, нет коричневых
  теней, охват, переход без серого), ДНК (повтор трека = та же идентичность), различимость шести состояний,
  подбор соответствия масс, непрерывность при быстрой смене треков и профилей, статичный режим, предел звука.
- Снимки настоящим шейдером (в обычный прогон не входят):
  `flutter test test/visual/fields_snap_test.dart --dart-define=fieldsSnap=true` → `build/fields/`:
  `states_*.png` (шесть состояний × палитры), `transitions.png` (морфинг), `profiles.png`, `glass.png`
  и `glass_zoom.png` (гладкое / травлёное без зерна / травлёное с зерном).

## Ограничения

- Только ПК: у телефона свой фон.
- Снимки делаются программным рендером тестов; на видеокарте вид тот же (шейдер тот же), но скорость
  в приложении на реальном железе ещё не мерилась.
- Стекло сэмплирует только фон. Содержимое страницы под боковой панелью и плеером не видно (его там и нет:
  страница заканчивается над плеером). Под меню и окнами содержимое размывается как раньше.
- Звук для реакции берётся из анализа трека на диске (`BeatTracker`): пока трек с VPS не докачан в кэш,
  поле движется без звука.


## Photographic Optics — тестовая итерация

- Независимая хроматическая координата вместо ступеней плотности; аналитический градиент источников управляет локальной фокусировкой и дисперсией.
- Фотографический финиш семплирует чистый буфер, добавляет стабильное зерно с ненулевой амплитудой в тенях. При нулевой настройке проход пропускается.
- Стекло: аналитический градиент value noise (8 хэшей вместо 24), 3–4 семпла рассеивания, направленная фаска, отключение обновлений неподвижного fallback-стекла. Ручная билинейная выборка сохранена для совместимости.
- Внешний вид: компактные группы, четыре пресета и пользовательский режим; Gain до tone mapping, зерно фона, дисперсия, фактура, матовость, преломление и прозрачность стекла сохраняются через settings.view. Старое ambient.bright переиспользовано как Gain. Продвинутые свойства и качество свернуты в отдельные блоки; сброс каждого параметра.
- High / balanced / low: цели 60/30/24 FPS. Адаптивное разрешение реагирует на Flutter rasterDuration с гистерезисом; это не измерение чистого GPU времени. Скрытые окна не запускают статические серии кадров.
- Следующая проверка: сборка Flutter, реальные снимки всех состояний, сравнение p95 raster time, 1080p/1440p/4K и DPR 1/2, GPU/энергопотребление. Цели FPS не подтверждены замерами.

### Исправление повторов в настройках

На Windows зафиксированы визуально повторяющиеся блоки «Движение и качество», хотя в исходнике объявлен один блок. Причина на уровне растеризации не подтверждена. Внешний вид теперь использует отдельный keyed SingleChildScrollView, RepaintBoundary и четыре подстраницы (Фон, Стекло, Движение и качество, Интерфейс). Активна только одна группа, неактивные контролы не остаются в дереве. Добавлен widget-тест смены группы, прокрутки и повторного rebuild. Нужна проверка на реальной Windows-сборке.

### Perceptual palette prototype

Извлечение акцентов по исходной обложке: круговая гистограмма OKLab hue, хрома, локальный и глобальный контраст, пространственная согласованность, минимальное покрытие и различие оттенков. Выбирается наблюдаемый цвет сетки, не средний оттенок между разными цветовыми группами. K-means сохранён для геометрического DNA. Одноцветные обложки не получают искусственный дополнительный оттенок. Шейдер сохраняет два цветовых якоря с плавным узким переходом, а тени, атмосфера и световые максимумы следуют локальному оттенку. Это инженерная эвристика, вдохновлённая Lin & Hanrahan (2013), Jahanian et al. (2015) и исследованиями image prominent colors (doi:10.1002/col.22485), не обученная модель этих работ. Добавлены тесты синтетических обложек с малым синим акцентом и одноцветной палитрой. Нужна проверка на реальных обложках и аппаратный визуальный тест.

### Glass controls follow-up

Усилены базовое макропреломление и зерно главных панелей. Разделены пределы микросмещения и фаски, диапазон пропускания доведён до 0–96%, параметры прозрачности применяются и к fallback. Матовость регулирует существующее размытие всплывающих панелей. При отсутствии буфера «Живого света» настройка истинного преломления скрывается. Рассеивание использует четыре фиксированные выборки вместо тригонометрии на каждом пикселе; качество и FPS необходимо проверить на Windows. Добавлен тест диапазонов параметров.


### Memory pass (no-build checkpoint)

- CoverService: 24 MiB encoded cache + 12 MiB originals, byte/count limits and LRU; oversized originals returned but not retained. Hidden window trims retained copies to 12+4 MiB. Disk cache unaffected.
- Flutter desktop ImageCache: 48 MiB/350 entries, hidden 24 MiB/180 entries in standard desktop shell. Live images and native/GPU allocations are outside this budget.
- Living Fields uses original small decoded art solely for metadata, avoiding the two blurred textures. Background cache is per-widget LRU (12 entries, 3 while hidden). Animated outgoing cover widgets clone image handles and release them at disposal; intermediate Pictures explicitly disposed.
- Glass shader owned by surface state, not successive CustomPainter instances.
- Beat analysis reads 256 frames per block in worker, cap at 3 hours, 8 MiB cached-map target (one current map may exceed it). Lyrics and karaoke retained entry counts 160/80. VPS explicit image/cover requests share byte-limited 24 MiB LRU keyed by asset ID; embedded art remains track-specific. Manifest parsing unchanged.
- PerfLog emits process RSS/peak and Flutter image-cache statistics; not GPU memory or FFmpeg child RSS. No build/test execution requested. Runtime regression and memory profiling remain necessary.

Grain shader now belongs to the mounted FieldsSurface and is released on disable/no-frame/unmount. OS memory pressure trims cover and background caches. Diagnostics include cached beat maps; the isolate file reader captures only the path.

### Appearance viewport recovery (no-build checkpoint)

Reported intermittent blank appearance content while the main settings tabs and animated background remain visible. Exact runtime cause not captured. Removed shared PageStorage offset and whole-page scrolling for appearance. Heading and group selector remain fixed; active group has its own keyed scroll controller with keepScrollOffset=false and bounded viewport. Old scroll activity is cancelled on disposal; smooth-wheel targets are clamped again when content extents change, preventing endless pursuit of an unreachable offset. Defensive dropdown selection handles unknown persisted values. Updated regression test switches from deeply scrolled long groups to short ones, checks visible navigation/content, offset reset and rebuilds. Runtime Windows verification still needed; no build/CI run requested.

### Visual resources and cache follow-up (no build)

- CoverService keeps the low-memory 12/4 MiB budgets active for all future insertions while hidden, not just at the instant of minimizing. Retry bookkeeping bounded to 1024 entries. Thumbnail decode/resize/encode work limited to two concurrent jobs; under load or while hidden the 640px path waits for the bounded queue rather than launching speculative background work.
- Living Fields keeps a separate LRU of ArtworkInfo (96 entries visible, trimmed to 24 while hidden), releasing decoded images immediately. Other background styles retain their previous image cache and rendering. Stale source requests cannot enter cache after navigation/hide; network image listeners are removed on timeout and codecs disposed on failure.
- Track/art/profile input tuple invalidates static Fields only when changed; periodic source check remains as a safety net. Hidden windows release shared scene image and producer shader and defer visual source work; restoration resumes existing morph state. No changes to music playback, AutoMix, beat analysis or audio caches. No quality/FPS changes. Remaining: bounded total queued byte volume, disk palette cache, reusable GPU targets, actual memory and frame profiling.


### Generative Optics 3.0 — phase 1

Six existing families remain. Each family has a weighted lottery over six geometry layouts (legacy masses, continuous arc, horizon, carved void, asymmetric islands, diffuse atmosphere); no mandatory form. Four candidates per chosen family are compared through a 24×14 approximate unwarped density fingerprint, connected area and spatial similarity to four recent targets. All candidates retain positive weight. No full-size preview or GPU work during selection. Curve controls are appended to FieldParams and the shader ABI, are aligned together with their source and interpolate via the existing spring. Centerline distance is approximate, not a physical SDF or optical simulation. Directional scattering, variable-width profiles and focus reduce full outlines; optional third cover hue appears only when sufficiently distinct, accent saturation no longer determined solely by black area. Morph period uses a transition counter; motion character varies continuously. Lab reports approximate composition coverage and components. Existing audio input, quality, caches, glass and grain are unchanged. Tests cover determinism, source permutation and 30 directed parameter transitions; actual GLSL output and performance require Windows validation. Full rendered seed gallery and page-aware masks remain future work.

### Generative Optics 3.0 — lab and composition protection

Added smooth content-area masks for library, album, settings and lyrics. These are normalized page profiles, not measured widget bounds; the existing audio gain for library-derived profiles is unchanged. Mask parameters use the profile spring. Lab adds density/focus/dispersion/UI-protection diagnostics and a 16-sample on-demand real-shader seed gallery (256×144, no grain, one sample per frame, ≤2.25 MiB nominal RGBA8 images, disposed at close). Separate preview engine does not mutate live state. Selecting a seed fixes it only in the developer lab; normal random selection remains unchanged. Seed changes now re-target even when family remains the same. No CI launch. Remaining: hardware visual validation, dynamic actual widget bounds, old/new side-by-side renderer and persistent full presets.

Static hardening: clamp transient curve widths, void weight and exposure at the shader boundary, cache manual morph endpoints instead of allocating them every frame, and make profile target arrays constant. Reviewed the appended scalar uniform order (98 float slots total). Compiler/runtime and GPU validation remain pending.

### Desktop motion, navigation and company quiz

Adapted the Android KitPress press/release timing (100/260ms) and ZoomPageRoute cubic easing to lightweight desktop scale/slide transitions. No cover-flight texture or full-screen transition snapshots. The desktop host retains at most one library tab while opening detail pages, disables its tickers/focus/painting and restores the actual list/search state when returning. Per-route PageStorage buckets are capped at 32; old smooth scrolls are stopped on navigation. A local Company quiz uses explicit Track.by, balanced uploader groups, up to 10 rounds and 4 choices; uses existing media resolver for both storage backends, creates a temporary audio engine only during a clip, never changes main queue or counts quiz playback as main listening. Deliberate start pauses main playback; no automatic resume or simultaneous active jam. Stop on close, hide, competing playback, position threshold or fallback timeout. No online rooms or shared scoring yet. CI skipped; desktop scroll and quiz unit tests added, runtime verification pending.

### Chromatic light retention

A report of pale pink/near-white on a blue-pink cover exposed material-level issues: fixed high-L highlights with 24% chroma, additive white contact light, and independent RGB exponential compression. Preserve observed chromatic anchor lightness where lifting would lose gamut/chroma; use colored body, ambient, contact and highlight intensity for vivid palettes, restrict neutral glints to small focused ridges, and apply a shared peak-channel shoulder. Neutral artwork keeps neutral highlight behavior. Curves can express a second cover hue even with one dominant source; no forced two-color layout. No geometry weights, audio, cache or render-resolution changes. Added a synthetic blue/pink-on-black lab sample, chroma retention test and opt-in 24-seed real-shader contact sheet. Actual album artwork and Windows visual output still require verification.

### Desktop detail transition correction

Removed the full-viewport scale and slide (including the first-frame final-position flash). Navigation keeps the same bounded retained library slot and storage buckets. Only album/playlist headers translate up to 8 logical pixels over 240 ms with symmetric easing; no opacity, full-page snapshots or transformed scroll viewport. First frame starts at progress zero; the controller belongs to the detail page so rebuilding a header does not restart motion. Reduced motion is respected. Existing speculative two-track warm-up is delayed until 80 ms after the entrance and cancelled on disposal/navigation; actual playback logic is unchanged. Tests check monotonic header position, reduced motion and retained scroll. Windows profiling still required.
