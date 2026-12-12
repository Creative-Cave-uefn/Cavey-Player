/// Ephemeral discoverability gesture, not a security or authentication boundary.
class MobileSecretTapGate {
  int _count = 0;
  Duration? _start;

  bool tap(Duration now) {
    final start = _start;
    if (start == null || now < start || now - start > const Duration(seconds: 5)) {
      _start = now;
      _count = 0;
    }
    if (++_count < 5) return false;
    _start = null;
    _count = 0;
    return true;
  }
}
