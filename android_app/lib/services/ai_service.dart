/// On-Device AI Service: Fast Timeout + Force-Close Sockets + Thinking-Off Gemini Pool + Groq LLM Fallback + Dual Burmese TTS.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../models/studio_models.dart';
import 'nara_engine.dart';
import 'storage_service.dart';

const String kGeminiBase = 'https://generativelanguage.googleapis.com';

class AiService {
  /// Cache of discovered live generateContent models per API key prefix (10 min TTL).
  static final Map<String, ({DateTime at, List<String> models})> _modelCache = {};

  static ({HttpClient raw, IOClient client}) _newFastClient({int connectTimeoutSec = 15}) {
    final raw = HttpClient()
      ..connectionTimeout = Duration(seconds: connectTimeoutSec)
      ..idleTimeout = const Duration(seconds: 20);
    return (raw: raw, client: IOClient(raw));
  }

  static Future<({bool ok, String status, String error})> verifyGeminiKey(String key) async {
    final k = key.trim();
    if (k.isEmpty) return (ok: false, status: 'unusable', error: 'API Key ထည့်ပါ။');
    final h = _newFastClient(connectTimeoutSec: 12);
    try {
      final r = await h.client
          .get(Uri.parse('$kGeminiBase/v1beta/models?pageSize=60'), headers: {'x-goog-api-key': k})
          .timeout(const Duration(seconds: 15));
      if (r.statusCode == 429) return (ok: false, status: 'cooling', error: 'Quota Cooling (429)');
      if (r.statusCode == 200) return (ok: true, status: 'ready', error: '');
      return (ok: false, status: 'unusable', error: 'HTTP ${r.statusCode}');
    } catch (e) {
      return (ok: false, status: 'unusable', error: e.toString());
    } finally {
      h.raw.close(force: true);
    }
  }

  static Future<({bool ok, String error})> verifyAssemblyAi(String key) async {
    final h = _newFastClient(connectTimeoutSec: 12);
    try {
      final r = await h.client
          .get(Uri.parse('https://api.assemblyai.com/v2/transcript?limit=1'), headers: {'authorization': key.trim()})
          .timeout(const Duration(seconds: 15));
      return r.statusCode == 200 ? (ok: true, error: '') : (ok: false, error: 'HTTP ${r.statusCode}');
    } catch (e) {
      return (ok: false, error: e.toString());
    } finally {
      h.raw.close(force: true);
    }
  }

  static Future<({bool ok, String error})> verifyGroq(String key) async {
    final h = _newFastClient(connectTimeoutSec: 12);
    try {
      final r = await h.client
          .get(Uri.parse('https://api.groq.com/openai/v1/models'), headers: {'Authorization': 'Bearer ${key.trim()}'})
          .timeout(const Duration(seconds: 15));
      return r.statusCode == 200 ? (ok: true, error: '') : (ok: false, error: 'HTTP ${r.statusCode}');
    } catch (e) {
      return (ok: false, error: e.toString());
    } finally {
      h.raw.close(force: true);
    }
  }

  static Future<({bool ok, String error})> verifyOpenRouter(String key) async {
    final h = _newFastClient(connectTimeoutSec: 12);
    try {
      final r = await h.client
          .get(Uri.parse('https://openrouter.ai/api/v1/auth/key'), headers: {'Authorization': 'Bearer ${key.trim()}'})
          .timeout(const Duration(seconds: 15));
      return r.statusCode == 200 ? (ok: true, error: '') : (ok: false, error: 'HTTP ${r.statusCode}');
    } catch (e) {
      return (ok: false, error: e.toString());
    } finally {
      h.raw.close(force: true);
    }
  }

  /// Dynamically discover TOP 4 fastest live generateContent Gemini models (preferring fast lite/flash models!).
  static Future<List<String>> _discoverLiveGeminiModels(String apiKey) async {
    final cacheKey = apiKey.length >= 12 ? apiKey.substring(apiKey.length - 12) : apiKey;
    final cached = _modelCache[cacheKey];
    if (cached != null && DateTime.now().difference(cached.at).inMinutes < 10 && cached.models.isNotEmpty) {
      return cached.models;
    }

    const preferredOrder = [
      'gemini-flash-lite-latest',
      'gemini-3.5-flash-lite',
      'gemini-3.1-flash-lite',
      'gemini-3.1-flash-lite-preview',
      'gemini-3.5-flash',
      'gemini-3.8-flash',
      'gemini-flash-latest',
    ];

    final h = _newFastClient(connectTimeoutSec: 10);
    try {
      final r = await h.client
          .get(Uri.parse('$kGeminiBase/v1beta/models?pageSize=100'), headers: {'x-goog-api-key': apiKey})
          .timeout(const Duration(seconds: 12));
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
          ...extraFlash,
        ].take(5).toList();
        if (ordered.isNotEmpty) {
          _modelCache[cacheKey] = (at: DateTime.now(), models: ordered);
          return ordered;
        }
      }
    } catch (_) {
    } finally {
      h.raw.close(force: true);
    }

    return const [
      'gemini-flash-lite-latest',
      'gemini-3.5-flash-lite',
      'gemini-3.1-flash-lite',
      'gemini-3.5-flash',
    ];
  }

  /// Fast transcription via Groq Whisper-Large-v3-Turbo (with retry on mobile VPN hiccups)
  static Future<({String language, List<ScriptSegment> segments})> transcribeGroq({
    required String groqKey,
    required File audioMp3,
    void Function(String msg)? onStatus,
    bool Function()? isCancelled,
  }) async {
    onStatus?.call('Groq Whisper AI ဖြင့် အသံကို စာသားပြောင်းနေပါတယ်...');
    Object? lastErr;
    for (int attempt = 1; attempt <= 3; attempt++) {
      if (isCancelled?.call() == true) throw Exception('Cancelled');
      final h = _newFastClient(connectTimeoutSec: 20);
      try {
        final req = http.MultipartRequest('POST', Uri.parse('https://api.groq.com/openai/v1/audio/transcriptions'))
          ..headers['Authorization'] = 'Bearer ${groqKey.trim()}'
          ..fields['model'] = 'whisper-large-v3-turbo'
          ..fields['response_format'] = 'verbose_json'
          ..files.add(await http.MultipartFile.fromPath('file', audioMp3.path));

        final streamed = await h.client.send(req).timeout(const Duration(seconds: 90));
        final body = await streamed.stream.bytesToString().timeout(const Duration(seconds: 60));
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
        h.raw.close(force: true);
      }
      if (attempt < 3) {
        onStatus?.call('Groq ပြန်ချိတ်နေပါတယ် (Retry $attempt/2)...');
        await Future.delayed(Duration(seconds: attempt * 2));
      }
    }
    throw Exception(lastErr?.toString() ?? 'Groq Whisper failed');
  }

  /// Fast transcription via AssemblyAI (great for 2-3 hour movies!)
  static Future<({String language, List<ScriptSegment> segments})> transcribeAssemblyAi({
    required String aaiKey,
    required File audioMp3,
    void Function(String msg)? onStatus,
    bool Function()? isCancelled,
  }) async {
    final headers = {'authorization': aaiKey.trim()};
    final h = _newFastClient(connectTimeoutSec: 20);
    try {
      onStatus?.call('AssemblyAI ဆီ အသံဖိုင် ပို့နေပါတယ်...');
      final up = await h.client
          .post(Uri.parse('https://api.assemblyai.com/v2/upload'), headers: headers, body: await audioMp3.readAsBytes())
          .timeout(const Duration(seconds: 120));
      if (up.statusCode != 200) throw Exception('AssemblyAI upload HTTP ${up.statusCode}');
      final uploadUrl = (jsonDecode(up.body) as Map<String, dynamic>)['upload_url'] as String;

      onStatus?.call('AssemblyAI က အသံကို စာသားပြောင်းနေပါတယ်...');
      final tr = await h.client
          .post(
            Uri.parse('https://api.assemblyai.com/v2/transcript'),
            headers: {...headers, 'content-type': 'application/json'},
            body: jsonEncode({'audio_url': uploadUrl, 'language_detection': true, 'punctuate': true}),
          )
          .timeout(const Duration(seconds: 30));
      if (tr.statusCode != 200 && tr.statusCode != 201) throw Exception('AssemblyAI start HTTP ${tr.statusCode}');
      final tid = (jsonDecode(tr.body) as Map<String, dynamic>)['id'] as String;

      for (int poll = 0; poll < 160; poll++) {
        if (isCancelled?.call() == true) throw Exception('Cancelled');
        await Future.delayed(const Duration(seconds: 3));
        final stResp = await h.client
            .get(Uri.parse('https://api.assemblyai.com/v2/transcript/$tid'), headers: headers)
            .timeout(const Duration(seconds: 20));
        final st = jsonDecode(stResp.body) as Map<String, dynamic>;
        if (st['status'] == 'completed') {
          final lang = (st['language_code'] ?? 'auto').toString();
          final sentResp = await h.client
              .get(Uri.parse('https://api.assemblyai.com/v2/transcript/$tid/sentences'), headers: headers)
              .timeout(const Duration(seconds: 25));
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
    } finally {
      h.raw.close(force: true);
    }
  }

  /// Translate/Retell raw transcript text in small fast 20-segment chunks (Gemini Pool + Groq + OpenRouter Free!).
  static Future<AnalysisResult> translateTranscriptWithGeminiPool({
    required List<String> apiKeys,
    required List<ScriptSegment> rawSegments,
    required double durationSec,
    required String detectedLanguage,
    required StudioRenderSettings cfg,
    required String transcriptEngine,
    String groqKey = '',
    String openRouterKey = '',
    void Function(String msg)? onStatus,
    bool Function()? isCancelled,
  }) async {
    if (apiKeys.isEmpty && groqKey.trim().isEmpty && openRouterKey.trim().isEmpty) {
      throw Exception('Keys Tab မှာ Gemini, Groq သို့မဟုတ် OpenRouter Key အနည်းဆုံး ၁ ခု ထည့်ပေးပါ။');
    }
    if (rawSegments.isEmpty) {
      throw Exception('ဒီဗီဒီယိုထဲမှာ စကားပြောသံ ရှာမတွေ့ပါ — Transcribe Engine ကို Gemini Vision Direct ပြောင်းစမ်းကြည့်ပါ။');
    }

    final langDesc = switch (cfg.targetLanguage) {
      'english' => 'natural punchy conversational English',
      'thai' => 'natural conversational Thai',
      _ => '100% SPOKEN COLLOQUIAL YANGON BURMESE (မြန်မာစကားပြောဟန် — "ဗျာ", "နော်", "ဟာ...", "တကယ်ကြီးလား", "အဲ့ဒီအချိန်မှာပဲ...", NEVER stiff news-anchor textbook Burmese, NEVER Zawgyi)',
    };
    final trimRule = cfg.smartRecapTrim
        ? '5. SMART RECAP TRIM: SKIP boring silence/filler lines — keep ONLY the dramatic, high-retention plot highlights (tight 4–10s beats) with exact start_sec and end_sec so the app cuts out dead filler automatically!'
        : '5. Cover the entire timeline cleanly without gaps.';
    final goal = switch (cfg.studioMode) {
      'subtitle' => 'Translate every line accurately into crisp readable $langDesc subtitles keeping exact start_sec and end_sec.',
      'translate' => 'Adapt every spoken line into vivid natural $langDesc movie dubbing matching start_sec and end_sec.',
      _ => '''Rewrite the ENTIRE story into an authentic, addictive 3RD-PERSON HUMAN-EMOTION MYANMAR MOVIE RECAP narration in $langDesc (like Cobra Zee / Channel Myanmar Recap).
STRICT RECAP & HUMAN-EMOTION LAWS:
1. ALWAYS narrate in 3RD-PERSON CHARISMATIC STORYTELLER VOICE ("မင်းသားက...", "မင်းသမီးလေးက...", "အဲ့ဒီအချိန်မှာပဲ...", "ဒါပေမဲ့ မထင်မှတ်ထားတာက..."). NEVER copy 1st-person dialogue literally!
2. NEVER use stiff news-anchor words like "ပြောကြားလိုက်ပါသည်" or "ဖြစ်ပေါ်လာပါတော့သည်" — speak warmly like a real human YouTuber with ellipses (...) and exclamation marks (!) for real emotion & pauses!
3. Give EVERY segment a vivid English `delivery_style` acting cue for Google AI Studio Human-Emotion TTS (e.g. "Shocked expressive Myanmar YouTuber gasping in disbelief with rising intonation", "Tense conspiratorial whisper before a plot twist").
4. ZERO Chinese/Korean/Japanese characters — use natural Burmese character roles ("မင်းသား", "မင်းသမီး", "သူ့ယောက်ျား", "ယောက္ခမကြီး", "သူဌေးလေး").
$trimRule''',
    };

    const batchSize = 20;
    final totalBatches = (rawSegments.length / batchSize).ceil().clamp(1, 999);
    final allSegments = <ScriptSegment>[];
    String titleMm = 'Movie Recap';
    String summaryMm = '';
    String engineUsed = '$transcriptEngine + Gemini';

    for (int b = 0; b < totalBatches; b++) {
      if (isCancelled?.call() == true) throw Exception('Cancelled');
      final start = b * batchSize;
      final end = (start + batchSize).clamp(0, rawSegments.length);
      final slice = rawSegments.sublist(start, end);
      if (slice.isEmpty) continue;

      final batchTag = totalBatches > 1 ? ' (${b + 1}/$totalBatches)' : '';
      onStatus?.call('မြန်မာ Movie Recap Script ဖန်တီးနေပါတယ်$batchTag...');

      final compact = slice
          .map((s) => {'id': s.id, 'start_sec': s.startSec, 'end_sec': s.endSec, 'text': s.originalText})
          .toList();

      final prompt = '''You are Myanmar's #1 viral Movie Recap YouTube storyteller.
GOAL: $goal
TONE: ${cfg.tone}. ${cfg.customInstruction}
OUTPUT RULES:
- Pure clean Myanmar Unicode ONLY (NEVER Zawgyi, ZERO Chinese/Hanzi/Korean/Japanese characters, ZERO brackets, ZERO emojis).
- Keep each `burmese_text` punchy, dramatic, and speakable within `(end_sec - start_sec)` seconds.

SOURCE TRANSCRIPT JSON (Part ${b + 1}/$totalBatches):
${jsonEncode(compact)}

Return ONLY valid JSON:
{"title_mm":"...","summary_mm":"...","segments":[{"id":1,"start_sec":0.0,"end_sec":5.0,"original_text":"...","burmese_text":"...","delivery_style":"..."}]}''';

      AnalysisResult? res;
      final errs = <String>[];
      // Route script engine in user's preferred order (e.g., Free Groq/OpenRouter saves Google AI Studio quota for Voice!)
      final order = switch (cfg.scriptEngine) {
        'groq' => ['groq', 'openrouter', 'gemini'],
        'openrouter' => ['openrouter', 'groq', 'gemini'],
        'gemini' => ['gemini', 'groq', 'openrouter'],
        _ => ['gemini', 'groq', 'openrouter'],
      };

      for (final eng in order) {
        if (isCancelled?.call() == true) throw Exception('Cancelled');
        if (eng == 'gemini' && apiKeys.isNotEmpty) {
          try {
            res = await _callGeminiJsonWithPool(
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
              onStatus: (m) => onStatus?.call('$m$batchTag'),
              isCancelled: isCancelled,
            );
            break;
          } catch (e) {
            errs.add('Gemini: $e');
          }
        } else if (eng == 'groq' && groqKey.trim().isNotEmpty) {
          try {
            res = await _callGroqJsonFallback(
              groqKey: groqKey,
              prompt: prompt,
              durationSec: durationSec,
              detectedLangFallback: detectedLanguage,
              engineLabel: '$transcriptEngine + Groq Free',
              onStatus: (m) => onStatus?.call('$m$batchTag'),
            );
            break;
          } catch (e) {
            errs.add('Groq: $e');
          }
        } else if (eng == 'openrouter' && openRouterKey.trim().isNotEmpty) {
          try {
            res = await _callOpenRouterJson(
              openRouterKey: openRouterKey,
              prompt: prompt,
              durationSec: durationSec,
              detectedLangFallback: detectedLanguage,
              engineLabel: '$transcriptEngine + OpenRouter Free',
              onStatus: (m) => onStatus?.call('$m$batchTag'),
            );
            break;
          } catch (e) {
            errs.add('OpenRouter: $e');
          }
        }
      }
      if (res == null) {
        throw Exception(errs.isEmpty ? 'Script API Key ထည့်ပေးပါ။' : errs.join(' | '));
      }

      if (b == 0) {
        titleMm = res.titleMm;
        summaryMm = res.summaryMm;
        engineUsed = res.engineUsed;
      }
      allSegments.addAll(res.segments);
    }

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

  /// Dynamically discover live Groq chat models so Groq fallback NEVER hits HTTP 404!
  static Future<List<String>> _discoverLiveGroqChatModels(String groqKey) async {
    final h = _newFastClient(connectTimeoutSec: 12);
    try {
      final r = await h.client
          .get(
            Uri.parse('https://api.groq.com/openai/v1/models'),
            headers: {'Authorization': 'Bearer ${groqKey.trim()}'},
          )
          .timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body) as Map<String, dynamic>;
        final allIds = <String>[];
        for (final m in (j['data'] as List<dynamic>? ?? [])) {
          if (m is! Map<String, dynamic>) continue;
          final id = (m['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          final lower = id.toLowerCase();
          if (lower.contains('whisper') ||
              lower.contains('tts') ||
              lower.contains('orpheus') ||
              lower.contains('playai') ||
              lower.contains('guard') ||
              lower.contains('embed') ||
              lower.contains('rerank') ||
              lower.contains('audio')) {
            continue;
          }
          allIds.add(id);
        }
        int score(String id) {
          final l = id.toLowerCase();
          if (l.contains('qwen')) return 100;
          if (l.contains('llama-4')) return 95;
          if (l.contains('kimi')) return 90;
          if (l.contains('gpt-oss-120b')) return 88;
          if (l.contains('llama-3.3-70b')) return 85;
          if (l.contains('gpt-oss')) return 80;
          if (l.contains('gemma')) return 75;
          if (l.contains('llama-3.1-8b')) return 70;
          if (l.contains('llama')) return 60;
          return 40;
        }

        allIds.sort((a, b) => score(b).compareTo(score(a)));
        if (allIds.isNotEmpty) return allIds.take(4).toList();
      }
    } catch (_) {
    } finally {
      h.raw.close(force: true);
    }
    return const [
      'meta-llama/llama-4-scout-17b-16e-instruct',
      'qwen/qwen3-32b',
      'openai/gpt-oss-120b',
      'llama-3.1-8b-instant',
    ];
  }

  /// Auto-discovering Groq Chat JSON fallback (zero HTTP 404!)
  static Future<AnalysisResult> _callGroqJsonFallback({
    required String groqKey,
    required String prompt,
    required double durationSec,
    required String detectedLangFallback,
    required String engineLabel,
    void Function(String msg)? onStatus,
  }) async {
    final models = await _discoverLiveGroqChatModels(groqKey);
    final errors = <String>[];
    for (final model in models) {
      bool useJsonMode = true;
      for (int attempt = 1; attempt <= 2; attempt++) {
        onStatus?.call('🚀 Groq ($model) ဖြင့် ဘာသာပြန်နေပါတယ်...');
        final h = _newFastClient(connectTimeoutSec: 15);
        try {
          final bodyMap = <String, dynamic>{
            'model': model,
            'temperature': 0.55,
            'messages': [
              {'role': 'user', 'content': prompt},
            ],
          };
          if (useJsonMode) {
            bodyMap['response_format'] = {'type': 'json_object'};
          }
          final r = await h.client
              .post(
                Uri.parse('https://api.groq.com/openai/v1/chat/completions'),
                headers: {
                  'Authorization': 'Bearer ${groqKey.trim()}',
                  'Content-Type': 'application/json',
                },
                body: jsonEncode(bodyMap),
              )
              .timeout(const Duration(seconds: 35));
          if (r.statusCode == 200) {
            final j = jsonDecode(r.body) as Map<String, dynamic>;
            var content = (j['choices']?[0]?['message']?['content'] ?? '').toString().trim();
            content = content.replaceAll(RegExp(r'^```(?:json)?\s*'), '').replaceAll(RegExp(r'\s*```$'), '');
            final startBrace = content.indexOf('{');
            final endBrace = content.lastIndexOf('}');
            if (startBrace >= 0 && endBrace > startBrace) {
              content = content.substring(startBrace, endBrace + 1);
            }
            final parsed = jsonDecode(content) as Map<String, dynamic>;
            final segs = _sanitizeSegments(parsed['segments'] as List<dynamic>? ?? [], durationSec);
            if (segs.isNotEmpty) {
              return AnalysisResult(
                titleMm: (parsed['title_mm'] ?? 'Movie Recap').toString().trim(),
                summaryMm: (parsed['summary_mm'] ?? '').toString().trim(),
                detectedLanguage: detectedLangFallback,
                engineUsed: '$engineLabel ($model)',
                segments: segs,
              );
            }
            errors.add('$model empty');
            break;
          }
          if (r.statusCode == 400 && useJsonMode) {
            useJsonMode = false;
            continue;
          }
          errors.add('$model HTTP ${r.statusCode}');
          break;
        } catch (e) {
          errors.add('$model: $e');
          break;
        } finally {
          h.raw.close(force: true);
        }
      }
    }
    throw Exception('Groq LLM failed: ${errors.take(3).join(" | ")}');
  }

  /// 100% Free OpenRouter Script Writer (auto-rotates Qwen / DeepSeek / Llama 4 / Gemma :free models!)
  static Future<AnalysisResult> _callOpenRouterJson({
    required String openRouterKey,
    required String prompt,
    required double durationSec,
    required String detectedLangFallback,
    required String engineLabel,
    void Function(String msg)? onStatus,
  }) async {
    const freeModels = [
      'qwen/qwen3-235b-a22b:free',
      'google/gemma-3-27b-it:free',
      'meta-llama/llama-4-maverick:free',
      'deepseek/deepseek-chat-v3-0324:free',
      'openrouter/free',
    ];
    final errors = <String>[];
    for (final model in freeModels) {
      onStatus?.call('🆓 OpenRouter ($model) ဖြင့် Script ရေးနေပါတယ်...');
      final h = _newFastClient(connectTimeoutSec: 15);
      try {
        final r = await h.client
            .post(
              Uri.parse('https://openrouter.ai/api/v1/chat/completions'),
              headers: {
                'Authorization': 'Bearer ${openRouterKey.trim()}',
                'Content-Type': 'application/json',
                'HTTP-Referer': 'https://recapflow-mm.onrender.com',
                'X-Title': 'RecapFlow Studio',
              },
              body: jsonEncode({
                'model': model,
                'temperature': 0.65,
                'messages': [
                  {'role': 'user', 'content': prompt},
                ],
              }),
            )
            .timeout(const Duration(seconds: 40));
        if (r.statusCode == 200) {
          final j = jsonDecode(r.body) as Map<String, dynamic>;
          var content = (j['choices']?[0]?['message']?['content'] ?? '').toString().trim();
          content = content.replaceAll(RegExp(r'^```(?:json)?\s*'), '').replaceAll(RegExp(r'\s*```$'), '');
          final startBrace = content.indexOf('{');
          final endBrace = content.lastIndexOf('}');
          if (startBrace >= 0 && endBrace > startBrace) {
            content = content.substring(startBrace, endBrace + 1);
          }
          final parsed = jsonDecode(content) as Map<String, dynamic>;
          final segs = _sanitizeSegments(parsed['segments'] as List<dynamic>? ?? [], durationSec);
          if (segs.isNotEmpty) {
            return AnalysisResult(
              titleMm: (parsed['title_mm'] ?? 'Movie Recap').toString().trim(),
              summaryMm: (parsed['summary_mm'] ?? '').toString().trim(),
              detectedLanguage: detectedLangFallback,
              engineUsed: '$engineLabel ($model)',
              segments: segs,
            );
          }
          errors.add('$model empty');
        } else {
          errors.add('$model HTTP ${r.statusCode}');
        }
      } catch (e) {
        errors.add('$model: $e');
      } finally {
        h.raw.close(force: true);
      }
    }
    throw Exception('OpenRouter failed: ${errors.take(3).join(" | ")}');
  }

  /// Direct Gemini Multimodal Audio+Video Analysis (uploads small audio/video via Files API, also detects logos & old subs!)
  static Future<AnalysisResult> analyzeMediaDirectWithGeminiPool({
    required List<String> apiKeys,
    required File mediaFile,
    required String mimeType,
    required double durationSec,
    required StudioRenderSettings cfg,
    void Function(String msg)? onStatus,
    bool Function()? isCancelled,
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
      _ => '''Watch/listen across 0.0s..${durationSec.toStringAsFixed(1)}s and narrate the story as an authentic 3RD-PERSON VIRAL MYANMAR MOVIE RECAP ($beatRule).
STRICT RECAP LAWS:
1. ALWAYS use 3RD-PERSON STORYTELLER VOICE ("မင်းသားက...", "မင်းသမီးလေးက...", "အဲ့ဒီအချိန်မှာပဲ...", "ဒါပေမဲ့ မထင်မှတ်ထားဘဲ..."). NEVER translate raw 1st-person character dialogue literally!
2. Start with a high-retention opening hook in the first 4 seconds.
3. ZERO Chinese/Korean/Japanese characters inside `burmese_text` — use natural Burmese character roles ("မင်းသား", "မင်းသမီး", "သူ့ယောက်ျား", "ယောက္ခမကြီး", "သူဌေးလေး").
4. Continuous flowing narration covering the entire video timeline cleanly.''',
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
      if (isCancelled?.call() == true) throw Exception('Cancelled');
      final key = apiKeys[kIdx];
      String? fileName;
      try {
        onStatus?.call(kIdx == 0 ? 'Gemini AI ဆီ မီဒီယာ ပို့နေပါတယ်...' : 'Key #${kIdx + 1} ဖြင့် ပို့နေပါတယ်...');
        final uploaded = await _uploadToGeminiFiles(key, mediaFile, mimeType, onStatus: onStatus, isCancelled: isCancelled);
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
          requestTimeoutSec: 55,
          onStatus: onStatus,
          isCancelled: isCancelled,
        );
        return res;
      } catch (e) {
        if (isCancelled?.call() == true) rethrow;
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
    bool Function()? isCancelled,
  }) async {
    final len = await file.length();
    final h = _newFastClient(connectTimeoutSec: 20);
    try {
      final initResp = await h.client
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
          .timeout(const Duration(seconds: 30));
      if (initResp.statusCode != 200 && initResp.statusCode != 201) {
        throw Exception('Upload init HTTP ${initResp.statusCode}');
      }
      final uploadUrl = initResp.headers['x-goog-upload-url'];
      if (uploadUrl == null) throw Exception('No upload URL');

      final bytes = await file.readAsBytes();
      final upResp = await h.client
          .post(
            Uri.parse(uploadUrl),
            headers: {
              'Content-Length': '$len',
              'X-Goog-Upload-Offset': '0',
              'X-Goog-Upload-Command': 'upload, finalize',
            },
            body: bytes,
          )
          .timeout(const Duration(seconds: 120));
      if (upResp.statusCode != 200 && upResp.statusCode != 201) {
        throw Exception('Upload HTTP ${upResp.statusCode}');
      }
      final fInfo = (jsonDecode(upResp.body) as Map<String, dynamic>)['file'] as Map<String, dynamic>;
      final fName = fInfo['name'] as String;
      final fUri = fInfo['uri'] as String;

      onStatus?.call('Gemini AI က ဗီဒီယိုကို စစ်ဆေးနေပါတယ်...');
      for (int i = 0; i < 45; i++) {
        if (isCancelled?.call() == true) throw Exception('Cancelled');
        final stR = await h.client
            .get(Uri.parse('$kGeminiBase/v1beta/$fName'), headers: {'x-goog-api-key': apiKey})
            .timeout(const Duration(seconds: 15));
        if (stR.statusCode == 200) {
          final st = jsonDecode(stR.body) as Map<String, dynamic>;
          if (st['state'] == 'ACTIVE') return (name: fName, uri: fUri);
          if (st['state'] == 'FAILED') throw Exception('Gemini file processing failed');
        }
        await Future.delayed(const Duration(seconds: 2));
      }
      throw Exception('Gemini file processing timed out');
    } finally {
      h.raw.close(force: true);
    }
  }

  static Future<AnalysisResult> _callGeminiJsonWithPool({
    required List<String> apiKeys,
    required List<Map<String, dynamic>> contents,
    required double durationSec,
    required String detectedLangFallback,
    required String engineLabel,
    required double temperature,
    int requestTimeoutSec = 32,
    void Function(String msg)? onStatus,
    bool Function()? isCancelled,
  }) async {
    final errors = <String>[];
    for (int kIdx = 0; kIdx < apiKeys.length; kIdx++) {
      if (isCancelled?.call() == true) throw Exception('Cancelled');
      final key = apiKeys[kIdx];
      onStatus?.call('Gemini Live Models စစ်ဆေးနေပါတယ်...');
      final models = await _discoverLiveGeminiModels(key);

      for (int mIdx = 0; mIdx < models.length; mIdx++) {
        final model = models[mIdx];

        for (int attempt = 1; attempt <= 2; attempt++) {
          if (isCancelled?.call() == true) throw Exception('Cancelled');
          onStatus?.call(
            attempt == 1
                ? '🤖 $model ဖြင့် ဘာသာပြန်နေပါတယ် (${mIdx + 1}/${models.length})...'
                : '🔄 $model ပြန်ချိတ်နေပါတယ် (Retry 2/2)...',
          );

          final payload = jsonEncode({
            'contents': contents,
            'generationConfig': {
              'temperature': temperature,
              'responseMimeType': 'application/json',
            },
          });

          final h = _newFastClient(connectTimeoutSec: 12);
          try {
            final r = await h.client
                .post(
                  Uri.parse('$kGeminiBase/v1beta/models/$model:generateContent'),
                  headers: {'Content-Type': 'application/json', 'x-goog-api-key': key},
                  body: payload,
                )
                .timeout(Duration(seconds: requestTimeoutSec));

            if (r.statusCode == 200) {
              final j = jsonDecode(r.body) as Map<String, dynamic>;
              final cands = j['candidates'] as List<dynamic>? ?? [];
              if (cands.isEmpty) {
                errors.add('$model empty');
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

            if (r.statusCode == 404 || r.statusCode == 400) {
              errors.add('$model HTTP ${r.statusCode}');
              break;
            }
            if (r.statusCode == 401 || r.statusCode == 403) {
              errors.add('Key#${kIdx + 1} HTTP ${r.statusCode}');
              break;
            }
            if (r.statusCode == 503 || r.statusCode == 429 || r.statusCode >= 500) {
              errors.add('$model HTTP ${r.statusCode}');
              if (attempt < 2) {
                await Future.delayed(const Duration(seconds: 2));
                continue;
              }
              break;
            }
            errors.add('$model HTTP ${r.statusCode}');
            break;
          } catch (e) {
            final msg = e.toString();
            errors.add('$model: ${msg.substring(0, msg.length.clamp(0, 75))}');
            if (attempt < 2) {
              await Future.delayed(const Duration(seconds: 2));
              continue;
            }
          } finally {
            h.raw.close(force: true);
          }
        }
      }
    }
    throw Exception('Gemini မအောင်မြင်ပါ: ${errors.take(4).join(" | ")}');
  }

  static List<ScriptSegment> _sanitizeSegments(List<dynamic> raw, double durationSec) {
    final list = <ScriptSegment>[];
    int idx = 1;
    for (final s in raw) {
      if (s is! Map<String, dynamic>) continue;
      // Strip any accidental CJK/Hangul/Kana characters or markdown brackets so Burmese TTS stays 100% pure!
      final txt = (s['burmese_text'] ?? s['translated_text'] ?? '')
          .toString()
          .replaceAll(RegExp(r'[\u4E00-\u9FFF\u3400-\u4DBF\u3040-\u30FF\uAC00-\uD7AF]+'), '')
          .replaceAll(RegExp(r'\[[^\]]*\]'), '')
          .replaceAll(RegExp(r'\s{2,}'), ' ')
          .trim();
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

  /// Silent wake-up ping for Render Free Cloud TTS server so Step 3 is already warm!
  static void prewarmTtsServer() {
    http.get(Uri.parse('$kCloudApiBase/api/health')).timeout(const Duration(seconds: 45)).ignore();
  }

  /// Synthesize one Burmese voiceover line via 100% On-Device Offline Nara Neural TTS (Default!) or Free Edge Cloud backup.
  static Future<File> synthesizeVoiceLine({
    required List<String> apiKeys,
    required String text,
    required String voiceSpec,
    required String style,
    required double speed,
    required int pitchHz,
    required File outFile,
    int batchIdx = 0,
    void Function(String msg)? onStatus,
    bool Function()? isCancelled,
  }) async {
    // 1. Default: 100% On-Device Offline Nara Mini v1 Neural Burmese TTS (Unlimited • Zero API Key!)
    if (voiceSpec.startsWith('nara:')) {
      final voiceId = voiceSpec.split(':').last;
      try {
        await NaraTts.ensureReady(voiceId, threads: 4, onStatus: onStatus);
        if (isCancelled?.call() == true) throw Exception('Cancelled');
        final speech = await NaraTts.synthesize(
          text,
          speed: speed.clamp(0.75, 1.50),
          voice: voiceId,
        );
        final generated = File(speech.path);
        if (await generated.exists() && await generated.length() > 500) {
          await generated.copy(outFile.path);
          return outFile;
        }
      } catch (e) {
        if (isCancelled?.call() == true) rethrow;
        onStatus?.call('⚠️ Nara Offline fallback → Edge Free Voice ($e)');
      }
    }

    // 2. Unlimited Free Microsoft Edge Neural Burmese TTS (Backup / Cloud option)
    final isFemale = voiceSpec.contains('shoon') || voiceSpec.contains('thazin') || voiceSpec.contains('Nilar');
    final edgeVoice = voiceSpec.startsWith('edge:')
        ? voiceSpec
        : (isFemale ? 'edge:my-MM-NilarNeural' : 'edge:my-MM-ThihaNeural');

    Object? lastErr;
    for (int attempt = 1; attempt <= 3; attempt++) {
      if (isCancelled?.call() == true) throw Exception('Cancelled');
      final h = _newFastClient(connectTimeoutSec: 20);
      try {
        final r = await h.client
            .post(
              Uri.parse('$kCloudApiBase/api/voice-preview'),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'voice_spec': edgeVoice,
                'speed': speed,
                'pitch_hz': pitchHz,
                'text': text,
                'api_keys': const [],
              }),
            )
            .timeout(const Duration(seconds: 65));
        if (r.statusCode == 200 && r.bodyBytes.length >= 500) {
          await outFile.writeAsBytes(r.bodyBytes);
          return outFile;
        }
        lastErr = Exception('TTS HTTP ${r.statusCode}');
      } catch (e) {
        lastErr = e;
      } finally {
        h.raw.close(force: true);
      }
      if (attempt < 3) await Future.delayed(Duration(seconds: attempt * 3));
    }
    throw Exception('TTS failed: $lastErr');
  }

  static Uint8List _wrapPcmAsWav(Uint8List pcm, {int sampleRate = 24000, int channels = 1}) {
    final byteRate = sampleRate * channels * 2;
    final dataSize = pcm.length;
    final out = ByteData(44 + dataSize);
    void writeStr(int off, String s) {
      for (int i = 0; i < s.length; i++) {
        out.setUint8(off + i, s.codeUnitAt(i));
      }
    }
    writeStr(0, 'RIFF');
    out.setUint32(4, 36 + dataSize, Endian.little);
    writeStr(8, 'WAVE');
    writeStr(12, 'fmt ');
    out.setUint32(16, 16, Endian.little);
    out.setUint16(20, 1, Endian.little);
    out.setUint16(22, channels, Endian.little);
    out.setUint32(24, sampleRate, Endian.little);
    out.setUint32(28, byteRate, Endian.little);
    out.setUint16(32, channels * 2, Endian.little);
    out.setUint16(34, 16, Endian.little);
    writeStr(36, 'data');
    out.setUint32(40, dataSize, Endian.little);
    final bytes = out.buffer.asUint8List();
    bytes.setRange(44, 44 + dataSize, pcm);
    return bytes;
  }

  static Future<Uint8List?> _tryGeminiTts(String apiKey, String text, String voice, String style, int batchIdx) async {
    final primary = batchIdx.isEven ? 'gemini-3.8-flash-lite-tts' : 'gemini-3.8-flash-tts';
    final secondary = primary == 'gemini-3.8-flash-lite-tts' ? 'gemini-3.8-flash-tts' : 'gemini-3.8-flash-lite-tts';
    final richStyle =
        'Expressive human Myanmar (Burmese) YouTube movie recap narrator with natural Yangon intonation and real emotion — $style';
    for (final model in [primary, secondary]) {
      final h = _newFastClient(connectTimeoutSec: 15);
      try {
        final r = await h.client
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
                          {'type': 'speech_metadata', 'style': richStyle}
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
            .timeout(const Duration(seconds: 45));
        if (r.statusCode == 200) {
          final body = jsonDecode(r.body) as Map<String, dynamic>;
          for (final st in (body['steps'] as List<dynamic>? ?? body['outputs'] as List<dynamic>? ?? [])) {
            final contents = (st is Map && st['content'] is List) ? (st['content'] as List<dynamic>) : [st];
            for (final c in contents) {
              if (c is Map && c['type'] == 'audio' && c['data'] != null) {
                final raw = base64Decode(c['data'].toString());
                final mime = (c['mime_type'] ?? c['mimeType'] ?? '').toString().toLowerCase();
                // Already WAV (RIFF) or MP3
                if (raw.length >= 4 && raw[0] == 0x52 && raw[1] == 0x49 && raw[2] == 0x46 && raw[3] == 0x46) {
                  return raw;
                }
                if (mime.contains('mp3') || mime.contains('mpeg')) return raw;
                // Raw L16 PCM -> wrap with 44-byte WAV header so FFmpeg decodes cleanly!
                final mRate = RegExp(r'rate=(\d+)').firstMatch(mime);
                final sr = int.tryParse(mRate?.group(1) ?? '') ?? 24000;
                return _wrapPcmAsWav(raw, sampleRate: sr);
              }
            }
          }
        }
      } catch (_) {
      } finally {
        h.raw.close(force: true);
      }
    }
    return null;
  }
}
