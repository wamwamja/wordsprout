import 'dart:async';
import 'dart:io';

import 'errors.dart';

/// 串行执行异步任务，避免同一文件被并发读改写覆盖。
class SerialExecutor {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() action) {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    return previous
        .then((_) => action())
        .whenComplete(() {
          if (!done.isCompleted) done.complete();
        });
  }
}

/// 把主机 id 之类的值安全地放进文件名/目录名。
String sanitizePathSegment(String value, {String fallback = 'host'}) {
  final cleaned = value.replaceAll(RegExp(r'[^0-9a-zA-Z._-]'), '_');
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return fallback;
  return cleaned;
}

String joinPath(String base, List<String> parts) {
  var path = base;
  for (final part in parts) {
    if (part.isEmpty) continue;
    if (path.endsWith('/')) {
      path = '$path$part';
    } else {
      path = '$path/$part';
    }
  }
  return path;
}

/// 先写临时文件再改名，尽量保证 config / batch / pending 不会半写。
Future<void> writeStringAtomic(File file, String contents) async {
  await file.parent.create(recursive: true);
  final temp = File('${file.path}.tmp');
  await temp.writeAsString(contents, flush: true);
  try {
    await temp.rename(file.path);
  } on FileSystemException {
    if (await file.exists()) {
      await file.delete();
    }
    await temp.rename(file.path);
  }
}

Future<void> writeBytesAtomic(File file, List<int> bytes) async {
  await file.parent.create(recursive: true);
  final temp = File('${file.path}.part');
  await temp.writeAsBytes(bytes, flush: true);
  try {
    await temp.rename(file.path);
  } on FileSystemException {
    if (await file.exists()) {
      await file.delete();
    }
    await temp.rename(file.path);
  }
}

Future<String> readTextIfExists(File file) async {
  if (!await file.exists()) return '';
  try {
    return await file.readAsString();
  } on FileSystemException catch (error) {
    throw StorageException('读取本机文件失败：${error.message}');
  }
}
