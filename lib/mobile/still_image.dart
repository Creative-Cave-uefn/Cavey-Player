import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// Картинка из памяти, от которой берётся только первый кадр. Обычный [MemoryImage] проигрывает
/// анимированные GIF и WebP (аватар, обложка), и каждый их кадр заставлял Flutter перерисовывать весь
/// экран и заново декодировать картинку — это треть процессора на открытой «Медиатеке» без касаний
@immutable
class StillMemoryImage extends ImageProvider<StillMemoryImage> {
  const StillMemoryImage(this.bytes);
  final Uint8List bytes;

  @override
  Future<StillMemoryImage> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(StillMemoryImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final codec = await decode(buffer);
    try {
      final frame = await codec.getNextFrame();
      return ImageInfo(image: frame.image);
    } finally {
      codec.dispose();
    }
  }

  @override
  bool operator ==(Object other) => other is StillMemoryImage && identical(other.bytes, bytes);

  @override
  int get hashCode => identityHashCode(bytes);
}

/// [StillMemoryImage], уменьшенная при декодировании до [cacheWidth] (как у Image.memory)
ImageProvider stillImage(Uint8List bytes, {int? cacheWidth}) =>
    ResizeImage.resizeIfNeeded(cacheWidth, null, StillMemoryImage(bytes));
