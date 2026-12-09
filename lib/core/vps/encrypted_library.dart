import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' show sha256;
import 'api.dart';
import 'e2ee.dart';

class EncryptedLibrary {
  final CaveyVpsApi api;
  final Uint8List root;
  EncryptedLibrary(this.api, this.root);

  Future<V2Reader> reader(String id) async {
    api.mediaUri(id);
    final info = await api.request('GET', '/v1/media/$id/info');
    if ((info['metadata'] as Map?)?['e2ee'] != true ||
        info['contentType'] != 'application/octet-stream') {
      throw const FormatException('Unencrypted media rejected');
    }
    final n = (info['size'] as num).toInt();
    final hash = info['sha256'] as String;
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) throw const FormatException('Invalid object hash');
    return V2Reader.open(root, id, n, (a, b) => api.range(id, a, b, n, hash));
  }
  Future<Map<String, dynamic>> snapshot() async {
    final res = await api.library();
    final pub = Map<String, dynamic>.from(res['snapshot'] as Map);
    final catalog = pub['e2eeCatalogId'];
    final Map<String, dynamic> data;
    if (catalog is String && catalog.isNotEmpty) {
      data = Map<String, dynamic>.from(jsonDecode(utf8.decode(await (await reader(catalog)).all())) as Map);
    } else {
      data = {'v':1,'sources':<dynamic>[],'tracks':<String,dynamic>{},'playlists':<dynamic>[],
        'likes':<String,dynamic>{},'members':<String,dynamic>{},'edits':<String,dynamic>{},'hidden':<dynamic>[]};
    }
    final tracks = Map<String, dynamic>.from(data['tracks'] as Map);
    final stubs = Map<String, dynamic>.from(pub['tracks'] as Map);
    for (final id in tracks.keys) {
      if (!stubs.containsKey(id)) throw const FormatException('Catalog track missing from encrypted storage');
    }
    for (final e in stubs.entries) {
      final stub = Map<String, dynamic>.from(e.value as Map);
      if (stub['e2ee'] != true) throw const FormatException('Unexpected plaintext track');
      if (tracks.containsKey(e.key)) {
        final old = Map<String,dynamic>.from(tracks[e.key] as Map);
        if (old['sz'] != 0 && old['sz'] != stub['sz']) throw const FormatException('Catalog size mismatch');
        old['sz'] = stub['sz'];
        tracks[e.key] = old;
        continue;
      }
      final ct = base64Decode(stub['e2eeTrack'] as String);
      final meta = jsonDecode(utf8.decode(await (await V2Reader.bytes(root, '${e.key}/meta', ct)).all(maxBytes: 65536))) as Map;
      final track = <String,dynamic>{...stub}..remove('e2eeTrack')..remove('e2ee');
      for (final k in ['t','a','al','aa','y']) {
        if (meta[k] is String) track[k] = meta[k];
      }
      tracks[e.key] = track;
    }
    data['tracks'] = tracks;
    final sources = List<dynamic>.from(data['sources'] as List? ?? []);
    if (tracks.values.any((t) => (t as Map)['s'] == 'vps') &&
        !sources.any((s) => (s as Map)['id'] == 'vps')) {
      sources.add({'id':'vps','name':'Cavey Server','at':0,'by':''});
    }
    data['sources'] = sources;
    return data;
  }

  /// Ciphertext-only staging. No keys, plaintext filenames or tags in HTTP bodies.
  Future<String> uploadAudio(File file, Map<String, String> tags) async {
    final id = hexBytes(randomBytes(16));
    final dir = await Directory.systemTemp.createTemp('cavey-sealed-');
    final staged = File('${dir.path}${Platform.pathSeparator}object');
    bool began = false;
    try {
      await sealFile(root, id, file, staged);
      final hash = (await sha256.bind(staged.openRead()).first).toString();
      final size = await staged.length();
      final meta = await sealBytes(root, '$id/meta', Uint8List.fromList(utf8.encode(jsonEncode(tags))));
      await api.request('POST','/v1/uploads',body:{'objectId':id,'size':size,'sha256':hash,
        'kind':'audio','contentType':'application/octet-stream',
        'metadata':{'e2ee':true,'e2eeTrack':base64Encode(meta)}});
      began = true;
      final f = await staged.open();
      try {
        var offset = 0;
        var failures = 0;
        while (offset < size) {
          await f.setPosition(offset);
          final block = await f.read(4 * 1024 * 1024);
          if (block.isEmpty) throw const FormatException('Staging truncated');
          try {
            final res = await api.binary('PATCH','/v1/uploads/$id',
                headers:{'Upload-Offset':'$offset','Content-Type':'application/octet-stream'}, bytes:block);
            if (res.statusCode != 204) throw CaveyVpsException(res.statusCode,'upload_failed');
            final next = int.parse(res.headers['upload-offset']!);
            if (next != offset + block.length) throw const FormatException('Unexpected upload offset');
            offset = next;
            failures = 0;
          } catch (_) {
            if (++failures > 3) rethrow;
            final state = await api.binary('HEAD','/v1/uploads/$id');
            if (state.statusCode != 204) rethrow;
            final next = int.parse(state.headers['upload-offset']!);
            if (next < offset || next > offset + block.length) throw const FormatException('Unexpected upload offset');
            offset = next;
          }
        }
      } finally { await f.close(); }
      await api.request('POST','/v1/uploads/$id/complete');
      began = false;
      return id;
    } finally {
      if (began) {
        try { await api.binary('DELETE','/v1/uploads/$id'); } catch (_) {}
      }
      await dir.delete(recursive:true);
    }
  }
  void clear() => root.fillRange(0,root.length,0);
}

/// Loopback-only range server. Plaintext is never stored in a temporary file.
/// The native engine sees a conventional seekable local HTTP source.
class EncryptedMediaProxy {
  final _secret = hexBytes(randomBytes(24));
  HttpServer? _server;
  final _entries = <String,V2Reader>{};
  var _active = 0;
  bool _closed = false;
  Future<Uri> register(V2Reader reader) async {
    if (_closed) throw StateError('Proxy closed');
    if (_server == null) {
      final s = await HttpServer.bind(InternetAddress.loopbackIPv4,0);
      if (_closed) { await s.close(force:true); throw StateError('Proxy closed'); }
      _server = s;
      s.listen((r) => unawaited(_handle(r)));
    }
    final id = hexBytes(randomBytes(16));
    _entries[id] = reader;
    while (_entries.length > 8) { _entries.remove(_entries.keys.first); }
    return Uri.parse('http://127.0.0.1:${_server!.port}/$_secret/$id');
  }
  Future<void> _handle(HttpRequest r) async {
    final out = r.response;
    final p = r.uri.pathSegments;
    final reader = p.length == 2 && p[0] == _secret ? _entries[p[1]] : null;
    out.headers.set(HttpHeaders.cacheControlHeader,'no-store');
    if (_closed || reader == null || r.connectionInfo?.remoteAddress.isLoopback != true ||
        (r.method != 'GET' && r.method != 'HEAD')) {
      out.statusCode = 404; await out.close(); return;
    }
    if (_active >= 8) { out.statusCode = 503; await out.close(); return; }
    _active++;
    try {
      final size = reader.plainSize;
      var start = 0, end = size;
      final range = r.headers.value(HttpHeaders.rangeHeader);
      out.headers.set(HttpHeaders.acceptRangesHeader,'bytes');
      out.headers.contentType = ContentType.binary;
      if (range != null) {
        final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
        if (m == null || (m[1]!.isEmpty && m[2]!.isEmpty)) {
          out.statusCode = 416;
        } else if (m[1]!.isEmpty) {
          final suffix = int.tryParse(m[2]!);
          if (suffix == null || suffix <= 0) { out.statusCode = 416; }
          else { start = suffix >= size ? 0 : size-suffix; }
        } else {
          start = int.tryParse(m[1]!) ?? size;
          if (m[2]!.isNotEmpty) {
            final last = int.tryParse(m[2]!);
            if (last == null || last < start) { out.statusCode = 416; }
            else { end = last >= size-1 ? size : last+1; }
          }
        }
        if (start >= size || start >= end) out.statusCode = 416;
        if (out.statusCode == 416) {
          out.headers.set(HttpHeaders.contentRangeHeader,'bytes */$size');
          return;
        }
        out.statusCode = 206;
        out.headers.set(HttpHeaders.contentRangeHeader,'bytes $start-${end-1}/$size');
      }
      out.contentLength = end-start;
      if (r.method == 'GET') {
        await for (final b in reader.read(start,end)) {
          if (_closed) break;
          out.add(b);
          await out.flush();
        }
      }
    } catch (_) {
      // Authentication/network failure truncates the response rather than
      // passing corrupt audio to the decoder.
      try { final socket = await out.detachSocket(writeHeaders:false); socket.destroy(); } catch (_) {}
    } finally {
      _active--;
      try { await out.close(); } catch (_) {}
    }
  }
  Future<void> close() async {
    _closed = true; _entries.clear(); await _server?.close(force:true);
  }
}
