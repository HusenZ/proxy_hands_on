import 'package:flutter/material.dart';
import '../services/video_cache.dart';

class CacheInfoWidget extends StatelessWidget {
  final VideoCache cache;

  const CacheInfoWidget({Key? key, required this.cache}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            'Cache: ${(cache.cacheSize / 1024 / 1024).toStringAsFixed(2)} MB',
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
          Text(
            'Items: ${cache.itemCount}',
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
