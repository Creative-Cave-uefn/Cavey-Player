import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';

final class _Blob extends Struct {
  @Uint32()
  external int size;
  external Pointer<Uint8> data;
}
typedef _ProtectC=Int32 Function(Pointer<_Blob>,Pointer<Utf16>,Pointer<_Blob>,
    Pointer<Void>,Pointer<Void>,Uint32,Pointer<_Blob>);
typedef _ProtectD=int Function(Pointer<_Blob>,Pointer<Utf16>,Pointer<_Blob>,
    Pointer<Void>,Pointer<Void>,int,Pointer<_Blob>);
typedef _UnprotectC=Int32 Function(Pointer<_Blob>,Pointer<Pointer<Utf16>>,Pointer<_Blob>,
    Pointer<Void>,Pointer<Void>,Uint32,Pointer<_Blob>);
typedef _UnprotectD=int Function(Pointer<_Blob>,Pointer<Pointer<Utf16>>,Pointer<_Blob>,
    Pointer<Void>,Pointer<Void>,int,Pointer<_Blob>);

/// Windows current-user DPAPI; no plaintext fallback or machine-wide flag.
class WindowsDpapi {
  static Uint8List protect(Uint8List data)=>_transform(data,true);
  static Uint8List unprotect(Uint8List data)=>_transform(data,false);
  static Uint8List _transform(Uint8List data,bool encrypt){
    if(!Platform.isWindows)throw UnsupportedError('Windows DPAPI is required');
    if(data.isEmpty||data.length>32*1024*1024)throw const FormatException('Invalid vault payload');
    final crypt=DynamicLibrary.open('crypt32.dll');
    final free=DynamicLibrary.open('kernel32.dll').lookupFunction<Pointer<Void> Function(Pointer<Void>),Pointer<Void> Function(Pointer<Void>)>('LocalFree');
    final input=calloc<_Blob>(),output=calloc<_Blob>(),buf=calloc<Uint8>(data.length);
    input.ref..size=data.length..data=buf;
    buf.asTypedList(data.length).setAll(0,data);
    try{
      const noUi=1;
      final result=encrypt
          ?crypt.lookupFunction<_ProtectC,_ProtectD>('CryptProtectData')(input,nullptr,nullptr,nullptr,nullptr,noUi,output)
          :crypt.lookupFunction<_UnprotectC,_UnprotectD>('CryptUnprotectData')(input,nullptr,nullptr,nullptr,nullptr,noUi,output);
      if(result==0||output.ref.data==nullptr||output.ref.size==0||output.ref.size>32*1024*1024){
        throw StateError('Windows could not unlock protected data');
      }
      return Uint8List.fromList(output.ref.data.asTypedList(output.ref.size));
    }finally{
      buf.asTypedList(data.length).fillRange(0,data.length,0);
      if(output.ref.data!=nullptr){
        final n=output.ref.size;
        if(n>0&&n<=32*1024*1024)output.ref.data.asTypedList(n).fillRange(0,n,0);
        free(output.ref.data.cast());
      }
      calloc.free(buf);calloc.free(input);calloc.free(output);
    }
  }
}

class WindowsVault {
  final Directory dir;
  WindowsVault(this.dir);
  Future<void> _tail=Future.value();
  File _file(String name){
    if(!RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(name))throw ArgumentError('Invalid vault name');
    return File('${dir.path}${Platform.pathSeparator}$name.dpapi');
  }
  Future<T> _serial<T>(Future<T> Function() f){
    final n=_tail.then((_)=>f());
    _tail=n.then<void>((_){},onError:(Object _,StackTrace __){});
    return n;
  }
  Future<Map<String,dynamic>?> read(String name)=>_serial(() async{
    final file=_file(name);
    if(!await file.exists())return null;
    if(await file.length()>32*1024*1024)throw const FormatException('Vault too large');
    final clear=WindowsDpapi.unprotect(await file.readAsBytes());
    try{return Map<String,dynamic>.from(jsonDecode(utf8.decode(clear)) as Map);}
    finally{clear.fillRange(0,clear.length,0);}
  });
  Future<void> write(String name,Map<String,dynamic> value){
    final data=Uint8List.fromList(utf8.encode(jsonEncode(value)));
    return _serial(() async{
      try{
        final encrypted=WindowsDpapi.protect(data);
        await dir.create(recursive:true);
        final file=_file(name),tmp=File('${file.path}.tmp');
        await tmp.writeAsBytes(encrypted,flush:true);
        // No delete-then-rename fallback: keep previous durable state on failure.
        await tmp.rename(file.path);
      }finally{data.fillRange(0,data.length,0);}
    });
  }
  Future<void> delete(String name)=>_serial(() async{
    final f=_file(name);if(await f.exists())await f.delete();
    final tmp=File('${f.path}.tmp');if(await tmp.exists())await tmp.delete();
  });
}
