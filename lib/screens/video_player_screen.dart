import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import '../services/video_cache.dart';
import '../services/video_proxy_server.dart';
import '../widgets/cache_info_widget.dart';

class VideoPlayerScreen extends StatefulWidget {
  const VideoPlayerScreen({super.key});

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  late VideoPlayerController _controller;
  late VideoProxyServer _proxyServer;
  bool _isLoading = true;
  String? _error;
  final VideoCache _cache = VideoCache();

  @override
  void initState() {
    super.initState();
    _cache.addListener(_onCacheChanged);
    _initializeProxyAndVideo();
  }

  void _onCacheChanged() {
    if (mounted) {
      setState(() {}); // Trigger rebuild when cache changes
    }
  }

  Future<void> _initializeProxyAndVideo() async {
    try {
      // Start proxy server
      _proxyServer = VideoProxyServer(port: 8899);
      await _proxyServer.start();

      // Original video URL
      const originalUrl =
          'https://video-cdn.socialverseapp.com/kinha_1cbf341c-75ab-484e-b1dc-f4d9764a5a07.mp4';

      // Get proxied URL
      final proxiedUrl = _proxyServer.getProxyUrl(originalUrl);

      // Initialize video player
      _controller = VideoPlayerController.networkUrl(
        Uri.parse(proxiedUrl),
        videoPlayerOptions: VideoPlayerOptions(
          mixWithOthers: true,
          allowBackgroundPlayback: false,
        ),
      );

      _controller.addListener(() {
        if (_controller.value.hasError) {
          setState(() {
            _error = _controller.value.errorDescription;
          });
        }
      });

      await _controller.initialize();
      await _controller.setLooping(true);
      await _controller.play();

      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Failed to load video: $e';
          _isLoading = false;
        });
      }
    }
  }

  void _retry() {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    _initializeProxyAndVideo();
  }

  @override
  void dispose() {
    _cache.removeListener(_onCacheChanged);
    _controller.dispose();
    _proxyServer.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return _buildLoadingScreen();
    }

    if (_error != null) {
      return _buildErrorScreen();
    }

    return _buildPlayerScreen();
  }

  Widget _buildLoadingScreen() {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: const [
            CircularProgressIndicator(color: Colors.white),
            SizedBox(height: 16),
            Text(
              'Starting proxy server...',
              style: TextStyle(color: Colors.white),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorScreen() {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                _error!,
                style: const TextStyle(color: Colors.red),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              ElevatedButton(onPressed: _retry, child: const Text('Retry')),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPlayerScreen() {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Center(
            child: _controller.value.isInitialized
                ? AspectRatio(
                    aspectRatio: _controller.value.aspectRatio,
                    child: VideoPlayer(_controller),
                  )
                : const CircularProgressIndicator(color: Colors.white),
          ),
          Positioned(top: 50, right: 16, child: CacheInfoWidget(cache: _cache)),
        ],
      ),
    );
  }
}
