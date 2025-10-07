import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'video_cache.dart';

class VideoProxyServer {
  HttpServer? _server;
  final int port;
  final VideoCache _cache = VideoCache();
  static const int chunkSize = 512 * 1024; // 512KB chunks

  final Map<String, Completer<Uint8List?>> _completers = {};
  bool _isShuttingDown = false;
  int _activeRequests = 0;

  VideoProxyServer({this.port = 8899});

  /// Starts the proxy server
  Future<void> start() async {
    if (_server != null) return;

    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    print('Proxy server started on http://localhost:$port');

    _server!.listen((HttpRequest request) async {
      if (_isShuttingDown) {
        request.response
          ..statusCode = HttpStatus.serviceUnavailable
          ..close();
        return;
      }

      _activeRequests++;
      try {
        await _handleRequest(request);
      } catch (e, st) {
        print('Error handling request: $e\n$st');
        try {
          if (!request.response.headers.chunkedTransferEncoding) {
            request.response
              ..statusCode = HttpStatus.internalServerError
              ..write('Internal server error');
          }
          await request.response.close();
        } catch (_) {}
      } finally {
        _activeRequests--;
      }
    });
  }

  /// Main request handler
  Future<void> _handleRequest(HttpRequest request) async {
    final uri = request.uri;
    final originalUrl = uri.queryParameters['url'];

    if (originalUrl == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write('Missing URL parameter')
        ..close();
      return;
    }

    final rangeHeader = request.headers.value('range');

    if (rangeHeader != null) {
      await _handleRangeRequest(request, originalUrl, rangeHeader);
    } else {
      await _handleFullRequest(request, originalUrl);
    }
  }

  /// Handles HTTP range requests (for video seeking)
  Future<void> _handleRangeRequest(
    HttpRequest request,
    String url,
    String range,
  ) async {
    final rangeMatch = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
    if (rangeMatch == null) {
      request.response
        ..statusCode = HttpStatus.badRequest
        ..write('Invalid Range header')
        ..close();
      return;
    }

    final start = int.parse(rangeMatch.group(1)!);
    final endStr = rangeMatch.group(2);
    int contentLength = await _getContentLength(url);

    if (contentLength <= 0) {
      request.response
        ..statusCode = HttpStatus.internalServerError
        ..write('Could not determine content length')
        ..close();
      return;
    }

    final end = (endStr == null || endStr.isEmpty)
        ? contentLength - 1
        : int.parse(endStr);

    if (start > end || end >= contentLength) {
      request.response
        ..statusCode = HttpStatus.requestedRangeNotSatisfiable
        ..headers.set('Content-Range', 'bytes */$contentLength')
        ..close();
      return;
    }

    final firstChunkIndex = start ~/ chunkSize;
    final lastChunkIndex = end ~/ chunkSize;

    final List<Uint8List> chunks = [];
    int combinedLength = 0;
    int firstChunkStart = firstChunkIndex * chunkSize;

    // Fetch all required chunks
    for (int idx = firstChunkIndex; idx <= lastChunkIndex; idx++) {
      final chunkStart = idx * chunkSize;
      final chunkEnd = (chunkStart + chunkSize - 1).clamp(0, contentLength - 1);
      final key = '$url:$chunkStart';

      Uint8List? data = _cache.get(key);
      if (data == null) {
        data = await _fetchAndCacheChunk(url, chunkStart, chunkEnd);
        if (data == null) {
          request.response
            ..statusCode = HttpStatus.internalServerError
            ..write('Failed to fetch chunk')
            ..close();
          return;
        }
      }
      chunks.add(data);
      combinedLength += data.length;
    }

    // Combine chunks
    final combined = Uint8List(combinedLength);
    int offset = 0;
    for (final c in chunks) {
      combined.setRange(offset, offset + c.length, c);
      offset += c.length;
    }

    // Extract requested slice
    final startOffsetInCombined = start - firstChunkStart;
    final responseLength = end - start + 1;
    final responseBytes = combined.sublist(
      startOffsetInCombined,
      startOffsetInCombined + responseLength,
    );

    request.response
      ..statusCode = HttpStatus.partialContent
      ..headers.set('Content-Type', 'video/mp4')
      ..headers.set('Content-Length', responseBytes.length)
      ..headers.set('Content-Range', 'bytes $start-$end/$contentLength')
      ..headers.set('Accept-Ranges', 'bytes')
      ..add(responseBytes)
      ..close();

    // Prefetch next chunks asynchronously
    _prefetchChunks(
      url,
      lastChunkIndex + 1,
      count: 2,
      contentLength: contentLength,
    ).catchError((_) {});
  }

  /// Handles full file requests
  Future<void> _handleFullRequest(HttpRequest request, String url) async {
    int contentLength = await _getContentLength(url);

    if (contentLength <= 0) {
      final resp = await http.get(Uri.parse(url));
      if (resp.statusCode == 200) {
        final bytes = resp.bodyBytes;
        _cache.put('$url:full', bytes);
        request.response
          ..statusCode = HttpStatus.ok
          ..headers.set('Content-Type', 'video/mp4')
          ..headers.set('Content-Length', bytes.length)
          ..headers.set('Accept-Ranges', 'bytes')
          ..add(bytes)
          ..close();
        return;
      } else {
        request.response.statusCode = resp.statusCode;
        await request.response.close();
        return;
      }
    }

    request.response
      ..statusCode = HttpStatus.ok
      ..headers.set('Content-Type', 'video/mp4')
      ..headers.set('Content-Length', contentLength)
      ..headers.set('Accept-Ranges', 'bytes');

    try {
      for (
        int chunkStart = 0;
        chunkStart < contentLength;
        chunkStart += chunkSize
      ) {
        final chunkEnd = (chunkStart + chunkSize - 1).clamp(
          0,
          contentLength - 1,
        );
        final key = '$url:$chunkStart';

        Uint8List? data = _cache.get(key);
        if (data == null) {
          data = await _fetchAndCacheChunk(url, chunkStart, chunkEnd);
          if (data == null) {
            throw Exception('Failed fetching chunk $chunkStart-$chunkEnd');
          }
        }
        request.response.add(data);
        await Future.delayed(Duration.zero);
      }
      await request.response.close();
    } catch (e) {
      try {
        await request.response.close();
      } catch (_) {}
      rethrow;
    }
  }

  /// Gets content length of remote resource
  Future<int> _getContentLength(String url) async {
    try {
      // Try HEAD request first
      final headResp = await http.head(Uri.parse(url));
      if (headResp.statusCode >= 200 && headResp.statusCode < 300) {
        final cl = headResp.headers['content-length'];
        if (cl != null) return int.parse(cl);
      }

      // Try range request
      final r = await http.get(Uri.parse(url), headers: {'Range': 'bytes=0-0'});
      if (r.statusCode == 206) {
        final cr = r.headers['content-range'];
        if (cr != null) {
          final parts = cr.split('/');
          if (parts.length == 2) return int.parse(parts[1]);
        }
      }

      // Fallback: full GET request
      final full = await http.get(Uri.parse(url));
      if (full.statusCode == 200) return full.bodyBytes.length;
    } catch (e) {
      print('Error getting content length: $e');
    }
    return -1;
  }

  /// Fetches and caches a chunk, deduplicating concurrent requests
  Future<Uint8List?> _fetchAndCacheChunk(
    String url,
    int chunkStart,
    int chunkEnd,
  ) async {
    final key = '$url:$chunkStart';

    // Check if fetch already in progress
    if (_completers.containsKey(key)) {
      return _completers[key]!.future;
    }

    // Create new completer
    final completer = Completer<Uint8List?>();
    _completers[key] = completer;

    try {
      final headers = {'Range': 'bytes=$chunkStart-$chunkEnd'};
      final resp = await http.get(Uri.parse(url), headers: headers);

      if (resp.statusCode == 206 || resp.statusCode == 200) {
        final bytes = resp.bodyBytes;
        _cache.put(key, bytes);
        completer.complete(bytes);
        return bytes;
      } else {
        print(
          'Upstream returned ${resp.statusCode} for range $chunkStart-$chunkEnd',
        );
        completer.complete(null);
        return null;
      }
    } catch (e) {
      print('Error fetching chunk: $e');
      completer.completeError(e);
      return null;
    } finally {
      _completers.remove(key);
    }
  }

  /// Prefetches upcoming chunks for smoother playback
  Future<void> _prefetchChunks(
    String url,
    int startChunkIndex, {
    int count = 1,
    required int contentLength,
  }) async {
    for (int i = 0; i < count; i++) {
      final idx = startChunkIndex + i;
      final chunkStart = idx * chunkSize;
      if (chunkStart >= contentLength) break;

      final chunkEnd = (chunkStart + chunkSize - 1).clamp(0, contentLength - 1);
      final key = '$url:$chunkStart';

      if (_cache.get(key) == null && !_completers.containsKey(key)) {
        _fetchAndCacheChunk(url, chunkStart, chunkEnd).catchError((e) {
          // Silently handle prefetch errors
          return null;
        });
      }
    }
  }

  /// Stops the proxy server gracefully
  Future<void> stop() async {
    _isShuttingDown = true;

    // Wait for active requests to complete (with timeout)
    final stopwatch = Stopwatch()..start();
    while (_activeRequests > 0 && stopwatch.elapsed.inSeconds < 5) {
      await Future.delayed(const Duration(milliseconds: 100));
    }

    await _server?.close(force: true);
    _server = null;
    _completers.clear();
    print('Proxy server stopped');
  }

  /// Generates a proxied URL for the original URL
  String getProxyUrl(String originalUrl) {
    return 'http://localhost:$port/video?url=${Uri.encodeComponent(originalUrl)}';
  }
}
