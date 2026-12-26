/// On-Device AI Service: AssemblyAI + Groq Whisper + Auto-Discovering Multi-Key Gemini Pool (with Retry & Chunking) + Dual Burmese TTS.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../models/studio_models.dart';
import 'storage_service.dart';

const String kGeminiBase = 'https://generativelanguage.googleapis.com';

class AiService {
  /// Cache of discovered live generateContent models per API key prefix (10 min TTL).
  static final Map<String, ({DateTime at, List<String> models})> _modelCache = {};

  static Future<({bool ok, String status, String error})> verifyGeminiKey(String key) async {
    final k = key.trim();
    if (k.isEmpty) return (ok: false, status: 'unusable', error: 'API Key ထည့်ပါ။');
    final client = http.Client();
    try {
      final r = await client
          .get(Uri.parse('$kGeminiBase/v1beta/models?pageSize=60'), headers: {'x-goog-api-key': k})
          .timeout(const Duration(seconds: 18));
      if (r.statusCode == 429) return (ok: false, status: 'cooling', error: 'Quota Cooling (429)');
      if (r.statusCode == 200) return (ok: true, status: 'ready', error: '');
      return (ok: false, status: 'unusable', error: 'HTTP ${r.statusCode}');
    } catch (e) {
      return (ok: false, status: 'unusable', error: e.toString());
    } finally {
      client.close();
    }
  }

  static Future<({bool ok, String error})> verifyAssemblyAi(String key) async {
    final client = http.Client();
    try {
      final r = await client
          .get(Uri.parse('https://api.assemblyai.com/v2/transcript?limit=1'), headers: {'authorization': key.trim()})
          .timeout(const Duration(seconds: 18));
      return r.statusCode == 200 ? (ok: true, error: '') : (ok: false, error: 'HTTP ${r.statusCode}');
    } catch (e) {
      return (ok: false, error: e.toString());
    } finally {
      client.close();
    }
  }

  static Future<({bool ok, String error})> verifyGroq(String key) async {
    final client = http.Client();
    try {
      final r = await client
          .get(Uri.parse('https://api.groq.com/openai/v1/models'), headers: {'Authorization': 'Bearer ${key.trim()}'})
          .timeout(const Duration(seconds: 18));
      return r.statusCode == 200 ? (ok: true, error: '') : (ok: false, error: 'HTTP ${r.statusCode}');
    } catch (e) {
      return (ok: false, error: e.toString());
    } finally {
      client.close();
    }
  }

  /// Dynamically discover live generateContent Gemini models for this API key (prevents HTTP 404 forever!).
  static Future<List<String>> _discoverLiveGeminiModels(String apiKey) async {
    final cacheKey = apiKey.length >= 12 ? apiKey.substring(apiKey.length - 12) : apiKey;
    final cached = _modelCache[cacheKey];
    if (cached != null && DateTime.now().difference(cached.at).inMinutes < 10 && cached.models.isNotEmpty) {
      return cached.models;
    }

    const preferredOrder = [
      'gemini-3.5-flash',
      'gemini-3.8-flash-lite',
      'gemini-3.8-flash',
      'gemini-3.5-flash-lite',
      'gemini-flash-latest',
      'gemini-flash-lite-latest',
      'gemini-2.5-flash',
      'gemini-2.5-flash-lite',
      'gemini-2.0-flash',
    ];

    final client = http.Client();
    try {
      final r = await client
          .get(Uri.parse('$kGeminiBase/v1beta/models?pageSize=100'), headers: {'x-goog-api-key': apiKey})
          .timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        final liveSet = <String>{};
        final extraFlash = <String>[];
        for (final m in (j['models'] as List<dynamic>? ?? [])) {
          if (m is! Map<String, dynamic>) continue;
          final methods = (m['supportedGenerationMethods'] as List<dynamic>? ?? []).map((e) => e.toString()).toSet();
          if (!methods.contains('generateContent')) continue;
          final name = (m['name'] ?? '').toString().replaceFirst('models/', '').trim();
          if (name.isEmpty) continue;
          final lower = name.toLowerCase();
          if (lower.contains('tts') ||
              lower.contains('image') ||
              lower.contains('embedding') ||
              lower.contains('audio') ||
              lower.contains('robotics') ||
              lower.contains('computer-use') ||
              lower.contains('deep-research')) {
            continue;
          }
          liveSet.add(name);
          if (lower.contains('gemini') && lower.contains('flash') && !preferredOrder.contains(name)) {
            extraFlash.add(name);
          }
        }
        final ordered = <String>[
          for (final p in preferredOrder)
            if (liveSet.contains(p)) p,
          ...extraFlash.take(4),
        ];
        if (ordered.isNotEmpty) {
          _modelCache[cacheKey] = (at: DateTime.now(), models: ordered);
          return ordered;
        }
      }
    } catch (_) {
      // Fallback safely if discovery fails momentarily
    } finally {
      client.close();
    }

    return const [
      'gemini-3.5-flash',
      'gemini-3.8-flash-lite',
      'gemini-3.8-flash',
      'gemini-flash-latest',
      'gemini-flash-lite-latest',
    ];
  }

  /// Fast transcription via Groq Whisper-Large-v3-Turbo (with retry on mobile VPN hiccups)
  static Future<({String language, List<ScriptSegment> segments})> transcribeGroq({
    required String groqKey,
    required File audioMp3,
    void Function(String msg)? onStatus,
  }) async {
    onStatus?.call('Groq Whisper AI ဖြင့် အသံကို စာသားပြောင်းနေပါတယ်...');
    Object? lastErr;
    for (int attempt = 1; attempt <= 3; attempt++) {
      final client = http.Client();
      try {
        final req = http.MultipartRequest('POST', Uri.parse('https://api.groq.com/openai/v1/audio/transcriptions'))
          ..headers['Authorization'] = 'Bearer ${groqKey.trim()}'
          ..fields['model'] = 'whisper-large-v3-turbo'
          ..fields['response_format'] = 'verbose_json'
          ..files.add(await http.MultipartFile.fromPath('file', audioMp3.path));

        final streamed = await client.send(req).timeout(const Duration(seconds: 150));
        final body = await streamed.stream.bytesToString();
        if (streamed.statusCode == 200) {
          final j = jsonDecode(body) as Map<String, dynamic>;
          final lang = (j['language'] ?? 'auto').toString();
          final segs = <ScriptSegment>[];
          int i = 1;
          for (final s in (j['segments'] as List<dynamic>? ?? [])) {
            final m = s as Map<String, dynamic>;
            final txt = (m['text'] ?? '').toString().trim();
            if (txt.isEmpty) continue;
            segs.add(ScriptSegment(
              id: i++,
              startSec: (m['start'] as num?)?.toDouble() ?? 0.0,
              endSec: (m['end'] as num?)?.toDouble() ?? 1.0,
              originalText: txt,
              burmeseText: txt,
            ));
          }
          return (language: lang, segments: segs);
        }
        lastErr = Exception('Groq Whisper HTTP ${streamed.statusCode}: ${body.substring(0, body.length.clamp(0, 180))}');
        if (streamed.statusCode == 401 || streamed.statusCode == 403) break;
      } catch (e) {
        lastErr = e;
      } finally {
        client.close();
      }
      if (attempt < 3) {
        onStatus?.call('Groq ပြန်ချိတ်နေပါတယ် (Retry $attempt/2)...');
        await Future.delayed(Duration(seconds: attempt * 3));
      }
    }
    throw Exception(lastErr?.toString() ?? 'Groq Whisper failed');
  }

  /// Fast transcription via AssemblyAI (great for 2-3 hour movies!)
  static Future<({String language, List<ScriptSegment> segments})> transcribeAssemblyAi({
    required String aaiKey,
    required File audioMp3,
    void Function(String msg)? onStatus,
  }) async {
    final headers = {'authorization': aaiKey.trim()};
    onStatus?.call('AssemblyAI ဆီ အသံဖိုင် ပို့နေပါတယ်...');
    final up = await http
        .post(Uri.parse('https://api.assemblyai.com/v2/upload'), headers: headers, body: await audioMp3.readAsBytes())
        .timeout(const Duration(seconds: 150));
    if (up.statusCode != 200) throw Exception('AssemblyAI upload HTTP ${up.statusCode}');
    final uploadUrl = (jsonDecode(up.body) as Map<String, dynamic>)['upload_url'] as String;

    onStatus?.call('AssemblyAI က အသံကို စာသားပြောင်းနေပါတယ်...');
    final tr = await http
        .post(
          Uri.parse('https://api.assemblyai.com/v2/transcript'),
          headers: {...headers, 'content-type': 'application/json'},
          body: jsonEncode({'audio_url': uploadUrl, 'language_detection': true, 'punctuate': true}),
        )
        .timeout(const Duration(seconds: 30));
    if (tr.statusCode != 200 && tr.statusCode != 201) throw Exception('AssemblyAI start HTTP ${tr.statusCode}');
    final tid = (jsonDecode(tr.body) as Map<String, dynamic>)['id'] as String;

    for (int poll = 0; poll < 160; poll++) {
      await Future.delayed(const Duration(seconds: 3));
      final stResp = await http.get(Uri.parse('https://api.assemblyai.com/v2/transcript/$tid'), headers: headers);
      final st = jsonDecode(stResp.body) as Map<String, dynamic>;
      if (st['status'] == 'completed') {
        final lang = (st['language_code'] ?? 'auto').toString();
        final sentResp = await http.get(Uri.parse('https://api.assemblyai.com/v2/transcript/$tid/sentences'), headers: headers);
        final segs = <ScriptSegment>[];
        if (sentResp.statusCode == 200) {
          int idx = 1;
          for (final s in (jsonDecode(sentResp.body)['sentences'] as List<dynamic>? ?? [])) {
            final m = s as Map<String, dynamic>;
            segs.add(ScriptSegment(
              id: idx++,
              startSec: ((m['start'] as num?)?.toDouble() ?? 0) / 1000.0,
              endSec: ((m['end'] as num?)?.toDouble() ?? 1000) / 1000.0,
              originalText: (m['text'] ?? '').toString().trim(),
              burmeseText: (m['text'] ?? '').toString().trim(),
            ));
          }
        }
        return (language: lang, segments: segs);
      }
      if (st['status'] == 'error') throw Exception('AssemblyAI Error: ${st['error']}');
    }
    throw Exception('AssemblyAI Timed Out');
  }

  /// Translate/Retell raw transcript text using Multi-Key Gemini Pool in fast 35-segment batches!
  static Future<AnalysisResult> translateTranscriptWithGeminiPool({
    required List<String> apiKeys,
    required List<ScriptSegment> rawSegments,
    required double durationSec,
    required String detectedLanguage,
    required StudioRenderSettings cfg,
    required String transcriptEngine,
    void Function(String msg)? onStatus,
  }) async {
    if (apiKeys.isEmpty) throw Exception('Gemini API Key အနည်းဆုံး ၁ ခု ထည့်ပေးပါ။');

    final langDesc = switch (cfg.targetLanguage) {
      'english' => 'natural punchy conversational English',
      'thai' => 'natural conversational Thai',
      _ => 'natural colloquial Myanmar (Burmese Unicode — မြန်မာစကားပြော, NEVER Zawgyi)',
    };
    final goal = switch (cfg.studioMode) {
      'subtitle' => 'Translate every line into crisp readable $langDesc subtitles keeping exact start_sec and end_sec.',
      'translate' => 'Adapt every spoken line into vivid natural $langDesc movie dubbing matching start_sec and end_sec.',
      _ => 'Rewrite into a gripping viral Movie Recap narration in $langDesc synced cleanly to the video timeline beats.',
    };

    const batchSize = 35;
    final totalBatches = (rawSegments.length / batchSize).ceil().clamp(1, 999);
    final allSegments = <ScriptSegment>[];
    String titleMm = 'Movie Recap';
    String summaryMm = '';
    String engineUsed = '$transcriptEngine + Gemini';

    for (int b = 0; b < totalBatches; b++) {
      final start = b * batchSize;
      final end = (start + batchSize).clamp(0, rawSegments.length);
      final slice = rawSegments.sublist(start, end);
      if (slice.isEmpty) continue;

      if (totalBatches > 1) {
        onStatus?.call('မြန်မာ Script ဘာသာပြန်နေပါတယ် (Batch ${b + 1}/$totalBatches)...');
      } else {
        onStatus?.call('မြန်မာ Script ဘာသာပြန်နေပါတယ်...');
      }

      final compact = slice
          .map((s) => {'id': s.id, 'start_sec': s.startSec, 'end_sec': s.endSec, 'text': s.originalText})
          .toList();

      final prompt = '''You are an expert Myanmar Movie Recap & Film Translation specialist.
GOAL: $goal
TONE: ${cfg.tone}. ${cfg.customInstruction}
RULES: Pure clean Unicode ONLY (no brackets, no emojis, never Zawgyi). Keep lines speakable within each segment duration.

SOURCE TRANSCRIPT JSON (Part ${b + 1}/$totalBatches):
${jsonEncode(compact)}

Return ONLY valid JSON:
{"title_mm":"...","summary_mm":"...","segments":[{"id":1,"start_sec":0.0,"end_sec":4.0,"original_text":"...","burmese_text":"...","delivery_style":"..."}]}''';

      final res = await _callGeminiJsonWithPool(
        apiKeys: apiKeys,
        contents: [
          {
            'role': 'user',
            'parts': [
              {'text': prompt}
            ]
          }
        ],
        durationSec: durationSec,
        detectedLangFallback: detectedLanguage,
        engineLabel: '$transcriptEngine + Gemini',
        temperature: cfg.studioMode == 'subtitle' ? 0.45 : 0.72,
        onStatus: onStatus,
      );

      if (b == 0) {
        titleMm = res.titleMm;
        summaryMm = res.summaryMm;
        engineUsed = res.engineUsed;
      }
      allSegments.addAll(res.segments);
    }

    // Re-number sequentially and ensure clean non-overlapping timestamps
    allSegments.sort((a, b) => a.startSec.compareTo(b.startSec));
    for (int i = 0; i < allSegments.length; i++) {
      allSegments[i].id = i + 1;
      if (i + 1 < allSegments.length && allSegments[i].endSec > allSegments[i + 1].startSec) {
        allSegments[i].endSec = (allSegments[i + 1].startSec - 0.05).clamp(allSegments[i].startSec + 0.35, allSegments[i + 1].startSec);
      }
    }

    return AnalysisResult(
      titleMm: titleMm,
      summaryMm: summaryMm,
      detectedLanguage: detectedLanguage,
      engineUsed: engineUsed,
      segments: allSegments,
    );
  }

  /// Direct Gemini Multimodal Audio+Video Analysis (uploads small audio/video via Files API, also detects logos & old subs!)
  static Future<AnalysisResult> analyzeMediaDirectWithGeminiPool({
    required List<String> apiKeys,
    required File mediaFile,
    required String mimeType,
    required double durationSec,
    required StudioRenderSettings cfg,
    void Function(String msg)? onStatus,
  }) async {
    if (apiKeys.isEmpty) throw Exception('Gemini API Key အနည်းဆုံး ၁ ခု ထည့်ပေးပါ။');

    final langDesc = switch (cfg.targetLanguage) {
      'english' => 'natural punchy conversational English',
      'thai' => 'natural conversational Thai',
      _ => 'natural colloquial Myanmar (Burmese Unicode — မြန်မာစကားပြော, NEVER Zawgyi)',
    };
    final beatRule = durationSec > 120 ? 'each 8 to 15 seconds long (max ~35 beats)' : 'each 3.5 to 7.5 seconds long';
    final goal = switch (cfg.studioMode) {
      'subtitle' => 'Transcribe all speech accurately and translate into crisp $langDesc subtitles across 0.0s..${durationSec.toStringAsFixed(1)}s.',
      'translate' => 'Listen to all speech and write vivid time-matched $langDesc dubbed lines across 0.0s..${durationSec.toStringAsFixed(1)}s.',
      _ => 'Watch/listen across 0.0s..${durationSec.toStringAsFixed(1)}s and write a viral Movie Recap narration in $langDesc ($beatRule) with an exciting opening hook.',
    };

    final prompt = '''You are a Myanmar Movie Recap & Film Translation director.
GOAL: $goal
TONE: ${cfg.tone}. ${cfg.customInstruction}
RULES: Pure clean Unicode ONLY (no brackets, no emojis, never Zawgyi).
Also visually detect any corner logos (`detected_logos` in 0..100 pct) and any hardcoded subtitles (`detected_subtitle_band`).

Return ONLY valid JSON:
{
  "title_mm": "...",
  "detected_language": "...",
  "summary_mm": "...",
  "detected_logos": [{"label":"Logo","x_pct":80,"y_pct":3,"w_pct":16,"h_pct":10}],
  "detected_subtitle_band": {"has_burned_subtitles": false, "y_pct": 82, "h_pct": 13},
  "segments": [{"id":1,"start_sec":0.0,"end_sec":4.2,"original_text":"...","burmese_text":"...","delivery_style":"..."}]
}''';

    final errors = <String>[];
    for (int kIdx = 0; kIdx < apiKeys.length; kIdx++) {
      final key = apiKeys[kIdx];
      String? fileName;
      try {
        onStatus?.call(kIdx == 0 ? 'Gemini AI ဆီ မီဒီယာ ပို့နေပါတယ်...' : 'Key #${kIdx + 1} ဖြင့် ပို့နေပါတယ်...');
        final uploaded = await _uploadToGeminiFiles(key, mediaFile, mimeType, onStatus: onStatus);
        fileName = uploaded.name;

        final res = await _callGeminiJsonWithPool(
          apiKeys: [key],
          contents: [
            {
              'role': 'user',
              'parts': [
                {
                  'file_data': {'mime_type': mimeType, 'file_uri': uploaded.uri}
                },
                {'text': prompt},
              ]
            }
          ],
          durationSec: durationSec,
          detectedLangFallback: 'Auto',
          engineLabel: 'Gemini Direct',
          temperature: cfg.studioMode == 'subtitle' ? 0.45 : 0.72,
          onStatus: onStatus,
        );
        return res;
      } catch (e) {
        errors.add('Key#${kIdx + 1}: $e');
      } finally {
        if (fileName != null) {
          http.delete(Uri.parse('$kGeminiBase/v1beta/$fileName'), headers: {'x-goog-api-key': key}).ignore();
        }
      }
    }
    throw Exception('Gemini Key Pool အားလုံး မအောင်မြင်ပါ: ${errors.join(" | ")}');
  }

  static Future<({String name, String uri})> _uploadToGeminiFiles(
    String apiKey,
    File file,
    String mimeType, {
    void Function(String msg)? onStatus,
  }) async {
    final len = await file.length();
    final client = http.Client();
    try {
      final initResp = await client
          .post(
            Uri.parse('$kGeminiBase/upload/v1beta/files'),
            headers: {
              'x-goog-api-key': apiKey,
              'X-Goog-Upload-Protocol': 'resumable',
              'X-Goog-Upload-Command': 'start',
              'X-Goog-Upload-Header-Content-Length': '$len',
              'X-Goog-Upload-Header-Content-Type': mimeType,
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'file': {'display_name': file.uri.pathSegments.last}}),
          )
          .timeout(const Duration(seconds: 45));
      if (initResp.statusCode != 200 && initResp.statusCode != 201) {
        throw Exception('Upload init HTTP ${initResp.statusCode}');
      }
      final uploadUrl = initResp.headers['x-goog-upload-url'];
      if (uploadUrl == null) throw Exception('No upload URL');

      final bytes = await file.readAsBytes();
      final upResp = await client
          .post(
            Uri.parse(uploadUrl),
            headers: {
              'Content-Length': '$len',
              'X-Goog-Upload-Offset': '0',
              'X-Goog-Upload-Command': 'upload, finalize',
            },
            body: bytes,
          )
          .timeout(const Duration(seconds: 180));
      if (upResp.statusCode != 200 && upResp.statusCode != 201) {
        throw Exception('Upload HTTP ${upResp.statusCode}');
      }
      final fInfo = (jsonDecode(upResp.body) as Map<String, dynamic>)['file'] as Map<String, dynamic>;
      final fName = fInfo['name'] as String;
      final fUri = fInfo['uri'] as String;

      onStatus?.call('Gemini AI က ဗီဒီယိုကို စစ်ဆေးနေပါတယ်...');
      for (int i = 0; i < 60; i++) {
        final stR = await client.get(Uri.parse('$kGeminiBase/v1beta/$fName'), headers: {'x-goog-api-key': apiKey});
        if (stR.statusCode == 200) {
          final st = jsonDecode(stR.body) as Map<String, dynamic>;
          if (st['state'] == 'ACTIVE') return (name: fName, uri: fUri);
          if (st['state'] == 'FAILED') throw Exception('Gemini file processing failed');
        }
        await Future.delayed(const Duration(seconds: 2));
      }
      throw Exception('Gemini file processing timed out');
    } finally {
      client.close();
    }
  }

  static Future<AnalysisResult> _callGeminiJsonWithPool({
    required List<String> apiKeys,
    required List<Map<String, dynamic>> contents,
    required double durationSec,
    required String detectedLangFallback,
    required String engineLabel,
    required double temperature,
    void Function(String msg)? onStatus,
  }) async {
    final payload = jsonEncode({
      'contents': contents,
      'generationConfig': {'temperature': temperature, 'responseMimeType': 'application/json'},
    });

    final errors = <String>[];
    for (int kIdx = 0; kIdx < apiKeys.length; kIdx++) {
      final key = apiKeys[kIdx];
      final models = await _discoverLiveGeminiModels(key);

      for (final model in models) {
        // Retry up to 3 times on transient 503 / 429 / VPN connection abort!
        for (int attempt = 1; attempt <= 3; attempt++) {
          final client = http.Client();
          try {
            if (attempt > 1) {
              onStatus?.call('$model ပြန်ချိတ်နေပါတယ် (Retry $attempt/3)...');
            }
            final r = await client
                .post(
                  Uri.parse('$kGeminiBase/v1beta/models/$model:generateContent'),
                  headers: {'Content-Type': 'application/json', 'x-goog-api-key': key},
                  body: payload,
                )
                .timeout(const Duration(seconds: 120));

            if (r.statusCode == 200) {
              final j = jsonDecode(r.body) as Map<String, dynamic>;
              final cands = j['candidates'] as List<dynamic>? ?? [];
              if (cands.isEmpty) {
                errors.add('$model empty candidates');
                break;
              }
              final parts = (cands.first['content']?['parts'] as List<dynamic>? ?? []);
              var rawText = parts.map((p) => (p['text'] ?? '').toString()).join('').trim();
              rawText = rawText.replaceAll(RegExp(r'^```(?:json)?\s*'), '').replaceAll(RegExp(r'\s*```$'), '');
              final parsed = jsonDecode(rawText) as Map<String, dynamic>;
              final segs = _sanitizeSegments(parsed['segments'] as List<dynamic>? ?? [], durationSec);
              if (segs.isEmpty) {
                errors.add('$model empty segments');
                break;
              }

              final logos = <DetectedLogo>[];
              for (final l in (parsed['detected_logos'] as List<dynamic>? ?? []).take(5)) {
                if (l is Map<String, dynamic>) {
                  logos.add(DetectedLogo(
                    label: (l['label'] ?? 'Logo').toString(),
                    xPct: ((l['x_pct'] as num?)?.toDouble() ?? 0).clamp(0, 95),
                    yPct: ((l['y_pct'] as num?)?.toDouble() ?? 0).clamp(0, 95),
                    wPct: ((l['w_pct'] as num?)?.toDouble() ?? 12).clamp(2, 45),
                    hPct: ((l['h_pct'] as num?)?.toDouble() ?? 8).clamp(2, 30),
                  ));
                }
              }
              final rb = parsed['detected_subtitle_band'] as Map<String, dynamic>?;
              final subBand = DetectedSubBand(
                hasBurnedSubs: rb?['has_burned_subtitles'] == true,
                yPct: ((rb?['y_pct'] as num?)?.toDouble() ?? 82).clamp(45, 92),
                hPct: ((rb?['h_pct'] as num?)?.toDouble() ?? 13).clamp(6, 28),
              );
              return AnalysisResult(
                titleMm: (parsed['title_mm'] ?? 'Movie Recap').toString().trim(),
                summaryMm: (parsed['summary_mm'] ?? '').toString().trim(),
                detectedLanguage: (parsed['detected_language'] ?? detectedLangFallback).toString(),
                engineUsed: '$engineLabel ($model)',
                segments: segs,
                detectedLogos: logos,
                subBand: subBand,
              );
            }

            if (r.statusCode == 404) {
              errors.add('$model HTTP 404');
              break; // Model unavailable — skip immediately to next live model
            }
            if (r.statusCode == 401 || r.statusCode == 403) {
              errors.add('Key#${kIdx + 1} HTTP ${r.statusCode}');
              break;
            }
            // Transient overload / rate-limit: backoff & retry!
            if (r.statusCode == 503 || r.statusCode == 429 || r.statusCode >= 500) {
              errors.add('$model HTTP ${r.statusCode}');
              if (attempt < 3) {
                await Future.delayed(Duration(seconds: attempt == 1 ? 3 : 6));
                continue;
              }
              break;
            }
            errors.add('$model HTTP ${r.statusCode}');
            break;
          } catch (e) {
            final msg = e.toString();
            errors.add('$model: ${msg.substring(0, msg.length.clamp(0, 90))}');
            if (attempt < 3) {
              await Future.delayed(Duration(seconds: attempt == 1 ? 2 : 5));
              continue;
            }
          } finally {
            client.close();
          }
        }
      }
    }
    throw Exception('Gemini failed: ${errors.take(4).join(" | ")}');
  }

  static List<ScriptSegment> _sanitizeSegments(List<dynamic> raw, double durationSec) {
    final list = <ScriptSegment>[];
    int idx = 1;
    for (final s in raw) {
      if (s is! Map<String, dynamic>) continue;
      final txt = (s['burmese_text'] ?? s['translated_text'] ?? '').toString().trim();
      if (txt.isEmpty) continue;
      final s0 = ((s['start_sec'] as num?)?.toDouble() ?? 0.0).clamp(0.0, (durationSec - 0.4).clamp(0.0, 99999));
      final s1 = ((s['end_sec'] as num?)?.toDouble() ?? (s0 + 3.0)).clamp(s0 + 0.4, durationSec > 0 ? durationSec : s0 + 5.0);
      list.add(ScriptSegment(
        id: idx++,
        startSec: double.parse(s0.toStringAsFixed(2)),
        endSec: double.parse(s1.toStringAsFixed(2)),
        originalText: (s['original_text'] ?? '').toString().trim(),
        burmeseText: txt,
        deliveryStyle: (s['delivery_style'] ?? 'Engaging movie recap').toString().trim(),
      ));
    }
    list.sort((a, b) => a.startSec.compareTo(b.startSec));
    for (int i = 0; i < list.length; i++) {
      list[i].id = i + 1;
      if (i + 1 < list.length && list[i].endSec > list[i + 1].startSec) {
        list[i].endSec = (list[i + 1].startSec - 0.05).clamp(list[i].startSec + 0.35, list[i + 1].startSec);
      }
    }
    return list;
  }

  /// Synthesize one Burmese voiceover line (with automatic 3x retry on VPN / Render cold-start)
  static Future<File> synthesizeVoiceLine({
    required List<String> apiKeys,
    required String text,
    required String voiceSpec,
    required String style,
    required double speed,
    required int pitchHz,
    required File outFile,
    int batchIdx = 0,
  }) async {
    final isGemini = voiceSpec.startsWith('gemini:') && apiKeys.isNotEmpty;
    if (isGemini) {
      final vid = voiceSpec.split(':').last;
      final key = apiKeys[batchIdx % apiKeys.length];
      final audioBytes = await _tryGeminiTts(key, text, vid, style, batchIdx);
      if (audioBytes != null) {
        await outFile.writeAsBytes(audioBytes);
        return outFile;
      }
    }

    // Native Myanmar Neural TTS (my-MM-ThihaNeural / my-MM-NilarNeural) with 3x retry!
    Object? lastErr;
    for (int attempt = 1; attempt <= 3; attempt++) {
      final client = http.Client();
      try {
        final r = await client
            .post(
              Uri.parse('$kCloudApiBase/api/voice-preview'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'voice_spec': voiceSpec.startsWith('edge:') ? voiceSpec : 'edge:my-MM-ThihaNeural',
                'speed': speed,
                'pitch_hz': pitchHz,
                'text': text,
                'api_keys': apiKeys,
              }),
            )
            .timeout(const Duration(seconds: 75));
        if (r.statusCode == 200 && r.bodyBytes.length >= 500) {
          await outFile.writeAsBytes(r.bodyBytes);
          return outFile;
        }
        lastErr = Exception('TTS HTTP ${r.statusCode}');
      } catch (e) {
        lastErr = e;
      } finally {
        client.close();
      }
      if (attempt < 3) await Future.delayed(Duration(seconds: attempt * 3));
    }
    throw Exception('TTS failed: $lastErr');
  }

  static Future<Uint8List?> _tryGeminiTts(String apiKey, String text, String voice, String style, int batchIdx) async {
    final primary = batchIdx.isEven ? 'gemini-3.8-flash-tts' : 'gemini-3.8-flash-lite-tts';
    for (final model in [primary, 'gemini-3.8-flash-lite-tts']) {
      final client = http.Client();
      try {
        final r = await client
            .post(
              Uri.parse('$kGeminiBase/v1beta/interactions'),
              headers: {'Content-Type': 'application/json', 'x-goog-api-key': apiKey},
              body: jsonEncode({
                'model': model,
                'input': [
                  {
                    'type': 'user_input',
                    'content': [
                      {
                        'type': 'text',
                        'text': text,
                        'annotations': [
                          {'type': 'speech_metadata', 'style': style}
                        ],
                      }
                    ]
                  }
                ],
                'response_format': {'type': 'audio'},
                'generation_config': {
                  'speech_config': [
                    {'voice': voice}
                  ]
                },
              }),
            )
            .timeout(const Duration(seconds: 60));
        if (r.statusCode == 200) {
          final body = jsonDecode(r.body) as Map<String, dynamic>;
          for (final st in (body['steps'] as List<dynamic>? ?? [])) {
            for (final c in (st['content'] as List<dynamic>? ?? [])) {
              if (c is Map && c['type'] == 'audio' && c['data'] != null) {
                return base64Decode(c['data'].toString());
              }
            }
          }
        }
      } catch (_) {
      } finally {
        client.close();
      }
    }
    return null;
  }
}
