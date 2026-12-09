import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' show sha256;
import 'api.dart';
import 'e2ee.dart';
import 'trusted_inventory.dart';

class EncryptedLibrary {
  final CaveyVpsApi api;
  final LibraryJoin join;
  Uint8List get root => join.root;
  TrustedInventory? _inventory;
  final _newPins = <String,ObjectPin>{};
  final _newMeta = <String,String>{};
  final _assetPins=<String,ObjectPin>{};
  EncryptedLibrary(this.api, this.join);

  Future<V2Reader> _pinnedReader(ObjectPin pin) async {
    final id = pin.id;
    api.mediaUri(id);
    final info = await api.request('GET', '/v1/media/$id/info');
    if ((info['metadata'] as Map?)?['e2ee'] != true ||
        info['contentType'] != 'application/octet-stream' ||
        info['size'] != pin.size || info['sha256'] != pin.sha ||
        info['kind'] != pin.kind) {
      throw const FormatException('Server object differs from trusted inventory');
    }
    return V2Reader.open(root, id, pin.size, (a, b) async {
      final bytes = await api.range(id,a,b,pin.size,pin.sha);
      if (a == 0 && b == v2HeaderSize) pin.checkHeader(bytes);
      return bytes;
    });
  }

  String? get archiveId=>_inventory?.archiveId;
  Map<String,dynamic> offlineState(Map<String,dynamic> base){
    final inv=_inventory;
    if(inv==null)throw StateError('No verified catalog');
    return {'version':1,'index':join.index.toJson(),'inventory':inv.toJson(),
      'newPins':_newPins.map((k,v)=>MapEntry(k,v.toJson())),
      'newMeta':_newMeta,'base':base};
  }
  // Accept only from the current-user protected Windows vault. This is a
  // previously verified snapshot, not an assertion from the remote server.
  Map<String,dynamic> restoreOffline(Map<String,dynamic> saved){
    if(saved['version']!=1||!join.index.same(ObjectPin.fromJson(saved['index'] as Map))){
      throw const FormatException('Offline catalog belongs to another library');
    }
    final inv=TrustedInventory.parse(Uint8List.fromList(utf8.encode(jsonEncode(saved['inventory']))),join.index.id);
    final pins=<String,ObjectPin>{};
    final meta=Map<String,String>.from(saved['newMeta'] as Map);
    (saved['newPins'] as Map).forEach((id,raw){
      final pin=ObjectPin.fromJson(raw as Map);
      if(pin.id!=id||pin.kind!='audio'||inv.objects.containsKey(id)||!meta.containsKey(id)){
        throw const FormatException('Invalid cached media pin');
      }
      pins[pin.id]=pin;
    });
    final base=Map<String,dynamic>.from(saved['base'] as Map);
    final tracks=base['tracks'] as Map;
    if(tracks.length!=inv.tracks.length+pins.length||!inv.tracks.every(tracks.containsKey)||
      !pins.keys.every(tracks.containsKey)||meta.length!=pins.length)throw const FormatException('Incomplete offline catalog');
    for(final e in tracks.entries){
      final pin=inv.objects[e.key]??pins[e.key];
      if(pin==null||(e.value as Map)['sz']!=pin.plainSize)throw const FormatException('Cached track size mismatch');
    }
    _inventory=inv;_newPins..clear()..addAll(pins);_newMeta..clear()..addAll(meta);
    return base;
  }

  void installAssetPins(Iterable<ObjectPin> pins){
    final next=<String,ObjectPin>{};
    for(final pin in pins){
      if(pin.kind!='image'||pin.id==join.index.id||_inventory?.objects.containsKey(pin.id)==true||
          _newPins.containsKey(pin.id)||(next[pin.id]!=null&&!next[pin.id]!.same(pin))){
        throw const FormatException('Conflicting image pin');
      }
      next[pin.id]=pin;
    }
    _assetPins..clear()..addAll(next);
  }
  ObjectPin? pinFor(String id)=>_inventory?.objects[id]??_newPins[id]??_assetPins[id];

  Future<V2Reader> reader(String id) async {
    final pin = pinFor(id);
    if (pin == null) throw const FormatException('Object absent from authenticated inventory');
    return _pinnedReader(pin);
  }

  Future<Map<String, dynamic>> snapshot() async {
    final res = await api.library();
    final pub = Map<String, dynamic>.from(res['snapshot'] as Map);
    if (pub['e2eeIndexId'] != join.index.id) {
      throw const FormatException('Library index differs from trusted join code');
    }
    final inventory = _inventory ?? TrustedInventory.parse(
        await (await _pinnedReader(join.index)).all(),join.index.id);
    if (pub['e2eeCatalogId'] != inventory.catalogId ||
        pub['e2eeArchiveId'] != inventory.archiveId) {
      throw const FormatException('Catalog/archive substitution rejected');
    }
    final data = Map<String,dynamic>.from(jsonDecode(utf8.decode(
        await (await _pinnedReader(inventory.objects[inventory.catalogId]!)).all())) as Map);
    final tracks = Map<String,dynamic>.from(data['tracks'] as Map);
    final stubs = Map<String,dynamic>.from(pub['tracks'] as Map);
    if (tracks.length != inventory.tracks.length ||
        !tracks.keys.every(inventory.tracks.contains) ||
        !inventory.tracks.every(stubs.containsKey) ||
        !_newPins.keys.every(stubs.containsKey)) {
      throw const FormatException('Missing authenticated tracks');
    }
    final nextPins = <String,ObjectPin>{};
    final nextMeta = <String,String>{};
    for (final e in stubs.entries) {
      final stub = Map<String,dynamic>.from(e.value as Map);
      if (stub['e2ee'] != true) throw const FormatException('Unexpected plaintext track');
      if (inventory.tracks.contains(e.key)) {
        final pin = inventory.objects[e.key]!;
        final old = Map<String,dynamic>.from(tracks[e.key] as Map);
        if ((old['sz'] != null && old['sz'] != 0 && old['sz'] != pin.plainSize) ||
            stub['sz'] != pin.plainSize || stub['m'] != pin.sha) {
          throw const FormatException('Catalog size/version mismatch');
        }
        old['sz'] = pin.plainSize;
        tracks[e.key] = old;
        continue;
      }
      if (inventory.objects.containsKey(e.key)||_assetPins.containsKey(e.key)) {
        throw const FormatException('Unexpected indexed object in track list');
      }
      final encoded = stub['e2eeTrack'] as String;
      if (encoded.length > 90000) throw const FormatException('Metadata too large');
      final ct = base64Decode(encoded);
      final meta = jsonDecode(utf8.decode(await (await V2Reader.bytes(root,
          '${e.key}/meta',ct)).all(maxBytes:65536))) as Map;
      final pin = ObjectPin.fromJson(meta['audio'] as Map);
      if (pin.id != e.key || pin.kind != 'audio' ||
          stub['sz'] != pin.plainSize || stub['m'] != pin.sha ||
          (_newPins[e.key] != null && !_newPins[e.key]!.same(pin)) ||
          (_newMeta[e.key] != null && _newMeta[e.key] != encoded)) {
        throw const FormatException('New track metadata/version mismatch');
      }
      final tags = meta['tags'] as Map;
      final track = <String,dynamic>{
        's':'vps','t':'','sz':pin.plainSize,'m':pin.sha,'by':'',
      };
      for (final k in ['t','a','al','aa','y','by','ca','ua','us','path']) {
        if (tags[k] is String) track[k] = tags[k];
      }
      final duration=int.tryParse(tags['d']?.toString()??'');
      if(duration!=null&&duration>0)track['d']=duration;
      for(final k in ['n','dn']){final n=int.tryParse(tags[k]?.toString()??'');if(n!=null&&n>0)track[k]=n;}
      if(tags['pic'] is String){
        final p=jsonDecode(tags['pic'] as String);
        if(p is List&&p.length==3&&p[0] is int&&p[1] is int&&p[2] is String&&p[0]>=0&&p[1]>0&&p[0]+p[1]<=pin.plainSize){track['p']=p;}
      }
      if ((track['t'] as String).isEmpty) throw const FormatException('Track title missing');
      nextPins[e.key] = pin;
      nextMeta[e.key] = encoded;
      tracks[e.key] = track;
    }
    // Publish trusted state only after the entire snapshot validates.
    _inventory = inventory;
    _newPins.addAll(nextPins);
    _newMeta.addAll(nextMeta);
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
      final header = await staged.openRead(0,v2HeaderSize).fold<List<int>>([], (a,b) => a..addAll(b));
      final pin = ObjectPin.fromJson({'id':id,'sha256':hash,'size':size,
        'header':hexBytes(header),'kind':'audio'});
      final user = api.session?.user;
      final now = DateTime.now().toUtc().toIso8601String();
      final privateTags = <String,String>{...tags,
        'by':(user?['email'] ?? user?['username'] ?? '').toString(),
        'ca':now,'ua':now,'us':'manual'};
      final meta = await sealBytes(root, '$id/meta', Uint8List.fromList(
          utf8.encode(jsonEncode({'audio':pin.toJson(),'tags':privateTags}))));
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
      _newPins[id] = pin;
      _newMeta[id] = base64Encode(meta);
      return id;
    } finally {
      if (began) {
        try { await api.binary('DELETE','/v1/uploads/$id'); } catch (_) {}
      }
      await dir.delete(recursive:true);
    }
  }
  void clear() { join.clear(); _inventory = null; _newPins.clear(); _newMeta.clear(); _assetPins.clear(); }
}

/// Loopback-only range server. Plaintext is never stored in a temporary file.
/// The native engine sees a conventional seekable local HTTP source.
class EncryptedMediaProxy {
  final _secret = hexBytes(randomBytes(24));
  HttpServer? _server;
  Future<HttpServer>? _starting;
  final _entries = <String,V2Reader>{};
  var _active = 0;
  bool _closed = false;
  Future<Uri> register(V2Reader reader) async {
    if (_closed) throw StateError('Proxy closed');
    final s=await (_starting??=()async{
      final s=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
      if(_closed){await s.close(force:true);throw StateError('Proxy closed');}
      _server=s;s.listen((r)=>unawaited(_handle(r)));return s;
    }());
    if(_closed)throw StateError('Proxy closed');
    final id = hexBytes(randomBytes(16));
    _entries[id] = reader;
    while (_entries.length > 8) { _entries.remove(_entries.keys.first); }
    return Uri.parse('http://127.0.0.1:${s.port}/$_secret/$id');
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
