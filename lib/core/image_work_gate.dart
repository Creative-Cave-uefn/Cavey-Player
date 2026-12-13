import 'dart:async';
import 'dart:collection';

/// Limits expensive decode/resize/encode jobs, independently of network slots.
class ImageWorkGate {
  ImageWorkGate(this.limit) : assert(limit > 0);
  final int limit;
  int _active = 0;
  final _queue = Queue<Completer<void>>();
  int get active => _active;
  int get waiting => _queue.length;

  Future<T> run<T>(Future<T> Function() work) async {
    if (_active < limit) {
      _active++;
    } else {
      final ready = Completer<void>();
      _queue.addLast(ready);
      await ready.future;
    }
    try {
      return await work();
    } finally {
      if (_queue.isEmpty) {
        _active--;
      } else {
        _queue.removeFirst().complete();
      }
    }
  }
}
