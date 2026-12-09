# Cavey Server — развёртывание (пилот)

**Статус:** первая исполняемая реализация бэкенда, не готовая замена Cavey 0.4.5. Добавлен отдельный тестовый Flutter entrypoint (логин, библиотека, поиск, воспроизведение); основной интерфейс ещё не переведён. Не переключать рабочую библиотеку до завершения паритета и проверки восстановления. Не использовать реальные данные для публичных тестов.

**Обновление E2EE:** новые Compose-развёртывания используют E2EE_REQUIRED=true. Перед настройкой и импортом обязательно прочитать [VPS_E2EE_RU.md](VPS_E2EE_RU.md). Использовать отдельную пустую БД и storage; обычный v1 export в строгом режиме не принимается; необходим проверенный v3 manifest. Экспериментальный клиент теперь требует ключ и строгий сервер.

## 1. Требования

Linux VPS, домен, Docker Engine и Compose v2, SSH-ключ. 2–4 vCPU, 4–8 ГБ RAM для пилота; ёмкость исходной библиотеки измерить инвентаризацией. Экспорт и импорт требуют дополнительного места под временную копию; отдельный том для музыки, резервная копия вне VPS. Выбран Caddy вместо NGINX: автоматическое получение сертификатов, HTTP/2/3 и TLS 1.3 без ручного certbot. Перед production обновить и зафиксировать проверенные версии/дигесты базовых образов и зависимостей.

## 2. Установка

На VPS с уже установленным Docker и Git, от имени администратора:

```bash
git clone --branch feat/cavey-server-vps https://github.com/Creative-Cave-uefn/Cavey-Player.git
cd Cavey-Player/deploy
umask 077
cp .env.example .env
openssl rand -hex 32
# Вписать полученное значение DB_PASSWORD в .env.
# CAVEY_DOMAIN = ваш домен без https://
# MEDIA_DIR = абсолютный путь к отдельному тому, например /srv/cavey/media
sudo install -d -m 0700 -o 10001 -g 10001 /srv/cavey/media
chmod 600 .env
docker compose config --quiet
docker compose up -d --build
docker compose ps
docker compose logs --tail=100 api
```

Не публикуйте вывод полного docker compose config (он содержит секреты). До запуска направьте A/AAAA DNS на VPS; откройте 80/443 TCP и при необходимости 443 UDP. Не открывайте PostgreSQL и 8080. SSH разрешить только с административного адреса или VPN; проверить доступ по ключу перед отключением парольного SSH. Если MEDIA_DIR иной, создайте именно его. Docker-группа эквивалентна root. Не копируйте секреты в репозиторий.

Проверка снаружи:
```bash
curl --fail https://ВАШ-ДОМЕН/healthz
```

## 3. Собственные аккаунты

Один аккаунт имеет уникальный username и необязательный email. Оба идентификатора принимаются одним endpoint с паролем. Нет Google, Firebase, Auth0 или другого внешнего API. Регистрация закрыта: администратор создаёт пользователя через CLI. Почта — идентификатор, не подтверждённый доставкой письма. Если понадобится passwordless или самостоятельный сброс по почте, нужен отдельно настроенный SMTP (можно собственный), в этой версии его нет.

```bash
read -rsp 'Пароль владельца (12+ символов): ' PW; echo
printf '%s\n' "$PW" | docker compose run --rm -T api user-create owner owner@example.net owner
unset PW

read -rsp 'Пароль участника: ' PW; echo
printf '%s\n' "$PW" | docker compose run --rm -T api user-create friend friend@example.net member
unset PW

# Аккаунт без email: user-create friend2 - member
# Сброс пароля: user-password friend (новый пароль через stdin)
# Отключение аккаунта и отзыв сессий:
docker compose run --rm api user-disable friend2
```

Для импортированных участников используйте их старый email (вручную подтвердив личность), чтобы лайки и авторство остались их собственными. Не разрешайте самостоятельную регистрацию с чужим legacy email. Username-only аккаунт новый; привязка legacy identity без email пока не реализована.

API: POST /v1/auth/login JSON {"identifier":"friend","password":"..."} либо email. Пароли Argon2id с уникальной солью, в БД только хеши. Access token 15 минут; refresh token 30 дней от исходного входа, ротация при обновлении. Токены в БД только в виде SHA-256. При смене пароля все сессии отзываются. Rate limit в памяти и ограничение параллельных Argon2 вычислений — базовая защита пилота, не полная защита публичного сервиса. Не логируйте пароли/токены. Перед открытием наружу добавить постоянный аудит, rate limit на reverse proxy, контролируемую блокировку злоупотреблений и тесты гонок отзыва.

## 4. API и проверка

GET /v1/me; GET /v1/library; GET /v1/changes?after=0; POST /v1/library/ops; GET/HEAD /v1/media/{id}; GET /v1/media/{id}/info; POST /v1/uploads; HEAD/PATCH/DELETE /v1/uploads/{id}; POST /v1/uploads/{id}/complete. Все эти маршруты требуют Authorization: Bearer <accessToken>. Не помещать токен в URL.

Загрузка: POST с size, sha256, kind (audio/image), contentType и metadata (для аудио t — название; a, al, aa, y необязательны). PATCH с Upload-Offset и Content-Length, до 8 МиБ; HEAD восстанавливает offset. Complete проверяет SHA-256 и размер. Оригинальные байты сохраняются неизменными, MP3/FLAC не перекодируются. Дедупликация по SHA-256; идентификатор трека независим от хеша. API ограничивает 4 незавершённых загрузки на участника; отмена реализована через DELETE, автоматический GC и дисковые квоты ещё не реализованы. До production обязательно добавить их и проверку типов файлов, лимиты свободного места.

Поддерживаются только перечисленные в server/library.go операции. Snapshot хранится в PostgreSQL, запись в транзакции с ревизией и уникальным op_id. Changes пока сигнализирует о ревизиях для повторного получения snapshot, а не полный delta/WSS. Приватные плейлисты фильтруются в projection; модель доступа к изображениям и всем метаданным требует дополнительной ревизии.

## 5. Резервное копирование

До обновлений/миграции остановить api (и запретить ручные import/CLI записи на время бэкапа), оставить db запущенной. Создать pg_dump в custom format и согласованную копию MEDIA_DIR; отправить в независимое зашифрованное хранилище (например restic с отдельным паролем и доступом). Хранить конфиг и секреты отдельно. После проверки снимка снова запустить api. Пример дампа:
```bash
docker compose stop api
umask 077
docker compose exec -T db pg_dump -U cavey -Fc cavey > cavey-db.dump
# В этот момент сделать независимый зашифрованный бэкап MEDIA_DIR и дампа.
docker compose start api
```
Восстановление сначала на отдельной VM/томе/БД; проверить хеши, вход, Range, количество записей. Не выполнять docker compose down -v на production. Бэкап не считается готовым, пока не восстановлен.

## 6. Шифрование

TLS 1.3 на Caddy сохраняет оригинальные байты и скрывает их от ISP. На VPS TLS завершается. LUKS/зашифрованные бэкапы защищают выключенные носители, но не память работающей VM. server/cryptoformat содержит референс v1 и активный экспериментальный v2. V2 интегрирован в отдельный pilot, не в основной клиент. Не передавайте ключи файлов серверу. См. VPS_MIGRATION_RU.md и VPS_ROADMAP_RU.md.

## 7. Запуск тестового Flutter-клиента

На машине разработчика с уже подготовленным Flutter-проектом:
```bash
flutter pub get
flutter run -d windows -t lib/vps_main.dart
# Для подготовленного Android-проекта/подключённого устройства:
flutter run -d <device-id> -t lib/vps_main.dart
```
Введите HTTPS origin, email или username, пароль и код CAVEYJOIN1. Pilot требует encrypted-only API, расшифровывает каталог и диапазоны через loopback proxy, поддерживает тестовую загрузку. Сессии и ключ только в памяти; основной UI и production E2EE не завершены. Не сохраняет и не изменяет Google AppStore. См. VPS_E2EE_RU.md.

Для нового Windows preview и сохранения сессии см. VPS_WINDOWS_RU.md.

Квоты, согласованный backup и восстановление: [VPS_BACKUP_RU.md](VPS_BACKUP_RU.md).
