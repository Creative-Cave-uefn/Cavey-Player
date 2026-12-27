#!/usr/bin/env bash
# Тесты клиента против шлюза: каждый файл поднимает свой стенд, файлы идут параллельно.
set -euo pipefail
cd "$(dirname "$0")/.."
CAVEY_GATEWAY=1 flutter test --no-pub -j 3 "${@:-test/gateway_test.dart}" test/vps_drive_test.dart test/vps_library_test.dart
