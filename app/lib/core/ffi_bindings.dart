import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

final class WsCore extends Opaque {}

final class WsError extends Struct {
  @Int32()
  external int code;

  external Pointer<Utf8> message;

  external Pointer<Utf8> detail;
}

typedef _OpenNative = Pointer<WsCore> Function(
    Pointer<Utf8> dataRoot, Pointer<Utf8> appVersion, Pointer<WsError> error);
typedef _OpenDart = Pointer<WsCore> Function(
    Pointer<Utf8> dataRoot, Pointer<Utf8> appVersion, Pointer<WsError> error);

typedef _OpenV2Native = Pointer<WsCore> Function(Pointer<Utf8> dataRoot,
    Pointer<Utf8> appVersion, Pointer<Utf8> dictionaryPath, Pointer<WsError> error);
typedef _OpenV2Dart = Pointer<WsCore> Function(Pointer<Utf8> dataRoot,
    Pointer<Utf8> appVersion, Pointer<Utf8> dictionaryPath, Pointer<WsError> error);

typedef _CallNative = Pointer<Utf8> Function(Pointer<WsCore> core,
    Pointer<Utf8> method, Pointer<Utf8> request, Pointer<WsError> error);
typedef _CallDart = Pointer<Utf8> Function(Pointer<WsCore> core,
    Pointer<Utf8> method, Pointer<Utf8> request, Pointer<WsError> error);

typedef _CloseNative = Void Function(Pointer<WsCore> core);
typedef _CloseDart = void Function(Pointer<WsCore> core);

typedef _VersionNative = Pointer<Utf8> Function();
typedef _VersionDart = Pointer<Utf8> Function();

typedef _StringFreeNative = Void Function(Pointer<Utf8> value);
typedef _StringFreeDart = void Function(Pointer<Utf8> value);

typedef _ErrorFreeNative = Void Function(Pointer<WsError> error);
typedef _ErrorFreeDart = void Function(Pointer<WsError> error);

class CoreException implements Exception {
  const CoreException(this.code, this.message, [this.detail = '']);

  final int code;
  final String message;
  final String detail;

  bool get isDuplicate => code == 4;
  bool get isInstanceLocked => code == 15;
  bool get isArchived => code == 5;
  bool get isPaused => code == 6;
  bool get isNotDue => code == 7;
  bool get isLimitExceeded => code == 11;
  bool get isBackupInvalid => code == 13;

  @override
  String toString() => detail.isEmpty ? message : '$message（$detail）';
}

class CoreBindings {
  CoreBindings._(
    this.open,
    this.openV2,
    this.call,
    this.close,
    this.version,
    this.stringFree,
    this.errorFree,
  );

  final _OpenDart open;
  final _OpenV2Dart openV2;
  final _CallDart call;
  final _CloseDart close;
  final _VersionDart version;
  final _StringFreeDart stringFree;
  final _ErrorFreeDart errorFree;

  static CoreBindings load({String? explicitPath}) {
    final library = _openLibrary(explicitPath);
    return CoreBindings._(
      library.lookupFunction<_OpenNative, _OpenDart>('ws_core_open'),
      library.lookupFunction<_OpenV2Native, _OpenV2Dart>('ws_core_open_v2'),
      library.lookupFunction<_CallNative, _CallDart>('ws_core_call'),
      library.lookupFunction<_CloseNative, _CloseDart>('ws_core_close'),
      library.lookupFunction<_VersionNative, _VersionDart>('ws_core_version'),
      library.lookupFunction<_StringFreeNative, _StringFreeDart>(
          'ws_string_free'),
      library.lookupFunction<_ErrorFreeNative, _ErrorFreeDart>(
          'ws_error_free'),
    );
  }

  static DynamicLibrary _openLibrary(String? explicitPath) {
    // On Android the packaged .so is loaded by soname from the app's native
    // library directory. It is already in memory because Kotlin opened the
    // core, so this only resolves the same library again.
    if (Platform.isAndroid) {
      return DynamicLibrary.open('libwordsprout.so');
    }
    final candidates = <String>[
      if (explicitPath != null && explicitPath.isNotEmpty) explicitPath,
      if (Platform.environment['WORDSPROUT_CORE_LIB']?.isNotEmpty ?? false)
        Platform.environment['WORDSPROUT_CORE_LIB']!,
    ];
    final executable = File(Platform.resolvedExecutable);
    if (Platform.isWindows) {
      candidates.add('${executable.parent.path}/wordsprout.dll');
    } else {
      candidates.addAll([
        '${executable.parent.parent.path}/Frameworks/libwordsprout.dylib',
        '${Directory.current.path}/../build/core/libwordsprout.dylib',
        '${Directory.current.path}/build/core/libwordsprout.dylib',
      ]);
    }
    for (final candidate in candidates) {
      if (File(candidate).existsSync()) {
        return DynamicLibrary.open(candidate);
      }
    }
    if (Platform.isWindows) {
      throw const CoreException(12, '找不到词芽核心 wordsprout.dll');
    }
    // The dylib may already be loaded into the process by the runner.
    return DynamicLibrary.process();
  }

  String get versionString => version().toDartString();
}
