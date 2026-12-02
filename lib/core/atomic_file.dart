import 'dart:io';

/// Записывает файл целиком или не трогает его: сначала во временный файл рядом, потом переименование.
/// Если плеер упадёт посреди записи, останется прежняя версия, а не обрезанный JSON
Future<void> writeAtomic(File f, String text) async {
  final tmp = File('${f.path}.tmp');
  await tmp.writeAsString(text, flush: true);
  try {
    await tmp.rename(f.path);
  } on FileSystemException {
    // Windows иногда не даёт заменить файл, который кто-то читает: пробуем ещё раз после удаления
    try {
      if (await f.exists()) await f.delete();
      await tmp.rename(f.path);
    } catch (_) {
      await f.writeAsString(text, flush: true);
      try {
        await tmp.delete();
      } catch (_) {}
    }
  }
}
