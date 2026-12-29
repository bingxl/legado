import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// 视频分片 / init / key 的磁盘 LRU 缓存。
///
/// 不建索引表：文件名是 `md5(url)`，启动时扫描目录按最后访问时间重建索引；
/// 超出预算（默认 256 MiB）淘汰最旧文件。清单不走磁盘缓存（直播不缓存，
/// 点播由会话内存短 TTL 管理）。
class MediaCache {
  MediaCache(this.homeDir, {this.budgetBytes = 256 * 1024 * 1024})
      : _entries = <String, _Entry>{} {
    rebuildIndex();
  }

  final String homeDir;
  final int budgetBytes;
  final Map<String, _Entry> _entries;

  String get dirPath => p.join(homeDir, 'cache', 'video');

  int _totalBytes = 0;
  int _hits = 0;
  int _misses = 0;
  int _clock = 0;

  int get hits => _hits;
  int get misses => _misses;
  int get totalBytes => _totalBytes;

  static String nameOf(String url) => md5.convert(utf8.encode(url)).toString();

  void rebuildIndex() {
    _entries.clear();
    _totalBytes = 0;
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return;
    final files = dir
        .listSync()
        .whereType<File>()
        .map((f) => (file: f, mtime: f.lastModifiedSync()))
        .toList()
      ..sort((a, b) => a.mtime.compareTo(b.mtime));
    for (final item in files) {
      final size = item.file.lengthSync();
      _entries[item.file.path] = _Entry(size: size, order: _clock++);
      _totalBytes += size;
    }
    _evictIfNeeded();
  }

  List<int>? get(String url) {
    final path = p.join(dirPath, nameOf(url));
    final file = File(path);
    if (!file.existsSync()) {
      _misses++;
      return null;
    }
    final entry = _entries[path];
    if (entry == null) {
      _misses++;
      return null;
    }
    try {
      final bytes = file.readAsBytesSync();
      final now = DateTime.now();
      file.setLastModifiedSync(now);
      entry.order = _clock++;
      _hits++;
      return bytes;
    } on FileSystemException {
      _misses++;
      return null;
    }
  }

  void put(String url, List<int> bytes) {
    final dir = Directory(dirPath);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final path = p.join(dirPath, nameOf(url));
    final file = File(path);
    try {
      file.writeAsBytesSync(bytes);
      final now = DateTime.now();
      file.setLastModifiedSync(now);
      final old = _entries[path];
      if (old != null) _totalBytes -= old.size;
      final entry = _Entry(size: bytes.length, order: _clock++);
      _entries[path] = entry;
      _totalBytes += entry.size;
      _evictIfNeeded();
    } on FileSystemException {
      // 缓存写失败不应让播放中断。
    }
  }

  void clear() {
    final dir = Directory(dirPath);
    if (dir.existsSync()) {
      for (final file in dir.listSync().whereType<File>()) {
        try {
          file.deleteSync();
        } on FileSystemException {
          // 忽略单个文件删除失败。
        }
      }
    }
    _entries.clear();
    _totalBytes = 0;
  }

  Map<String, int> stats() => {
        'files': _entries.length,
        'bytes': _totalBytes,
        'hits': _hits,
        'misses': _misses,
      };

  void _evictIfNeeded() {
    if (_totalBytes <= budgetBytes) return;
    final oldest = _entries.entries.toList()
      ..sort((a, b) => a.value.order.compareTo(b.value.order));
    for (final entry in oldest) {
      if (_totalBytes <= budgetBytes) break;
      try {
        File(entry.key).deleteSync();
      } on FileSystemException {
        continue;
      }
      _entries.remove(entry.key);
      _totalBytes -= entry.value.size;
    }
  }
}

class _Entry {
  _Entry({required this.size, required this.order});

  final int size;
  int order;
}
