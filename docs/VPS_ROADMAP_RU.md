# Cavey VPS — архитектура, состояние и дальнейшая реализация

Обновление: экспериментальный V2 E2EE путь (seal-export, encrypted-only сервер, Dart upload/range proxy) реализован, см. VPS_E2EE_RU.md. Исторический раздел V1 ниже описывает исходный reference codec; V2 использует HKDF и 36-byte header. Ключ группы вручную передаётся по доверенному внешнему каналу, не является production device-key distribution. Остальные блокеры roadmap остаются.

## Что есть в ветке

- Go API, PostgreSQL и Caddy TLS 1.3, Docker Compose.
- Один закрытый hub с локальными аккаунтами. Email+password и username+password, CLI provisioning/reset/disable, хеширование Argon2id, rotating opaque sessions.
- Импорт исходного snapshot в транзакционную PostgreSQL проекцию, авторизация, ограниченный набор операций с лайками/плейлистами/тегами трека, ревизии и idempotency.
- Хранение неизменных файлов по хешу, оригинальный ID сохраняется, HTTP Range и HEAD, resumable upload, SHA-256, безопасная staging-публикация.
- Read-only Drive exporter + offline importer, сохранение legacy raw archive.
- Dart VPS API transport и отдельный экспериментальный entrypoint lib/vps_main.dart с логином, чтением библиотеки и воспроизведением; основной UI не переключён.
- Референс AES-256-GCM поблочного формата с тестами; не используется сервером или рабочим клиентом.
- CI для Go, Python, Docker и реальной PostgreSQL API smoke проверки. Успех CI нужно проверить; этот документ не утверждает, что тесты уже прошли.

## Не завершено — обязательные задачи перед production

### Клиенты

Ввести LibraryRepository, SessionProvider, MediaRepository, UploadRepository и SocialRepository. В AppServices и MobileServices выбрать реализацию по конфигурации backend; не смешивать данные разных библиотек. Для VPS отдельный namespace настроек/кэша с безопасным переносом уже существующих ID (размер и хеш должны совпадать). Заменить прямые DriveApi и AccountManager в LibraryController, PlayerController, AudioCache, CoverService, downloader, social, jam и lyrics resolver. Обновить onboarding/Accounts, ввод HTTPS origin, форма «Email или логин», управление сессией, выход, защищённый refresh storage (Windows DPAPI/Credential Manager, Android Keystore). Не сохранять пароль. Учитывать смену пользователя/сервера и отзыв доступа, offline mode и pending ops. Не сбрасывать существующий cache без подтверждения. Проверить отдельную Android release ветку перед объединением.

### Сервер

Нормализовать snapshot в таблицы tracks, aliases, playlists/items, likes, metadata, memberships, identities, listening aggregates. Сохранить полный compatibility snapshot для первой интеграции; перейти на миграции схемы по версиям. Полная серверная проверка разрешений, включая private cover/metadata access, роли, user identity aliases. Реализовать merge/unmerge, hide, delete requests/approve/restore, replace audio version, все setMeta keys и user profiles, папки, quotas, dedup/GC, upload expiry/GC, per-user/rate/disk limits, validation/sandbox. Надёжный outbox, WebSocket с авторизацией и replay, delta sync (сигнал ревизии в пилоте — не delta). Реализовать social, listen ledger migration, Jam authoritative state/clock sync and host transfer. Поддержка логов без чувствительных полей, metrics, health/readiness, offsite backups, disaster recovery. Добавить end-to-end DB integration tests, range and resumable crash tests, concurrency tests and fuzzing. Закрепить актуальные версии зависимостей, lockfiles, образы по digest; audit перед открытием.

### E2EE (отдельный режим защиты от хостинга)

TLS шифрует транспорт, а не содержимое от VPS. Формат cryptoformat использует AES-256-GCM, per-object random 32-byte key, 256 KiB plaintext records; header 28 bytes = magic CAVEY01! (8), chunk size uint32 BE (4), plaintext size uint64 BE (8), random nonce prefix (8). Nonce = prefix || chunk index uint32 BE. AAD = header || chunk index uint32 BE. Ciphertext = header || records, каждый record = ciphertext + 16-byte tag, последний короче. Fresh key for every immutable file version; never reuse key/nonce on retry/replacement. Full stream exact bytes; for seek fetch header and required authenticated records, discard out-of-range plaintext only after verification. Reference package never runs in server path. For ciphertext integrity use SHA-256 over encrypted bytes, no public plaintext hash that could reveal known content. Format does not hide size/traffic timing.

До реального E2EE нужны: устройство имеет ключ подписи и отдельный X25519 ключ, authenticated device enrollment, проверка доверия нового устройства/приглашений независимым от сервера каналом; ключи контента оборачиваются на доверенных устройствах стандартным audited HPKE/аналогом, привязка к signed manifest с object ID/version/размером/хешем и получателем. Хранение ключей через платформенные защищённые хранилища, зашифрованные recovery keys, отзыв и ротация (невозможно отозвать уже скачанный plaintext или старые ключи). Не полагаться на серверный пароль как ключ шифрования; reset пароля не должен тайно раскрывать или уничтожать E2EE library keys. Приватные метаданные (названия, обложки, история) требуют отдельного дизайна E2EE; серверная синхронизация, поиск и статистика становятся ограниченными. Объектные ключи/расшифрованное аудио не идут на VPS. Обеспечить encrypted offline cache, chunk prefetch, Desktop loopback proxy и Android native DataSource, измерить CPU/battery/startup/seek. Серверные FFmpeg/Download Worker несовместимы со строгим E2EE, поэтому обработка/загрузчики на доверенном клиенте. Для миграции шифровать до передачи VPS, не импортировать plaintext архив на недоверенный сервер. Криптографический аудит и межплатформенные test vectors обязательны. Пока это только reference codec, **не E2EE продукта**.

## Приёмка

Сравнить оригинал и downloaded SHA-256, exact byte Range (200/206/416, suffix and HEAD), token refresh/revocation, resume после убийства процесса, одновременные изменения Desktop/Android, приватность каждой записи/обложки, 400 дней и lifetime counters, Jam/AutoMix/lyrics/Wave, offline recovery, all legacy aliases, backup restoration. Не включать VPS mode в публичном релизе до выполнения критериев. Собственная авторизация не требует Google API, но прежние музыкальные провайдеры остаются внешними источниками по выбору пользователя.

Обновление v3: исходный перенос теперь включает аутентифицированный индекс immutable объектов, независимый код подключения и проверяемое восстановление исходного архива. Подмена базового каталога/версии объекта отклоняется клиентом. Полный журнал изменений и восстановление новых VPS-записей остаются открытыми.

Windows preview update: DPAPI, journal CAS и checkpoint, PlayerController transport, ciphertext cache, isolated UI реализованы в коде. Полный Shell, device key distribution, social/Jam, analyzer/AutoMix и Android остаются открытыми. См. VPS_WINDOWS_RU.md.

Windows update: offline catalog/journal checkpoint, stats import + encrypted deltas, local artwork/lyrics, bulk persistent ciphertext upload queue and extended library views added. AutoDJ deferred by request. Full Shell, Downloader, Jam, device keys, production and real-device acceptance still open.

Windows update: alternate Downloader IPC, durable encrypted staging and metadata/playlist bridge; host-authoritative encrypted Jam and opt-in presence/nickname. Existing Shell, separate artwork uploads, device security, production backup and real provider/dual-PC tests remain open. AutoDJ unchanged.

Storage update: queued encrypted images, authenticated asset pins, global reservations/quota, storage verification and cold consistent backup/restore procedure implemented. Full Shell, audio replacement, per-device identity, retention/GC, production monitoring and actual migration still open.
