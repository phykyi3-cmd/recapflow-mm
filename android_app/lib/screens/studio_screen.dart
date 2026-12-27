/// Interactive Live Studio Screen: Import (YouTube/TikTok/Gallery) -> Drag Blur Box/Logo/Subs -> On-Device Auto Progress!
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_player/video_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../main.dart';
import '../models/studio_models.dart';
import '../services/ai_service.dart';
import '../services/downloader_service.dart';
import '../services/ffmpeg_service.dart';
import '../services/nara_engine.dart';
import '../services/storage_service.dart';

class StudioScreen extends StatefulWidget {
  final VoidCallback onStatusChanged;
  const StudioScreen({super.key, required this.onStatusChanged});

  @override
  State<StudioScreen> createState() => _StudioScreenState();
}

class _StudioScreenState extends State<StudioScreen> {
  final _urlCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _startCtrl = TextEditingController();
  final _endCtrl = TextEditingController();
  final _customInstCtrl = TextEditingController();
  final _previewAudio = AudioPlayer();

  // Phases: 'import' | 'studio' | 'progress'
  String _phase = 'import';
  int _studioTab = 0; // 0:Script, 1:Voice, 2:Ratio, 3:Blur/Sub, 4:Logo
  String _voiceFilter = 'all';

  VideoMeta? _meta;
  VideoPlayerController? _vc;
  final StudioRenderSettings _cfg = StudioRenderSettings();

  bool _importing = false;
  String _importStatus = '';
  String _importErr = '';

  // Progress State
  bool _running = false;
  bool _cancelled = false;
  double _totalPct = 0.0;
  String _activeStep = 'transcribe';
  String _progressMsg = '';
  String _runErr = '';
  final Map<String, String> _stepTimers = {};
  int _liveElapsedSec = 0;
  File? _outMp4;
  File? _outSrt;

  // Nara Offline Voice Pack download state
  Map<String, bool> _naraReady = {};
  String _naraDlVoice = '';
  double _naraDlPct = 0.0;

  @override
  void initState() {
    super.initState();
    _refreshNaraStatus();
  }

  Future<void> _refreshNaraStatus() async {
    try {
      final list = await NaraTts.voices();
      if (!mounted) return;
      setState(() {
        _naraReady = {for (final v in list) v.id: v.ready};
      });
    } catch (_) {}
  }

  Future<void> _downloadNaraVoice(String voiceId, String label) async {
    if (_naraDlVoice.isNotEmpty) return;
    setState(() {
      _naraDlVoice = voiceId;
      _naraDlPct = 0.02;
    });
    final sub = NaraTts.downloadProgress.listen((p) {
      if (p.voice == voiceId && p.total > 0 && mounted) {
        setState(() => _naraDlPct = p.fraction);
      }
    });
    try {
      await NaraTts.download(voiceId);
      await _refreshNaraStatus();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('✅ $label (Nara Offline) ဒေါင်းပြီးပါပြီ!')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('❌ Nara Download Error: $e')),
        );
      }
    } finally {
      await sub.cancel();
      if (mounted) {
        setState(() {
          _naraDlVoice = '';
          _naraDlPct = 0.0;
        });
      }
    }
  }

  @override
  void dispose() {
    _vc?.dispose();
    _previewAudio.dispose();
    super.dispose();
  }

  Future<void> _importFromGallery() async {
    final picked = await FilePicker.pickFile(type: FileType.video);
    if (picked == null || picked.path == null) return;
    await _finalizeImport(File(picked.path!), picked.name);
  }

  Future<void> _importFromLink() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      setState(() => _importErr = 'YouTube, TikTok သို့မဟုတ် MP4 Link ထည့်ပေးပါ။');
      return;
    }
    setState(() {
      _importing = true;
      _importErr = '';
      _importStatus = 'ဖုန်း IP ဖြင့် ဒေါင်းလုဒ်ဆွဲနေပါတယ်...';
    });
    try {
      final tmp = await getTemporaryDirectory();
      final dir = Directory('${tmp.path}/rf_imp_${DateTime.now().millisecondsSinceEpoch}');
      final res = await DownloaderService.downloadLink(
        url: url,
        outDir: dir,
        onProgress: (_, msg) => mounted ? setState(() => _importStatus = msg) : null,
      );
      await _finalizeImport(res.file, _nameCtrl.text.trim().isNotEmpty ? _nameCtrl.text.trim() : res.title);
    } catch (e) {
      setState(() => _importErr = e.toString());
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _finalizeImport(File videoFile, String title) async {
    setState(() {
      _importing = true;
      _importErr = '';
      _importStatus = 'ဗီဒီယို စစ်ဆေးနေပါတယ်...';
    });
    try {
      final s0 = double.tryParse(_startCtrl.text.trim());
      final s1 = double.tryParse(_endCtrl.text.trim());
      File useFile = videoFile;
      if (s0 != null || s1 != null) {
        setState(() => _importStatus = 'အချိန်ပိုင်း ဖြတ်ထုတ်နေပါတယ်...');
        final tmp = await getTemporaryDirectory();
        useFile = await FfmpegService.trimVideo(videoFile, File('${tmp.path}/rf_trim_${DateTime.now().millisecondsSinceEpoch}.mp4'), s0, s1);
      }
      final meta = await FfmpegService.probeVideo(useFile, titleOverride: _nameCtrl.text.trim().isNotEmpty ? _nameCtrl.text.trim() : title);
      await _vc?.dispose();
      final vc = VideoPlayerController.file(File(meta.path));
      await vc.initialize();
      vc.addListener(() {
        if (mounted) setState(() {});
      });
      setState(() {
        _meta = meta;
        _vc = vc;
        _phase = 'studio';
      });
    } catch (e) {
      setState(() => _importErr = 'Import Error: $e');
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _previewVoice(VoiceItem v) async {
    try {
      if (mounted && v.id.startsWith('nara:')) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('🎙 ${v.name} (Nara Offline) ဖွင့်နေပါတယ် — ပထမဆုံးအကြိမ်ဆို ခဏဒေါင်းပါမယ်...'), duration: const Duration(seconds: 3)),
        );
      }
      final tmp = await getTemporaryDirectory();
      final ext = v.id.startsWith('nara:') ? 'wav' : 'mp3';
      final f = await AiService.synthesizeVoiceLine(
        apiKeys: const [],
        text: 'မင်္ဂလာပါ၊ ဒီဇာတ်ကားထဲမှာ ထူးဆန်းတဲ့ လျှို့ဝှက်ချက်ကြီး ရှိနေပါတယ်။',
        voiceSpec: v.id,
        style: 'Engaging Myanmar movie recap',
        speed: _cfg.voiceSpeed,
        pitchHz: _cfg.voicePitchHz,
        outFile: File('${tmp.path}/vp_${v.id.hashCode}.$ext'),
      );
      await _previewAudio.setFilePath(f.path);
      await _previewAudio.play();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Preview Error: $e')));
    }
  }

  Future<void> _startOnDevicePipeline() async {
    final meta = _meta;
    if (meta == null) return;
    final geminiKeys = (await StorageService.loadGeminiKeys()).map((e) => e.key).toList();
    final voiceTtsKey = await StorageService.loadVoiceTtsKey();
    final openRouterKey = await StorageService.loadOpenRouterKey();
    final aaiKey = await StorageService.loadAaiKey();
    final groqKey = await StorageService.loadGroqKey();

    // Dedicated Google AI Studio Voice Key runs first, then rotates through Gemini Pool!
    final voiceKeys = <String>[
      if (voiceTtsKey.isNotEmpty) voiceTtsKey,
      ...geminiKeys.where((k) => k != voiceTtsKey),
    ];

    if (geminiKeys.isEmpty && groqKey.isEmpty && openRouterKey.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Keys Tab မှာ Gemini, Groq သို့မဟုတ် OpenRouter Key အနည်းဆုံး ၁ ခု အရင်ထည့်ပေးပါ။')),
        );
      }
      return;
    }

    _vc?.pause();
    _cfg.customInstruction = _customInstCtrl.text.trim();
    setState(() {
      _phase = 'progress';
      _running = true;
      _cancelled = false;
      _totalPct = 0.05;
      _activeStep = 'transcribe';
      _progressMsg = 'စတင်နေပါပြီ...';
      _runErr = '';
      _liveElapsedSec = 0;
      _stepTimers.clear();
      _outMp4 = null;
      _outSrt = null;
    });

    WakelockPlus.enable().ignore();
    AiService.prewarmTtsServer();

    final totalSw = Stopwatch()..start();
    final tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _running) {
        setState(() => _liveElapsedSec = totalSw.elapsed.inSeconds);
      }
    });
    final tmp = await getTemporaryDirectory();
    final workDir = Directory('${tmp.path}/rf_job_${DateTime.now().millisecondsSinceEpoch}');
    await workDir.create(recursive: true);

    try {
      // 🚀 TURBO 3-STAGE OVERLAPPED PARALLEL STREAMING PIPELINE for 10+ minute videos (e.g. 60 min → 6 × 10-min chunks!)
      if (_cfg.turboChunkPipeline && meta.durationSec > 600) {
        await _runTurboParallelPipeline(
          meta: meta,
          workDir: workDir,
          geminiKeys: geminiKeys,
          voiceKeys: voiceKeys,
          groqKey: groqKey,
          openRouterKey: openRouterKey,
          aaiKey: aaiKey,
          totalSw: totalSw,
        );
        return;
      }

      // Standard Single-Pass Pipeline (videos <= 10 min)
      final t1 = Stopwatch()..start();
      AnalysisResult analysis;
      final useGroq = groqKey.isNotEmpty && (_cfg.transcribeEngine == 'auto' || _cfg.transcribeEngine == 'groq');
      final useAai = !useGroq && aaiKey.isNotEmpty && (_cfg.transcribeEngine == 'auto' || _cfg.transcribeEngine == 'assemblyai');

      if ((useGroq || useAai) && meta.hasAudio) {
        setState(() {
          _progressMsg = 'ဖုန်းထဲမှာ အသံဖိုင် ခွဲထုတ်နေပါတယ်...';
          _totalPct = 0.12;
        });
        final mp3 = await FfmpegService.extractSpeechMp3(File(meta.path), File('${workDir.path}/speech.mp3'));
        final tr = useGroq
            ? await AiService.transcribeGroq(
                groqKey: groqKey,
                audioMp3: mp3,
                onStatus: (m) => mounted ? setState(() => _progressMsg = m) : null,
                isCancelled: () => _cancelled,
              )
            : await AiService.transcribeAssemblyAi(
                aaiKey: aaiKey,
                audioMp3: mp3,
                onStatus: (m) => mounted ? setState(() => _progressMsg = m) : null,
                isCancelled: () => _cancelled,
              );

        _stepTimers['transcribe'] = '${t1.elapsed.inSeconds}s';
        if (_cancelled) throw Exception('Cancelled');

        final t2 = Stopwatch()..start();
        setState(() {
          _activeStep = 'translate';
          _totalPct = 0.35;
          _progressMsg = 'မြန်မာ Movie Recap Script ဖန်တီးနေပါတယ်...';
        });
        analysis = await AiService.translateTranscriptWithGeminiPool(
          apiKeys: geminiKeys,
          rawSegments: tr.segments,
          durationSec: meta.durationSec,
          detectedLanguage: tr.language,
          cfg: _cfg,
          transcriptEngine: useGroq ? 'Groq' : 'AssemblyAI',
          groqKey: groqKey,
          openRouterKey: openRouterKey,
          onStatus: (m) => mounted ? setState(() => _progressMsg = m) : null,
          isCancelled: () => _cancelled,
        );
        _stepTimers['translate'] = '${t2.elapsed.inSeconds}s';
      } else {
        setState(() {
          _progressMsg = 'Gemini AI ဆီ ပို့ဖို့ ပြင်ဆင်နေပါတယ်...';
          _totalPct = 0.15;
        });
        final proxy = await FfmpegService.makeLowResGeminiProxy(File(meta.path), File('${workDir.path}/proxy.mp4'), meta.durationSec);
        analysis = await AiService.analyzeMediaDirectWithGeminiPool(
          apiKeys: geminiKeys,
          mediaFile: proxy,
          mimeType: 'video/mp4',
          durationSec: meta.durationSec,
          cfg: _cfg,
          onStatus: (m) {
            if (!mounted) return;
            setState(() {
              _progressMsg = m;
              if (m.contains('Script') || m.contains('ဘာသာပြန်') || m.contains('🤖')) {
                _activeStep = 'translate';
                _totalPct = 0.38;
              }
            });
          },
          isCancelled: () => _cancelled,
        );
        _stepTimers['transcribe'] = '${(t1.elapsed.inSeconds * 0.45).round()}s';
        _stepTimers['translate'] = '${(t1.elapsed.inSeconds * 0.55).round()}s';
      }

      if (_cancelled) throw Exception('Cancelled');

      // Optional Smart Recap Trim (cut boring dead filler scenes in Retell mode!)
      VideoMeta renderMeta = meta;
      List<ScriptSegment> workingSegs = analysis.segments;
      if (_cfg.smartRecapTrim && _cfg.studioMode == 'retell') {
        setState(() => _progressMsg = '✂️ Smart Recap Trim: မလိုအပ်တဲ့အပိုင်းတွေ ဖြတ်ထုတ်နေပါတယ်...');
        final trimmed = await FfmpegService.trimToRecapHighlights(
          meta: meta,
          segments: workingSegs,
          workDir: workDir,
        );
        renderMeta = trimmed.meta;
        workingSegs = trimmed.remappedSegments;
      }

      // STEP 3: Google AI Studio Human-Emotion Voice Over
      File? voiceMaster;
      List<ScriptSegment> finalSegs = workingSegs;
      double totalDur = renderMeta.durationSec;

      if (_cfg.studioMode != 'subtitle') {
        final t3 = Stopwatch()..start();
        setState(() {
          _activeStep = 'voiceover';
          _totalPct = 0.48;
          _progressMsg = '🎙 Nara Offline Burmese AI အသံ ပြင်ဆင်နေပါတယ် (0/${workingSegs.length})...';
        });
        final voiceParts = <({ScriptSegment segment, File audioFile})>[];
        for (int i = 0; i < workingSegs.length; i++) {
          if (_cancelled) throw Exception('Cancelled');
          final seg = workingSegs[i];
          setState(() {
            _totalPct = 0.48 + ((i / workingSegs.length) * 0.24);
            _progressMsg = '🎙 Nara Offline အသံ ထုတ်နေပါတယ် (${i + 1}/${workingSegs.length})...';
          });
          final af = await AiService.synthesizeVoiceLine(
            apiKeys: voiceKeys,
            text: seg.burmeseText,
            voiceSpec: _cfg.voiceSpec,
            style: seg.deliveryStyle,
            speed: _cfg.voiceSpeed,
            pitchHz: _cfg.voicePitchHz,
            outFile: File('${workDir.path}/vo_$i.wav'),
            batchIdx: i,
            onStatus: (m) => mounted ? setState(() => _progressMsg = m) : null,
            isCancelled: () => _cancelled,
          );
          voiceParts.add((segment: seg, audioFile: af));
        }

        setState(() => _progressMsg = 'Studio Broadcast EQ နဲ့ အသံဖိုင်များ ပေါင်းစည်းနေပါတယ်...');
        final assembled = await FfmpegService.assembleVoiceTrack(
          parts: voiceParts,
          videoDuration: renderMeta.durationSec,
          workDir: workDir,
          pauseBetweenLines: _cfg.pauseBetweenLines,
        );
        voiceMaster = assembled.masterWav;
        finalSegs = assembled.syncedSegments;
        totalDur = assembled.totalDuration;
        _stepTimers['voiceover'] = '${t3.elapsed.inSeconds}s';
      } else {
        _stepTimers['voiceover'] = 'Skipped (Original Audio)';
      }

      if (_cancelled) throw Exception('Cancelled');

      // STEP 4: 100% On-Device Phone FFmpeg Render!
      final t4 = Stopwatch()..start();
      setState(() {
        _activeStep = 'render';
        _totalPct = 0.74;
        _progressMsg = 'ဖုန်း CPU ဖြင့် FFmpeg Render စတင်နေပါတယ်...';
      });
      final rendered = await FfmpegService.renderOnDevice(
        meta: renderMeta,
        segments: finalSegs,
        cfg: _cfg,
        workDir: workDir,
        projectName: meta.title,
        voiceMasterWav: voiceMaster,
        totalDurationOverride: totalDur,
        detectedLogos: analysis.detectedLogos,
        subBand: analysis.subBand,
        onProgress: (frac, msg) {
          if (!mounted) return;
          setState(() {
            _totalPct = 0.74 + frac * 0.25;
            _progressMsg = msg;
          });
        },
      );
      _stepTimers['render'] = '${t4.elapsed.inSeconds}s';
      _stepTimers['total'] = '${totalSw.elapsed.inSeconds}s';

      if (!mounted) return;
      setState(() {
        _running = false;
        _activeStep = 'done';
        _totalPct = 1.0;
        _progressMsg = '✅ ဗီဒီယို ထုတ်ပြီးပါပြီ (Download/RecapFlow ထဲ သိမ်းပြီး)';
        _outMp4 = rendered.outMp4;
        _outSrt = rendered.outSrt;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _running = false;
        _runErr = _cancelled ? 'လုပ်ငန်းကို ရပ်တန့်လိုက်ပါပြီ။' : e.toString();
      });
    } finally {
      tickTimer.cancel();
      WakelockPlus.disable().ignore();
    }
  }

  /// 🚀 TRUE 3-STAGE OVERLAPPED PARALLEL STREAMING PIPELINE (e.g. 60-min video → 6 × 10-min chunks!)
  /// Script(Chunk N+1) + Human Voice(Chunk N) + FFmpeg Render(Chunk N-1) run SIMULTANEOUSLY!
  Future<void> _runTurboParallelPipeline({
    required VideoMeta meta,
    required Directory workDir,
    required List<String> geminiKeys,
    required List<String> voiceKeys,
    required String groqKey,
    required String openRouterKey,
    required String aaiKey,
    required Stopwatch totalSw,
  }) async {
    setState(() {
      _activeStep = 'transcribe';
      _totalPct = 0.08;
      _progressMsg = '⚡ Turbo Pipeline: ၁၀ မိနစ်စီ အပိုင်းခွဲနေပါတယ်...';
    });
    final chunks = await FfmpegService.splitVideoIntoChunks(
      src: File(meta.path),
      totalDuration: meta.durationSec,
      workDir: workDir,
      chunkSec: 600.0,
    );
    if (chunks.isEmpty) throw Exception('ဗီဒီယို အပိုင်းခွဲရာတွင် မအောင်မြင်ပါ။');

    final totalN = chunks.length;
    int scriptDone = 0, voiceDone = 0, renderDone = 0;
    final renderedFiles = List<File?>.filled(totalN, null);
    final allSrtParts = List<String>.filled(totalN, '');
    Object? pipelineErr;

    void refreshBanner([String? detail]) {
      if (!mounted) return;
      final progress = ((scriptDone + voiceDone + renderDone) / (totalN * 3.0)).clamp(0.08, 0.96);
      setState(() {
        _totalPct = progress;
        _activeStep = renderDone > 0
            ? 'render'
            : (voiceDone > 0 ? 'voiceover' : (scriptDone > 0 ? 'translate' : 'transcribe'));
        _progressMsg =
            '⚡ Parallel ($totalN ပိုင်း) • Script $scriptDone/$totalN | Voice $voiceDone/$totalN | Render $renderDone/$totalN'
            '${detail != null ? '\n$detail' : ''}';
      });
    }

    Future<void> voiceQueue = Future.value();
    Future<void> renderQueue = Future.value();

    final useGroq = groqKey.isNotEmpty && (_cfg.transcribeEngine == 'auto' || _cfg.transcribeEngine == 'groq');
    final useAai = !useGroq && aaiKey.isNotEmpty && (_cfg.transcribeEngine == 'auto' || _cfg.transcribeEngine == 'assemblyai');

    for (final ch in chunks) {
      if (_cancelled || pipelineErr != null) break;
      final cDir = Directory('${workDir.path}/c_${ch.index}');
      await cDir.create(recursive: true);

      // STAGE 1: Transcribe + Script (runs ahead while previous chunk's Voice & Render run in parallel!)
      refreshBanner('📝 Chunk ${ch.index + 1}/$totalN Script ဖန်တီးနေပါတယ်...');
      AnalysisResult analysis;
      if ((useGroq || useAai) && ch.meta.hasAudio) {
        final mp3 = await FfmpegService.extractSpeechMp3(ch.file, File('${cDir.path}/speech.mp3'));
        final tr = useGroq
            ? await AiService.transcribeGroq(groqKey: groqKey, audioMp3: mp3, isCancelled: () => _cancelled)
            : await AiService.transcribeAssemblyAi(aaiKey: aaiKey, audioMp3: mp3, isCancelled: () => _cancelled);
        analysis = await AiService.translateTranscriptWithGeminiPool(
          apiKeys: geminiKeys,
          rawSegments: tr.segments,
          durationSec: ch.meta.durationSec,
          detectedLanguage: tr.language,
          cfg: _cfg,
          transcriptEngine: useGroq ? 'Groq' : 'AssemblyAI',
          groqKey: groqKey,
          openRouterKey: openRouterKey,
          isCancelled: () => _cancelled,
        );
      } else {
        final proxy = await FfmpegService.makeLowResGeminiProxy(ch.file, File('${cDir.path}/proxy.mp4'), ch.meta.durationSec);
        analysis = await AiService.analyzeMediaDirectWithGeminiPool(
          apiKeys: geminiKeys,
          mediaFile: proxy,
          mimeType: 'video/mp4',
          durationSec: ch.meta.durationSec,
          cfg: _cfg,
          isCancelled: () => _cancelled,
        );
      }

      scriptDone++;
      _stepTimers['transcribe'] = 'Parallel ($totalN×10m)';
      _stepTimers['translate'] = '$scriptDone/$totalN Done';
      refreshBanner('✅ Chunk ${ch.index + 1}/$totalN Script ပြီး — Voice စတင်နေပါပြီ');

      // STAGE 2 (OVERLAPPED!): Hand Chunk N immediately to Google AI Studio Voice Queue while loop continues to Chunk N+1 Script!
      final chunkAnalysis = analysis;
      voiceQueue = voiceQueue.then((_) async {
        if (_cancelled || pipelineErr != null) return;
        try {
          VideoMeta cMeta = ch.meta;
          List<ScriptSegment> cSegs = chunkAnalysis.segments;
          if (_cfg.smartRecapTrim && _cfg.studioMode == 'retell') {
            final trm = await FfmpegService.trimToRecapHighlights(meta: cMeta, segments: cSegs, workDir: cDir);
            cMeta = trm.meta;
            cSegs = trm.remappedSegments;
          }

          File? cVoiceMaster;
          List<ScriptSegment> finalSegs = cSegs;
          double cTotalDur = cMeta.durationSec;

          if (_cfg.studioMode != 'subtitle' && cSegs.isNotEmpty) {
            final parts = <({ScriptSegment segment, File audioFile})>[];
            for (int i = 0; i < cSegs.length; i++) {
              if (_cancelled) throw Exception('Cancelled');
              final af = await AiService.synthesizeVoiceLine(
                apiKeys: voiceKeys,
                text: cSegs[i].burmeseText,
                voiceSpec: _cfg.voiceSpec,
                style: cSegs[i].deliveryStyle,
                speed: _cfg.voiceSpeed,
                pitchHz: _cfg.voicePitchHz,
                outFile: File('${cDir.path}/vo_$i.wav'),
                batchIdx: ch.index * 50 + i,
                onStatus: (m) => refreshBanner(m),
                isCancelled: () => _cancelled,
              );
              parts.add((segment: cSegs[i], audioFile: af));
            }
            final asm = await FfmpegService.assembleVoiceTrack(
              parts: parts,
              videoDuration: cMeta.durationSec,
              workDir: cDir,
              pauseBetweenLines: _cfg.pauseBetweenLines,
            );
            cVoiceMaster = asm.masterWav;
            finalSegs = asm.syncedSegments;
            cTotalDur = asm.totalDuration;
          }
          voiceDone++;
          _stepTimers['voiceover'] = '$voiceDone/$totalN Done';
          refreshBanner('🎙 Chunk ${ch.index + 1}/$totalN Voice ပြီး — Render စတင်နေပါပြီ');

          // STAGE 3 (OVERLAPPED!): Hand finished Chunk N Voice immediately to FFmpeg Render Queue!
          final rMeta = cMeta;
          final rSegs = finalSegs;
          final rVoice = cVoiceMaster;
          final rDur = cTotalDur;
          renderQueue = renderQueue.then((_) async {
            if (_cancelled || pipelineErr != null) return;
            try {
              final outChunk = File('${cDir.path}/rendered_${ch.index}.mp4');
              final res = await FfmpegService.renderOnDevice(
                meta: rMeta,
                segments: rSegs,
                cfg: _cfg,
                workDir: cDir,
                projectName: 'chunk_${ch.index}',
                voiceMasterWav: rVoice,
                totalDurationOverride: rDur,
                detectedLogos: chunkAnalysis.detectedLogos,
                subBand: chunkAnalysis.subBand,
                outputMp4Override: outChunk,
              );
              renderedFiles[ch.index] = res.outMp4;
              if (await res.outSrt.exists()) allSrtParts[ch.index] = await res.outSrt.readAsString();
              renderDone++;
              _stepTimers['render'] = '$renderDone/$totalN Done';
              refreshBanner('🎬 Chunk ${ch.index + 1}/$totalN Render ပြီးပါပြီ!');
            } catch (e) {
              pipelineErr ??= e;
            }
          });
        } catch (e) {
          pipelineErr ??= e;
        }
      });
    }

    // Wait for all overlapped Voice & Render queues to finish!
    await voiceQueue;
    await renderQueue;
    if (_cancelled) throw Exception('Cancelled');
    if (pipelineErr != null) throw Exception(pipelineErr.toString());

    final readyMp4s = renderedFiles.whereType<File>().toList();
    if (readyMp4s.isEmpty) throw Exception('Rendered chunks မတွေ့ပါ။');

    refreshBanner('🔗 အပိုင်း $totalN ခုလုံးကို Lossless ပေါင်းစည်းနေပါတယ် (၂ စက္ကန့်)...');
    final finalMp4 = await FfmpegService.concatRenderedChunks(
      chunkMp4s: readyMp4s,
      workDir: workDir,
      projectName: meta.title,
    );
    final outSrt = File(finalMp4.path.replaceAll(RegExp(r'\.mp4$'), '.srt'));
    await outSrt.writeAsString(allSrtParts.where((s) => s.trim().isNotEmpty).join('\n'));

    _stepTimers['total'] = '${totalSw.elapsed.inSeconds}s';
    if (!mounted) return;
    setState(() {
      _running = false;
      _activeStep = 'done';
      _totalPct = 1.0;
      _progressMsg = '✅ Turbo Parallel ($totalN ပိုင်း) ပြီးစီးပြီး Download/RecapFlow ထဲ သိမ်းပြီးပါပြီ!';
      _outMp4 = finalMp4;
      _outSrt = outSrt;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_phase == 'studio' && _meta != null) return _buildStudioView();
    if (_phase == 'progress') return _buildProgressView();
    return _buildImportView();
  }

  Widget _buildImportView() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('🎬 Step 1 • Import Video', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('YouTube, TikTok Link (ဖုန်း IP တိုက်ရိုက်) သို့မဟုတ် ဖုန်း Gallery မှ ဗီဒီယို ရွေးပါ', style: TextStyle(fontSize: 12, color: AppColors.muted)),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            children: [
              TextField(controller: _urlCtrl, decoration: const InputDecoration(labelText: 'YouTube / TikTok / MP4 Link')),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _startCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Start sec (Opt)'))),
                  const SizedBox(width: 8),
                  Expanded(child: TextField(controller: _endCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'End sec (Opt)'))),
                ],
              ),
              const SizedBox(height: 10),
              TextField(controller: _nameCtrl, decoration: const InputDecoration(labelText: 'Project Name (Optional)')),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _importing ? null : _importFromLink,
                  style: FilledButton.styleFrom(backgroundColor: AppColors.cyan, foregroundColor: const Color(0xFF03151D), padding: const EdgeInsets.symmetric(vertical: 14)),
                  icon: const Icon(Icons.link),
                  label: Text(_importing ? _importStatus : '📥 Import From Link', style: const TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _importing ? null : _importFromGallery,
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                  icon: const Icon(Icons.video_library_outlined),
                  label: const Text('📱 ဖုန်း Gallery ထဲမှ ဗီဒီယို ရွေးမယ်'),
                ),
              ),
              if (_importErr.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(_importErr, style: const TextStyle(color: AppColors.danger, fontSize: 12)),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStudioView() {
    final vc = _vc;
    final dur = vc?.value.duration.inMilliseconds.toDouble() ?? 1000.0;
    final pos = vc?.value.position.inMilliseconds.toDouble() ?? 0.0;

    return Column(
      children: [
        // Top Interactive Live Video Stage
        Container(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.cyan.withValues(alpha: 0.25))),
          child: Column(
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  final srcW = (_meta?.width ?? 1280).toDouble();
                  final srcH = (_meta?.height ?? 720).toDouble();
                  final srcAr = (vc != null && vc.value.isInitialized && vc.value.aspectRatio > 0)
                      ? vc.value.aspectRatio
                      : (srcW / (srcH > 0 ? srcH : 1));
                  final targetAr = switch (_cfg.aspectRatio) {
                    'tiktok_9_16' => 9.0 / 16.0,
                    'youtube_16_9' => 16.0 / 9.0,
                    'square_1_1' => 1.0,
                    'portrait_4_5' => 4.0 / 5.0,
                    'portrait_3_4' => 3.0 / 4.0,
                    _ => srcAr.clamp(0.45, 2.35),
                  };
                  final maxW = constraints.maxWidth;
                  final maxH = targetAr < 0.9 ? 250.0 : 210.0;
                  double stageW = maxW;
                  double stageH = stageW / targetAr;
                  if (stageH > maxH) {
                    stageH = maxH;
                    stageW = stageH * targetAr;
                  }
                  final useFill = _cfg.aspectRatio != 'original' && _cfg.ratioFitMode == 'fill';
                  final vW = (vc != null && vc.value.size.width > 0) ? vc.value.size.width : srcW;
                  final vH = (vc != null && vc.value.size.height > 0) ? vc.value.size.height : srcH;

                  return Center(
                    child: Container(
                      width: stageW,
                      height: stageH,
                      decoration: BoxDecoration(
                        color: const Color(0xFF0A101D),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppColors.cyan.withValues(alpha: 0.45), width: 1.2),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (vc != null && vc.value.isInitialized)
                              Transform(
                                alignment: Alignment.center,
                                transform: Matrix4.diagonal3Values(
                                  _cfg.mirrorVideo ? -_cfg.videoZoom : _cfg.videoZoom,
                                  _cfg.videoZoom,
                                  1,
                                ),
                                child: FittedBox(
                                  fit: useFill ? BoxFit.cover : BoxFit.contain,
                                  child: SizedBox(width: vW, height: vH, child: VideoPlayer(vc)),
                                ),
                              ),
                            // Live Ratio Badge
                            Positioned(
                              top: 6,
                              left: 6,
                              child: IgnorePointer(
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withValues(alpha: 0.65),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    '${_ratioShortLabel(_cfg.aspectRatio)}${_cfg.aspectRatio == 'original' ? '' : (useFill ? ' • Full Fill' : ' • Blur BG')}',
                                    style: const TextStyle(fontSize: 9.5, color: AppColors.cyan, fontWeight: FontWeight.w700),
                                  ),
                                ),
                              ),
                            ),
                            // Touch-Draggable Blur Box!
                            if (_cfg.manualBlur)
                              Positioned(
                                left: stageW * (_cfg.blurXPct / 100),
                                top: stageH * (_cfg.blurYPct / 100),
                                width: stageW * (_cfg.blurWPct / 100),
                                height: stageH * (_cfg.blurHPct / 100),
                                child: GestureDetector(
                                  onPanUpdate: (d) => setState(() {
                                    _cfg.blurXPct = (_cfg.blurXPct + (d.delta.dx / stageW) * 100).clamp(0, 100 - _cfg.blurWPct);
                                    _cfg.blurYPct = (_cfg.blurYPct + (d.delta.dy / stageH) * 100).clamp(0, 100 - _cfg.blurHPct);
                                  }),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(6),
                                    child: BackdropFilter(
                                      filter: ui.ImageFilter.blur(sigmaX: _cfg.blurStrength * 0.4, sigmaY: _cfg.blurStrength * 0.4),
                                      child: Container(
                                        decoration: BoxDecoration(
                                          color: Colors.black.withValues(alpha: 0.18),
                                          border: Border.all(color: AppColors.cyan, width: 1.8),
                                          borderRadius: BorderRadius.circular(6),
                                        ),
                                        alignment: Alignment.center,
                                        child: const Text('🌫️ Drag Blur Box', style: TextStyle(fontSize: 10, color: AppColors.cyan, fontWeight: FontWeight.w700)),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            // Live Burmese Subtitle Preview
                            if (_cfg.subtitlesEnabled)
                              Positioned(
                                left: 8,
                                right: 8,
                                top: (stageH * (_cfg.subYPct / 100) - 16).clamp(4, stageH - 28),
                                child: IgnorePointer(
                                  child: Center(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: _cfg.subtitleBlackBox ? BoxDecoration(color: Colors.black.withValues(alpha: 0.72), borderRadius: BorderRadius.circular(6)) : null,
                                      child: Text(
                                        'မြန်မာစာတန်း နမူနာ — ဒီနေရာမှာ ပေါ်ပါမယ်',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 12.0 * (_cfg.subSizePct / 100),
                                          fontWeight: FontWeight.w800,
                                          color: Color(int.parse('0xFF${_cfg.subColorHex.replaceAll("#", "")}')),
                                          shadows: const [Shadow(blurRadius: 4, color: Colors.black)],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            // Touch-Draggable Custom Logo!
                            if (_cfg.customLogoEnabled && _cfg.customLogoPath != null)
                              Positioned(
                                left: stageW * (_cfg.logoXPct / 100),
                                top: stageH * (_cfg.logoYPct / 100),
                                width: stageW * (_cfg.logoSize == 'small' ? 0.14 : _cfg.logoSize == 'large' ? 0.26 : 0.19),
                                child: GestureDetector(
                                  onPanUpdate: (d) => setState(() {
                                    _cfg.logoXPct = (_cfg.logoXPct + (d.delta.dx / stageW) * 100).clamp(0, 86);
                                    _cfg.logoYPct = (_cfg.logoYPct + (d.delta.dy / stageH) * 100).clamp(0, 84);
                                  }),
                                  child: Opacity(opacity: _cfg.logoOpacity, child: Image.file(File(_cfg.customLogoPath!), fit: BoxFit.contain)),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
              Row(
                children: [
                  IconButton(
                    icon: Icon(vc?.value.isPlaying == true ? Icons.pause_circle : Icons.play_circle, color: AppColors.cyan),
                    onPressed: () {
                      if (vc == null) return;
                      vc.value.isPlaying ? vc.pause() : vc.play();
                    },
                  ),
                  Expanded(
                    child: Slider(
                      value: pos.clamp(0, dur > 0 ? dur : 1),
                      max: dur > 0 ? dur : 1,
                      onChanged: (v) => vc?.seekTo(Duration(milliseconds: v.round())),
                    ),
                  ),
                  TextButton(onPressed: () => setState(() => _phase = 'import'), child: const Text('Change', style: TextStyle(fontSize: 12))),
                ],
              ),
            ],
          ),
        ),
        // 5-Tab Studio Toolbar
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              for (final (idx, label, icon) in [
                (0, 'Script', Icons.subtitles_outlined),
                (1, 'Voice', Icons.mic_none),
                (2, 'Ratio', Icons.aspect_ratio),
                (3, 'Blur/Sub', Icons.blur_on),
                (4, 'Logo', Icons.branding_watermark_outlined),
              ])
                Expanded(
                  child: InkWell(
                    onTap: () => setState(() => _studioTab = idx),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      decoration: BoxDecoration(
                        color: _studioTab == idx ? AppColors.cyan.withValues(alpha: 0.16) : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        children: [
                          Icon(icon, size: 18, color: _studioTab == idx ? AppColors.cyan : AppColors.muted),
                          const SizedBox(height: 2),
                          Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: _studioTab == idx ? AppColors.cyan : AppColors.muted)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        // Active Tool Panel
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
            children: [
              if (_studioTab == 0) _buildScriptTab(),
              if (_studioTab == 1) _buildVoiceTab(),
              if (_studioTab == 2) _buildRatioTab(),
              if (_studioTab == 3) _buildBlurSubTab(),
              if (_studioTab == 4) _buildLogoTab(),
            ],
          ),
        ),
        // Bottom Render CTA
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _startOnDevicePipeline,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.cyan,
                foregroundColor: const Color(0xFF03151D),
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              icon: const Icon(Icons.bolt_rounded),
              label: const Text('Start On-Device Auto Render (Steps 2→5)', style: TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildScriptTab() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(
        children: [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'retell', label: Text('🔥 Retell')),
              ButtonSegment(value: 'translate', label: Text('🎭 Translate')),
              ButtonSegment(value: 'subtitle', label: Text('💬 Subtitle')),
            ],
            selected: {_cfg.studioMode},
            onSelectionChanged: (s) => setState(() => _cfg.studioMode = s.first),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _cfg.transcribeEngine,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Transcribe Engine'),
            items: const [
              DropdownMenuItem(value: 'auto', child: Text('⚡ Auto (Groq → AssemblyAI → Gemini)', overflow: TextOverflow.ellipsis)),
              DropdownMenuItem(value: 'groq', child: Text('🚀 Groq Whisper-v3-Turbo (Free)', overflow: TextOverflow.ellipsis)),
              DropdownMenuItem(value: 'assemblyai', child: Text('🎧 AssemblyAI (2–3 Hr Movies)', overflow: TextOverflow.ellipsis)),
              DropdownMenuItem(value: 'gemini', child: Text('👁️ Gemini Vision Direct', overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => setState(() => _cfg.transcribeEngine = v ?? 'auto'),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: _cfg.scriptEngine,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Script Writer Engine (Free Sources)'),
            items: const [
              DropdownMenuItem(value: 'auto', child: Text('⚡ Auto (Gemini → Groq → OpenRouter)', overflow: TextOverflow.ellipsis)),
              DropdownMenuItem(value: 'gemini', child: Text('✨ Gemini Pool (Google AI Studio)', overflow: TextOverflow.ellipsis)),
              DropdownMenuItem(value: 'groq', child: Text('🚀 Groq Llama4/Qwen (100% Free)', overflow: TextOverflow.ellipsis)),
              DropdownMenuItem(value: 'openrouter', child: Text('🆓 OpenRouter Free Models', overflow: TextOverflow.ellipsis)),
            ],
            onChanged: (v) => setState(() => _cfg.scriptEngine = v ?? 'auto'),
          ),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: _cfg.targetLanguage,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Target Language'),
            items: const [
              DropdownMenuItem(value: 'myanmar', child: Text('🇲🇲 Myanmar (မြန်မာ)')),
              DropdownMenuItem(value: 'english', child: Text('🇬🇧 English')),
              DropdownMenuItem(value: 'thai', child: Text('🇹🇭 Thai')),
            ],
            onChanged: (v) => setState(() => _cfg.targetLanguage = v ?? 'myanmar'),
          ),
          const SizedBox(height: 8),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('✂️ Smart Recap Trim (မလိုအပ်တဲ့အပိုင်း ဖြတ်ထုတ်)', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
            subtitle: const Text('Recap အတွက် ငြီးငွေ့စရာအပိုင်းများ ဖြတ်ထုတ်ပြီး 3× ပိုမြန်စေမယ်', style: TextStyle(fontSize: 11)),
            value: _cfg.smartRecapTrim,
            onChanged: (v) => setState(() => _cfg.smartRecapTrim = v),
          ),
          SwitchListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: const Text('⚡ Turbo 10-Min Parallel Pipeline', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
            subtitle: const Text('၁ နာရီဗီဒီယိုကို ၁၀ မိနစ်စီခွဲပြီး Script + Voice + Render တပြိုင်တည်း လုပ်မယ်', style: TextStyle(fontSize: 11)),
            value: _cfg.turboChunkPipeline,
            onChanged: (v) => setState(() => _cfg.turboChunkPipeline = v),
          ),
          const SizedBox(height: 6),
          TextField(controller: _customInstCtrl, decoration: const InputDecoration(labelText: 'AI ထပ်မှာချက် (Optional)')),
        ],
      ),
    );
  }

  Widget _buildVoiceTab() {
    final voices = kVoiceCatalog.where((v) => _voiceFilter == 'all' || v.gender == _voiceFilter).toList();
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(
        children: [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'all', label: Text('All')),
              ButtonSegment(value: 'male', label: Text('Male')),
              ButtonSegment(value: 'female', label: Text('Female')),
            ],
            selected: {_voiceFilter},
            onSelectionChanged: (s) => setState(() => _voiceFilter = s.first),
          ),
          const SizedBox(height: 8),
          if (_naraDlVoice.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.all(10),
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: AppColors.cyan.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('📥 Nara Voice ($_naraDlVoice) ဒေါင်းနေပါတယ် (${(_naraDlPct * 100).round()}%)...', style: const TextStyle(fontSize: 12, color: AppColors.cyan, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: _naraDlPct, color: AppColors.cyan, backgroundColor: AppColors.bg, minHeight: 6, borderRadius: BorderRadius.circular(6)),
                ],
              ),
            ),
          ],
          for (final v in voices)
            Builder(builder: (_) {
              final isNara = v.id.startsWith('nara:');
              final naraId = isNara ? v.id.split(':').last : '';
              final isReady = !isNara || (_naraReady[naraId] == true);
              return ListTile(
                dense: true,
                selected: _cfg.voiceSpec == v.id,
                selectedTileColor: AppColors.cyan.withValues(alpha: 0.12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                title: Text('${v.name} (${v.badge})', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700)),
                subtitle: Text(
                  isNara ? (isReady ? '✅ Ready Offline • ${v.subtitle}' : '⬇ 78MB ၁ ကြိမ်ဒေါင်းပြီး Offline သုံးနိုင်') : v.subtitle,
                  style: TextStyle(fontSize: 11, color: isNara && isReady ? AppColors.mint : AppColors.muted),
                ),
                trailing: isNara && !isReady
                    ? FilledButton.tonal(
                        onPressed: _naraDlVoice.isNotEmpty ? null : () => _downloadNaraVoice(naraId, v.name),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          minimumSize: const Size(0, 32),
                        ),
                        child: const Text('⬇ Download', style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
                      )
                    : IconButton(
                        icon: const Icon(Icons.play_arrow_rounded, color: AppColors.cyan),
                        onPressed: () => _previewVoice(v),
                      ),
                onTap: () => setState(() => _cfg.voiceSpec = v.id),
              );
            }),
          const Divider(),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Speed'), Text('${_cfg.voiceSpeed.toStringAsFixed(2)}x', style: const TextStyle(color: AppColors.cyan))]),
          Slider(value: _cfg.voiceSpeed, min: 0.85, max: 1.50, divisions: 13, onChanged: (v) => setState(() => _cfg.voiceSpeed = v)),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Pitch'), Text('${_cfg.voicePitchHz >= 0 ? "+" : ""}${_cfg.voicePitchHz} Hz', style: const TextStyle(color: AppColors.cyan))]),
          Slider(value: _cfg.voicePitchHz.toDouble(), min: -10, max: 15, divisions: 25, onChanged: (v) => setState(() => _cfg.voicePitchHz = v.round())),
          SwitchListTile(
            dense: true,
            title: const Text('🔊 KOV Smart SFX Switch', style: TextStyle(fontSize: 13)),
            subtitle: const Text('စကားမပြောချိန် မူရင်း Movie SFX ကျန်နေမယ်', style: TextStyle(fontSize: 11)),
            value: _cfg.sfxDucking,
            onChanged: (v) => setState(() => _cfg.sfxDucking = v),
          ),
        ],
      ),
    );
  }

  String _ratioShortLabel(String id) => switch (id) {
        'tiktok_9_16' => '9:16 TikTok',
        'youtube_16_9' => '16:9 YouTube',
        'square_1_1' => '1:1 Square',
        'portrait_4_5' => '4:5 Portrait',
        'portrait_3_4' => '3:4 Portrait',
        _ => 'Original (${_meta?.width ?? 0}×${_meta?.height ?? 0})',
      };

  Widget _buildRatioTab() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (id, label) in [
                ('original', '📐 Original'),
                ('youtube_16_9', '📺 16:9'),
                ('tiktok_9_16', '📱 9:16'),
                ('square_1_1', '⬜ 1:1'),
                ('portrait_4_5', '🖼 4:5'),
                ('portrait_3_4', '📷 3:4'),
              ])
                ChoiceChip(
                  label: Text(
                    label,
                    style: TextStyle(
                      color: _cfg.aspectRatio == id ? const Color(0xFF03151D) : AppColors.text,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  selectedColor: AppColors.mint,
                  backgroundColor: AppColors.surface2,
                  checkmarkColor: const Color(0xFF03151D),
                  side: BorderSide(
                    color: _cfg.aspectRatio == id ? AppColors.mint : Colors.white.withValues(alpha: 0.16),
                  ),
                  selected: _cfg.aspectRatio == id,
                  onSelected: (_) => setState(() => _cfg.aspectRatio = id),
                ),
            ],
          ),
          if (_cfg.aspectRatio != 'original') ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'fill', label: Text('🔲 Full Fill (အပြည့်)')),
                  ButtonSegment(value: 'blur', label: Text('🌫️ Blur BG')),
                ],
                selected: {_cfg.ratioFitMode},
                onSelectionChanged: (s) => setState(() => _cfg.ratioFitMode = s.first),
              ),
            ),
          ],
          const SizedBox(height: 10),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Zoom'), Text('${_cfg.videoZoom.toStringAsFixed(2)}x', style: const TextStyle(color: AppColors.cyan))]),
          Slider(value: _cfg.videoZoom, min: 1.0, max: 1.4, onChanged: (v) => setState(() => _cfg.videoZoom = v)),
          SwitchListTile(dense: true, title: const Text('🪞 Mirror Flip'), value: _cfg.mirrorVideo, onChanged: (v) => setState(() => _cfg.mirrorVideo = v)),
          SwitchListTile(dense: true, title: const Text('⚡ Fast Render Mode'), value: _cfg.fastRender, onChanged: (v) => setState(() => _cfg.fastRender = v)),
        ],
      ),
    );
  }

  Widget _buildBlurSubTab() {
    const colors = ['#FFE233', '#FFFFFF', '#22D3EE', '#34D399', '#F472B6', '#FBBF24'];
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(dense: true, title: const Text('✨ AI Auto-Clean (Logo & စာတန်းဟောင်း)'), value: _cfg.autoClean, onChanged: (v) => setState(() => _cfg.autoClean = v)),
          SwitchListTile(dense: true, title: const Text('🌫️ Manual Drag Blur Box'), value: _cfg.manualBlur, onChanged: (v) => setState(() => _cfg.manualBlur = v)),
          if (_cfg.manualBlur) ...[
            Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Blur Width / Height'), Text('${_cfg.blurWPct.round()}% × ${_cfg.blurHPct.round()}%')]),
            Slider(value: _cfg.blurHPct, min: 6, max: 35, onChanged: (v) => setState(() => _cfg.blurHPct = v)),
          ],
          SwitchListTile(dense: true, title: const Text('💬 Subtitles Burn-in (+ .SRT)'), value: _cfg.subtitlesEnabled, onChanged: (v) => setState(() => _cfg.subtitlesEnabled = v)),
          SwitchListTile(dense: true, title: const Text('⬛ Black Subtitle Box'), value: _cfg.subtitleBlackBox, onChanged: (v) => setState(() => _cfg.subtitleBlackBox = v)),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Subtitle Size'), Text('${_cfg.subSizePct}%')]),
          Slider(value: _cfg.subSizePct.toDouble(), min: 65, max: 155, onChanged: (v) => setState(() => _cfg.subSizePct = v.round())),
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [const Text('Subtitle Y Position'), Text('${_cfg.subYPct.round()}%')]),
          Slider(value: _cfg.subYPct, min: 15, max: 94, onChanged: (v) => setState(() => _cfg.subYPct = v)),
          Wrap(
            spacing: 10,
            children: [
              for (final hex in colors)
                GestureDetector(
                  onTap: () => setState(() => _cfg.subColorHex = hex),
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: Color(int.parse('0xFF${hex.replaceAll("#", "")}')),
                      shape: BoxShape.circle,
                      border: Border.all(color: _cfg.subColorHex == hex ? Colors.white : Colors.transparent, width: 2.5),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () async {
              final r = await FilePicker.pickFile(type: FileType.custom, allowedExtensions: ['ttf', 'otf']);
              if (r != null && r.path != null) {
                setState(() {
                  _cfg.customFontPath = r.path!;
                  _cfg.customFontName = r.name.replaceAll(RegExp(r'\.[^.]+$'), '');
                });
              }
            },
            icon: const Icon(Icons.font_download_outlined),
            label: Text(_cfg.customFontPath == null ? '🔤 Upload Custom Myanmar Font (.ttf)' : '✅ Font: ${_cfg.customFontName}'),
          ),
        ],
      ),
    );
  }

  Widget _buildLogoTab() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
      child: Column(
        children: [
          SwitchListTile(dense: true, title: const Text('🧹 Auto AI Logo Remover'), value: _cfg.removeLogo, onChanged: (v) => setState(() => _cfg.removeLogo = v)),
          SwitchListTile(dense: true, title: const Text('🏷️ Add Custom Channel Logo (Drag on Video)'), value: _cfg.customLogoEnabled, onChanged: (v) => setState(() => _cfg.customLogoEnabled = v)),
          if (_cfg.customLogoEnabled) ...[
            OutlinedButton.icon(
              onPressed: () async {
                final r = await FilePicker.pickFile(type: FileType.image);
                if (r != null && r.path != null) {
                  setState(() => _cfg.customLogoPath = r.path!);
                }
              },
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: Text(_cfg.customLogoPath == null ? 'Pick PNG / JPG Logo' : '✅ Logo Loaded (Drag on Preview)'),
            ),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'small', label: Text('Small')),
                ButtonSegment(value: 'medium', label: Text('Medium')),
                ButtonSegment(value: 'large', label: Text('Large')),
              ],
              selected: {_cfg.logoSize},
              onSelectionChanged: (s) => setState(() => _cfg.logoSize = s.first),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProgressView() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: _running ? null : () => setState(() => _phase = 'studio'),
            ),
            const Text('⚡ On-Device Auto Progress', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            children: [
              _stepRow('1', 'Transcribe', 'transcribe'),
              _stepRow('2', 'Translate / Retell', 'translate'),
              _stepRow('3', 'Voice Over', 'voiceover'),
              _stepRow('4', 'On-Device FFmpeg Render', 'render'),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Total ${(_totalPct * 100).round()}%', style: const TextStyle(fontWeight: FontWeight.w800)),
                  Text(_stepTimers['total'] ?? (_running ? '${_liveElapsedSec}s' : ''), style: const TextStyle(color: AppColors.cyan, fontWeight: FontWeight.w700)),
                ],
              ),
              const SizedBox(height: 8),
              LinearProgressIndicator(value: _totalPct, color: AppColors.cyan, backgroundColor: AppColors.bg, minHeight: 9, borderRadius: BorderRadius.circular(8)),
              const SizedBox(height: 8),
              Text(_progressMsg, style: const TextStyle(fontSize: 12, color: AppColors.muted)),
              if (_runErr.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(_runErr, style: const TextStyle(color: AppColors.danger, fontSize: 12.5)),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        if (_running)
          FilledButton(
            onPressed: () {
              _cancelled = true;
              FfmpegService.cancelAll();
            },
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger, padding: const EdgeInsets.symmetric(vertical: 14)),
            child: const Text('■ Stop Rendering', style: TextStyle(fontWeight: FontWeight.w800)),
          ),
        if (_outMp4 != null) ...[
          FilledButton.icon(
            onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(_outMp4!.path)])),
            style: FilledButton.styleFrom(backgroundColor: AppColors.cyan, foregroundColor: const Color(0xFF03151D), padding: const EdgeInsets.symmetric(vertical: 15)),
            icon: const Icon(Icons.play_arrow_rounded),
            label: const Text('Open / Share Rendered MP4', style: TextStyle(fontWeight: FontWeight.w800)),
          ),
          const SizedBox(height: 8),
          if (_outSrt != null)
            OutlinedButton.icon(
              onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(_outSrt!.path)])),
              icon: const Icon(Icons.subtitles),
              label: const Text('Share .SRT Subtitle (CapCut Ready)'),
            ),
        ],
      ],
    );
  }

  Widget _stepRow(String num, String title, String key) {
    final done = _stepTimers.containsKey(key) || _activeStep == 'done';
    final active = _activeStep == key && _running;
    return ListTile(
      dense: true,
      leading: CircleAvatar(
        radius: 15,
        backgroundColor: done ? AppColors.mint : (active ? AppColors.cyan : AppColors.surface2),
        child: Text(done ? '✓' : num, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: (done || active) ? const Color(0xFF03151D) : AppColors.muted)),
      ),
      title: Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
      trailing: Text(_stepTimers[key] ?? (active ? 'Running...' : 'Waiting'), style: TextStyle(fontSize: 12, color: done ? AppColors.mint : AppColors.muted)),
    );
  }
}
