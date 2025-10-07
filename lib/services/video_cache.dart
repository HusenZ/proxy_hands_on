import 'package:flutter/foundation.dart';

class VideoCache extends ChangeNotifier {
  static final VideoCache _instance = VideoCache._internal();
  factory VideoCache() => _instance;
  VideoCache._internal();

  final Map<String, Uint8List> _cache = {};
  final Map<String, DateTime> _accessTimes = {};
  final Duration _maxAge = const Duration(hours: 1);
  int _maxCacheSizeBytes = 100 * 1024 * 1024; // 100MB
  int _currentCacheSize = 0;

  /// Adds data to cache, evicting oldest entries if necessary
  void put(String key, Uint8List data) {
    if (_cache.containsKey(key)) {
      _currentCacheSize -= _cache[key]!.length;
    }

    while (_currentCacheSize + data.length > _maxCacheSizeBytes) {
      _evictOldest();
    }

    _cache[key] = data;
    _accessTimes[key] = DateTime.now();
    _currentCacheSize += data.length;
    notifyListeners();
  }

  /// Retrieves data from cache, returns null if expired or not found
  Uint8List? get(String key) {
    final data = _cache[key];
    if (data == null) return null;

    final timestamp = _accessTimes[key]!;
    if (DateTime.now().difference(timestamp) > _maxAge) {
      remove(key);
      return null;
    }

    // Update access time for LRU
    _accessTimes[key] = DateTime.now();
    return data;
  }

  /// Removes a specific entry from cache
  void remove(String key) {
    if (_cache.containsKey(key)) {
      _currentCacheSize -= _cache[key]!.length;
      _cache.remove(key);
      _accessTimes.remove(key);
      notifyListeners();
    }
  }

  /// Evicts the least recently used entry
  void _evictOldest() {
    if (_accessTimes.isEmpty) return;
    final oldest = _accessTimes.entries.reduce(
      (a, b) => a.value.isBefore(b.value) ? a : b,
    );
    remove(oldest.key);
  }

  /// Clears all cache entries
  void clear() {
    _cache.clear();
    _accessTimes.clear();
    _currentCacheSize = 0;
    notifyListeners();
  }

  // Getters
  int get cacheSize => _currentCacheSize;
  int get itemCount => _cache.length;

  // Setters
  set maxCacheSizeBytes(int bytes) => _maxCacheSizeBytes = bytes;
}
