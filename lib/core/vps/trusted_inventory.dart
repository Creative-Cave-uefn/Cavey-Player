import 'dart:convert';
import 'dart:typed_data';
import 'e2ee.dart';

final _id = RegExp(r'^[A-Za-z0-9_-]{1,256}$');
final _sha = RegExp(r'^[0-9a-f]{64}$');

Uint8List _decodeHex(String s) =>
    Uint8List.fromList(List.generate(s.length ~/ 2,
        (i) => int.parse(s.substring(i * 2, i * 2 + 2), radix: 16)));

/// Out-of-band or AEAD-authenticated description of an immutable object.
/// The header pin binds the salt/key and all authenticated records, even
/// when only a range is fetched and the full ciphertext digest cannot be read.
class ObjectPin {
  final String id, sha, headerHex, kind;
  final int size;
  final int plainSize;
  ObjectPin._(this.id, this.sha, this.size, this.headerHex, this.kind, this.plainSize);

  factory ObjectPin.fromJson(Map j) {
    final id = j['id'], sha = j['sha256'], size = j['size'],
        header = j['header'], kind = j['kind'];
    if (id is! String || !_id.hasMatch(id) ||
        sha is! String || !_sha.hasMatch(sha) || size is! int ||
        header is! String || header.length != v2HeaderSize * 2 ||
        !RegExp(r'^[0-9a-f]+$').hasMatch(header) ||
        !const ['audio','image','aux'].contains(kind)) {
      throw const FormatException('Invalid object pin');
    }
    final h = V2Header.parse(_decodeHex(header), size);
    return ObjectPin._(id, sha, size, header, kind as String, h.plainSize);
  }

  Map<String,dynamic> toJson() => {
    'id':id,'sha256':sha,'size':size,'header':headerHex,'kind':kind,
  };
  bool same(ObjectPin other) => id == other.id && sha == other.sha &&
      size == other.size && headerHex == other.headerHex && kind == other.kind;

  void checkHeader(Uint8List header) {
    if (hexBytes(header) != headerHex) {
      throw const FormatException('Ciphertext version does not match trusted pin');
    }
  }
}

class LibraryJoin {
  final Uint8List root;
  final ObjectPin index;
  LibraryJoin._(this.root,this.index);
  factory LibraryJoin.parse(String code) {
    const prefix = 'CAVEYJOIN1:';
    final s = code.trim();
    if (!s.startsWith(prefix) || s.length > 4096) {
      throw const FormatException('A trusted library join code is required');
    }
    final decoded = jsonDecode(utf8.decode(base64Url.decode(
        base64Url.normalize(s.substring(prefix.length))))) as Map;
    if (decoded['v'] != 1) throw const FormatException('Unsupported join code');
    final p = ObjectPin.fromJson(decoded['index'] as Map);
    if (p.kind != 'aux' || p.plainSize > 32*1024*1024) {
      throw const FormatException('Invalid index pin');
    }
    return LibraryJoin._(rootFromHex(decoded['root'] as String),p);
  }
  void clear() => root.fillRange(0,root.length,0);
}

class TrustedInventory {
  final String catalogId, archiveId;
  final Map<String,ObjectPin> objects;
  final Set<String> tracks;
  TrustedInventory._(this.catalogId,this.archiveId,this.objects,this.tracks);
  Map<String,dynamic> toJson()=>{'version':1,'libraryId':catalogId,'archiveId':archiveId,
    'trackIds':tracks.toList(),'objects':objects.map((id,p)=>MapEntry(id,p.toJson()))};
  factory TrustedInventory.parse(Uint8List data, String indexId) {
    final j = jsonDecode(utf8.decode(data)) as Map;
    if (j['version'] != 1) throw const FormatException('Unsupported trusted index');
    final catalog = j['libraryId'] as String, archive = j['archiveId'] as String;
    final objects = <String,ObjectPin>{};
    (j['objects'] as Map).forEach((k,v) {
      final p = ObjectPin.fromJson(v as Map);
      if (p.id != k || p.id == indexId) throw const FormatException('Invalid object index');
      objects[p.id] = p;
    });
    if (catalog == archive || objects[catalog]?.kind != 'aux' ||
        objects[archive]?.kind != 'aux') {
      throw const FormatException('Missing catalog/archive');
    }
    final tracks = <String>{};
    for (final id in (j['trackIds'] as List? ?? const [])) {
      if (id is! String || objects[id]?.kind != 'audio' || !tracks.add(id)) {
        throw const FormatException('Invalid authenticated track list');
      }
    }
    return TrustedInventory._(catalog,archive,Map.unmodifiable(objects),Set.unmodifiable(tracks));
  }
}
