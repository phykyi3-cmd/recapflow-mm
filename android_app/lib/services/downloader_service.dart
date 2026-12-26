/// On-Device Video Link Downloader using User's Own Phone IP (YouTube, TikTok Watermark-Free, Direct MP4).
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

class DownloaderService {
  static bool isYouTube(String url) {
    final lower = url.toLowerCase();
    return lower.contains('youtube.com') || lower.contains('youtu.be');
  }

  static bool isTikTok(String url) {
    final lower = url.toLowerCase();
    return lower.contains('tiktok.com') || lower.contains('douyin.com');
  }

  /// Download YouTube, TikTok (watermark-free), or direct MP4 straight onto the user's phone!
  static Future<({File file, String title})> downloadLink({
    required String url,
    required Directory outDir,
    void Function(double progress, String status)? onProgress,
  }) async {
    final cleanUrl = url.trim();
    if (!cleanUrl.startsWith('http://') && !cleanUrl.startsWith('https://')) {
      throw Exception('ဗီဒီယို Link မမှန်ပါ (http/https ထည့်ပါ)။');
    }
    await outDir.create(recursive: true);
    final outFile = File('${outDir.path}/source.mp4');

    if (isYouTube(cleanUrl)) {
      return _downloadYouTubeOnDevice(cleanUrl, outFile, onProgress: onProgress);
    }
    if (isTikTok(cleanUrl)) {
      return _downloadTikTok(cleanUrl, outFile, onProgress: onProgress);
    }
    return _downloadDirectMp4(cleanUrl, outFile, onProgress: onProgress);
  }

  static Future<({File file, String title})> _downloadYouTubeOnDevice(
    String url,
    File outFile, {
    void Function(double progress, String status)? onProgress,
  }) async {
    onProgress?.call(0.05, 'YouTube ဗီဒီယို အချက်အလက် ရှာဖွေနေပါတယ်...');
    final yt = YoutubeExplode();
    try {
      final video = await yt.videos.get(url);
      final title = video.title;
      final manifest = await yt.videos.streamsClient.getManifest(video.id);

      // Prefer muxed MP4 stream (contains both video + audio, fast single-file download on phone!)
      final muxedList = manifest.muxed.toList()
        ..sort((a, b) => b.videoResolution.height.compareTo(a.videoResolution.height));
      if (muxedList.isEmpty) {
        throw Exception('YouTube MP4 stream ရှာမတွေ့ပါ — ဖုန်းထဲ Save ပြီး တင်သုံးကြည့်ပါ။');
      }
      final streamInfo = muxedList.first;
      final totalBytes = streamInfo.size.totalBytes;
      final stream = yt.videos.streamsClient.get(streamInfo);
      final sink = outFile.openWrite();
      int received = 0;

      onProgress?.call(0.12, 'YouTube ဗီဒီယို ဒေါင်းလုဒ်ဆွဲနေပါတယ်...');
      await for (final chunk in stream) {
        sink.add(chunk);
        received += chunk.length;
        if (totalBytes > 0) {
          final pct = (received / totalBytes).clamp(0.0, 1.0);
          onProgress?.call(0.12 + pct * 0.86, 'YouTube ဒေါင်းလုဒ်ဆွဲနေပါတယ် (${(pct * 100).round()}%)...');
        }
      }
      await sink.flush();
      await sink.close();
      return (file: outFile, title: title);
    } finally {
      yt.close();
    }
  }

  static Future<({File file, String title})> _downloadTikTok(
    String url,
    File outFile, {
    void Function(double progress, String status)? onProgress,
  }) async {
    onProgress?.call(0.10, 'TikTok ဗီဒီယို Link ချိတ်ဆက်နေပါတယ်...');
    final resp = await http
        .post(
          Uri.parse('https://www.tikwm.com/api/'),
          body: {'url': url, 'hd': '1'},
          headers: {'User-Agent': 'Mozilla/5.0 (Linux; Android 14) RecapFlowStudio/3.0'},
        )
        .timeout(const Duration(seconds: 35));
    if (resp.statusCode != 200) {
      throw Exception('TikTok API Error (HTTP ${resp.statusCode})');
    }
    final j = jsonDecode(resp.body) as Map<String, dynamic>;
    if (j['code'] != 0 || j['data'] == null) {
      throw Exception('TikTok ဗီဒီယို မရရှိပါ: ${j['msg'] ?? 'Unavailable'}');
    }
    final data = j['data'] as Map<String, dynamic>;
    final title = (data['title'] ?? 'TikTok Video').toString().trim();
    var mediaUrl = (data['hdplay'] ?? data['play'] ?? '').toString();
    if (mediaUrl.isEmpty) throw Exception('TikTok MP4 URL ရှာမတွေ့ပါ။');
    if (mediaUrl.startsWith('/')) mediaUrl = 'https://www.tikwm.com$mediaUrl';

    return _downloadDirectMp4(mediaUrl, outFile, titleOverride: title, onProgress: onProgress);
  }

  static Future<({File file, String title})> _downloadDirectMp4(
    String url,
    File outFile, {
    String? titleOverride,
    void Function(double progress, String status)? onProgress,
  }) async {
    onProgress?.call(0.15, 'ဗီဒီယို ဖိုင် ဒေါင်းလုဒ်ဆွဲနေပါတယ်...');
    final client = http.Client();
    try {
      final req = http.Request('GET', Uri.parse(url));
      final resp = await client.send(req).timeout(const Duration(seconds: 90));
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception('Download HTTP ${resp.statusCode} — ဖုန်းထဲ အရင် Save ပြီး တင်သုံးကြည့်ပါ။');
      }
      final total = resp.contentLength ?? 0;
      final sink = outFile.openWrite();
      int received = 0;
      await for (final chunk in resp.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          final pct = (received / total).clamp(0.0, 1.0);
          onProgress?.call(0.15 + pct * 0.83, 'ဒေါင်းလုဒ်ဆွဲနေပါတယ် (${(pct * 100).round()}%)...');
        }
      }
      await sink.flush();
      await sink.close();
      return (file: outFile, title: titleOverride ?? 'Imported Video');
    } finally {
      client.close();
    }
  }
}
