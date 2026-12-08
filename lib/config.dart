// Ключи приложения Google. Удобнее всего задать их при сборке:
//   flutter build windows --dart-define=GOOGLE_CLIENT_ID=... --dart-define=GOOGLE_CLIENT_SECRET=...
// (сборка в GitHub Actions берёт их из секретов репозитория).
// Если ключи не заданы, приложение попросит ввести их при первом запуске.

const kGoogleClientId = String.fromEnvironment('GOOGLE_CLIENT_ID');
const kGoogleClientSecret = String.fromEnvironment('GOOGLE_CLIENT_SECRET');

// Версия приложения. Задаётся при сборке в GitHub Actions; в сборке для
// разработки её нет, и тогда автообновление выключено.
const kAppVersion = String.fromEnvironment('APP_VERSION');

// Где искать новые версии: отдельный публичный репозиторий для установщиков.
// Приватный репозиторий с кодом убран (В3): он каждые 4 часа заведомо отвечал 404.
const kReleasesRepos = ['Creative-Cave-uefn/cave-player-releases'];
const kReleasesRepo = 'Creative-Cave-uefn/cave-player-releases';

// Папка общей библиотеки по умолчанию (необязательно): ID папки «Cave Player»
// на Диске. Если не задана, приложение само ищет доступную библиотеку.
const kDefaultLibraryId = String.fromEnvironment('CAVE_LIBRARY_ID');

// ID приложения в Discord Developer Portal для статуса «Слушает в Cave Player».
// Без него статус в Discord просто не показывается.
const kDiscordClientId = String.fromEnvironment('DISCORD_CLIENT_ID');

// Канал сборки: пусто для обычных версий из main, имя ветки — для тестовых сборок.
// Тестовая сборка обновляется до свежих сборок своей ветки, а когда ветку удалят — до обычных версий.
const kBuildChannel = String.fromEnvironment('BUILD_CHANNEL');

// Бета-сборка из ветки beta. Получать бета-версии или нет, человек выбирает в настройках,
// поэтому канал здесь не вшивается — флаг нужен только чтобы показать, что стоит бета.
const kBuildBeta = bool.fromEnvironment('BUILD_BETA');

// Ключ Last.fm для похожих треков в «Моей волне». Он только читает публичные данные,
// поэтому зашит прямо сюда; при сборке его можно заменить через --dart-define=LASTFM_API_KEY=...
const kLastFmKey = String.fromEnvironment('LASTFM_API_KEY', defaultValue: '0189af77b8463ffc2e477f0ab6211c3f');

 // Desktop PoC: own server, no Google credentials.
bool localServerMode = false;
Uri localServerBase = Uri.parse('http://127.0.0.1:8765');
String localServerToken = 'local';
const localAccountEmail = 'local@cavey.invalid';
const localRootId = 'local_root';
void configureLocalServer(String url, String? token) {
  final uri = Uri.parse(url);
  if (!['http', 'https'].contains(uri.scheme) || uri.host.isEmpty ||
      uri.userInfo.isNotEmpty || (uri.path.isNotEmpty && uri.path != '/') ||
      uri.hasQuery || uri.hasFragment) {
    throw ArgumentError('CAVEY_SERVER_URL must be an HTTP(S) origin');
  }
  localServerBase = uri;
  localServerToken = token == null || token.isEmpty ? 'local' : token;
  localServerMode = true;
}
Uri localServerUri(String path, [Map<String, String>? query]) =>
    localServerBase.replace(path: path, queryParameters: query);
