import 'package:flutter/foundation.dart';

/// Окно убрано в трей (ставит TrayController)
final ValueNotifier<bool> trayHidden = ValueNotifier(false);

/// Окна не видно: свёрнуто, в трее или скрыто системой. Пока true, весь визуал заморожен:
/// анимации стоят, полоса перемотки и фон не просыпаются. Звук, уведомления и джем работают как обычно
final ValueNotifier<bool> windowAway = ValueNotifier(false);

/// A visible but unfocused desktop window needs fewer background updates.
final ValueNotifier<bool> windowFocused = ValueNotifier(true);
