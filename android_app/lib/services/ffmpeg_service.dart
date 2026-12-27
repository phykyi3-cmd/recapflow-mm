/// 100% On-Device Android FFmpeg Rendering Engine (ffmpeg_kit_flutter_new Full GPL + HarfBuzz Myanmar libass).
library;

import 'dart:async';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffprobe_kit.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../models/studio_models.dart';

class FfmpegService {
  /// Ensure bundled Noto Sans Myanmar TTF fonts exist in a real filesystem directory for FFmpeg libass!
  static Future<Directory> ensureFontsDir() async {
    final appDir = await getApplicationDocumentsDirectory();
    final fontsDir = Directory('${appDir.path}/rf_fonts');
    if (!await fontsDir.exists()) await fontsDir.create(recursive: true);

    for (final name in ['NotoSansMyanmar-Bold.ttf', 'NotoSansMyanmar-Regular.ttf']) {
      final f = File('${fontsDir.path}/$name');
      if (!await f.exists()) {
        final data = await rootBundle.load('assets/fonts/$name');
        await f.writeAsBytes(data.buffer.asUint8List());
      }
    }
    return fontsDir;
  }

  /// Get public-friendly output directory (/storage/emulated/0/Download/RecapFlow or app external dir).
  static Future<Directory> getOutputDir() async {
    try {
      final dl = Directory('/storage/emulated/0/Download/RecapFlow');
      if (!await dl.exists()) await dl.create(recursive: true);
      final probe = File('${dl.path}/.test');
      await probe.writeAsString('ok');
      await probe.delete();
      return dl;
    } catch (_) {
      final ext = await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
      final dir = Directory('${ext.path}/RecapFlow');
      if (!await dir.exists()) await dir.create(recursive: true);
      return dir;
    }
  }

  static Future<VideoMeta> probeVideo(File videoFile, {String? titleOverride}) async {
    final session = await FFprobeKit.getMediaInformation(videoFile.path);
    final info = session.getMediaInformation();
    double dur = double.tryParse(info?.getDuration() ?? '') ?? 0.0;
    int w = 1280, h = 720;
    bool hasAudio = false;

    for (final s in info?.getStreams() ?? []) {
      final type = s.getType();
      if (type == 'video') {
        var sw = s.getWidth() ?? w;
        var sh = s.getHeight() ?? h;
        final props = s.getAllProperties();
        final tags = props?['tags'];
        final rotStr = (tags is Map ? tags['rotate']?.toString() : null) ?? '';
        int rot = int.tryParse(rotStr) ?? 0;
        final sideData = props?['side_data_list'];
        if (rot == 0 && sideData is List) {
          for (final sd in sideData) {
            if (sd is Map && sd['rotation'] != null) {
              rot = (int.tryParse(sd['rotation'].toString()) ?? 0).abs();
            }
          }
        }
        if (rot == 90 || rot == 270) {
          w = sh;
          h = sw;
        } else {
          w = sw;
          h = sh;
        }
      } else if (type == 'audio') {
        hasAudio = true;
      }
    }
    final bytes = await videoFile.length();
    return VideoMeta(
      path: videoFile.path,
      title: titleOverride ?? videoFile.uri.pathSegments.last.replaceAll(RegExp(r'\.[^.]+$'), ''),
      durationSec: dur > 0 ? dur : 10.0,
      width: w,
      height: h,
      sizeMb: double.parse((bytes / (1024 * 1024)).toStringAsFixed(2)),
      hasAudio: hasAudio,
    );
  }

  static Future<File> trimVideo(File src, File out, double? startSec, double? endSec) async {
    final s0 = (startSec ?? 0.0).clamp(0.0, 99999.0);
    final durPart = (endSec != null && endSec > s0) ? '-t ${(endSec - s0).toStringAsFixed(2)}' : '';
    final cmd = '-y -ss ${s0.toStringAsFixed(2)} -i "${src.path}" $durPart -c:v libx264 -preset ultrafast -crf 22 -c:a aac -movflags +faststart "${out.path}"';
    final sess = await FFmpegKit.execute(cmd);
    if (!ReturnCode.isSuccess(await sess.getReturnCode())) {
      throw Exception('Trim failed: ${await sess.getOutput()}');
    }
    return out;
  }

  static Future<File> extractSpeechMp3(File videoFile, File outMp3) async {
    final cmd = '-y -i "${videoFile.path}" -vn -ac 1 -ar 16000 -b:a 48k "${outMp3.path}"';
    final sess = await FFmpegKit.execute(cmd);
    if (!ReturnCode.isSuccess(await sess.getReturnCode())) {
      throw Exception('Audio extraction failed');
    }
    return outMp3;
  }

  static Future<File> makeLowResGeminiProxy(File videoFile, File outMp4, double durationSec) async {
    final bytes = await videoFile.length();
    if (bytes <= 18 * 1024 * 1024 && videoFile.path.toLowerCase().endsWith('.mp4')) return videoFile;
    final fps = durationSec > 120 ? 2 : 5;
    final cmd = '-y -i "${videoFile.path}" -vf "scale=\'min(480,iw)\':-2" -r $fps -c:v libx264 -preset ultrafast -crf 33 -c:a aac -ac 1 -ar 16000 -b:a 48k -movflags +faststart "${outMp4.path}"';
    final sess = await FFmpegKit.execute(cmd);
    if (!ReturnCode.isSuccess(await sess.getReturnCode())) return videoFile;
    return outMp4;
  }

  /// Assemble synthesized per-segment audio files onto one synced 48kHz master voice track using FFmpeg adelay+amix.
  static Future<({File masterWav, List<ScriptSegment> syncedSegments, double totalDuration})> assembleVoiceTrack({
    required List<({ScriptSegment segment, File audioFile})> parts,
    required double videoDuration,
    required Directory workDir,
    required bool pauseBetweenLines,
  }) async {
    final gap = pauseBetweenLines ? 0.14 : 0.04;
    final synced = <ScriptSegment>[];
    final positioned = <({File wav, int delayMs})>[];
    double cursor = 0.0;

    for (int i = 0; i < parts.length; i++) {
      final seg = parts[i].segment;
      final audio = parts[i].audioFile;
      final infoSess = await FFprobeKit.getMediaInformation(audio.path);
      final dur = double.tryParse(infoSess.getMediaInformation()?.getDuration() ?? '') ?? 2.0;

      final desiredStart = seg.startSec > (cursor + gap) ? seg.startSec : (cursor + gap);
      final nextStart = (i + 1 < parts.length) ? parts[i + 1].segment.startSec : (videoDuration + 1.5);
      final slot = (nextStart - desiredStart - gap).clamp(0.0, 9999.0);

      File useFile = audio;
      double actualDur = dur;
      if (slot >= 1.2 && dur > slot * 1.15) {
        final ratio = (dur / slot).clamp(1.04, 1.15);
        final fitWav = File('${workDir.path}/fit_$i.wav');
        final r = await FFmpegKit.execute('-y -i "${audio.path}" -af "atempo=${ratio.toStringAsFixed(3)}" -ar 44100 -ac 1 "${fitWav.path}"');
        if (ReturnCode.isSuccess(await r.getReturnCode())) {
          useFile = fitWav;
          actualDur = dur / ratio;
        }
      }

      cursor = desiredStart + actualDur;
      positioned.add((wav: useFile, delayMs: (desiredStart * 1000).round()));
      synced.add(ScriptSegment(
        id: seg.id,
        startSec: double.parse(desiredStart.toStringAsFixed(2)),
        endSec: double.parse(cursor.toStringAsFixed(2)),
        originalText: seg.originalText,
        burmeseText: seg.burmeseText,
        deliveryStyle: seg.deliveryStyle,
      ));
    }

    final masterWav = File('${workDir.path}/voice_master.wav');
    final rawMixWav = File('${workDir.path}/voice_raw_mix.wav');
    if (positioned.length == 1) {
      final p0 = positioned.first;
      await FFmpegKit.execute('-y -i "${p0.wav.path}" -af "adelay=${p0.delayMs}|${p0.delayMs},apad=whole_dur=${videoDuration.toStringAsFixed(2)}" -ar 44100 -ac 2 "${rawMixWav.path}"');
    } else {
      // Mix in safe chunks of 24 inputs so FFmpeg filtergraph never hits file-descriptor limits on 3-hour movies!
      final chunkWavs = <File>[];
      for (int start = 0; start < positioned.length; start += 24) {
        final slice = positioned.sublist(start, (start + 24).clamp(0, positioned.length));
        final inputs = slice.map((p) => '-i "${p.wav.path}"').join(' ');
        final filters = <String>[];
        final labels = <String>[];
        for (int j = 0; j < slice.length; j++) {
          filters.add('[$j:a]aresample=44100,adelay=${slice[j].delayMs}|${slice[j].delayMs}[a$j]');
          labels.add('[a$j]');
        }
        final mix = '${labels.join('')}amix=inputs=${slice.length}:normalize=0:dropout_transition=0[m]';
        final chunkOut = File('${workDir.path}/chunk_${chunkWavs.length}.wav');
        final res = await FFmpegKit.execute('-y $inputs -filter_complex "${filters.join(';')};$mix" -map "[m]" -ar 44100 -ac 2 "${chunkOut.path}"');
        if (!ReturnCode.isSuccess(await res.getReturnCode())) {
          throw Exception('Audio mix failed: ${await res.getOutput()}');
        }
        chunkWavs.add(chunkOut);
      }

      if (chunkWavs.length == 1) {
        await chunkWavs.first.copy(rawMixWav.path);
      } else {
        final inputs = chunkWavs.map((f) => '-i "${f.path}"').join(' ');
        final labels = List.generate(chunkWavs.length, (i) => '[$i:a]').join('');
        await FFmpegKit.execute('-y $inputs -filter_complex "${labels}amix=inputs=${chunkWavs.length}:normalize=0,alimiter=limit=0.94[out]" -map "[out]" -ar 44100 -ac 2 "${rawMixWav.path}"');
      }
    }

    // Apply YouTuber Studio Broadcast Mic EQ (warmth + vocal clarity + broadcast compressor + limiter!)
    const studioEq =
        'highpass=f=78,equalizer=f=150:width_type=o:width=1.0:g=2.2,equalizer=f=3200:width_type=o:width=1.2:g=2.2,acompressor=threshold=-17dB:ratio=2.4:attack=8:release=105,alimiter=limit=0.94';
    final eqRes = await FFmpegKit.execute('-y -i "${rawMixWav.path}" -af "$studioEq" -ar 44100 -ac 2 "${masterWav.path}"');
    if (!ReturnCode.isSuccess(await eqRes.getReturnCode()) || !await masterWav.exists()) {
      await rawMixWav.copy(masterWav.path);
    }

    final totalDur = cursor > videoDuration ? cursor + 0.3 : videoDuration;
    return (masterWav: masterWav, syncedSegments: synced, totalDuration: totalDur);
  }

  /// Split a long video (e.g. 60 min) into lossless 10-minute chunks in ~2 seconds using stream-copy!
  static Future<List<({int index, double startOffset, File file, VideoMeta meta})>> splitVideoIntoChunks({
    required File src,
    required double totalDuration,
    required Directory workDir,
    double chunkSec = 600.0,
  }) async {
    final out = <({int index, double startOffset, File file, VideoMeta meta})>[];
    int idx = 0;
    for (double s = 0; s < totalDuration - 4.0; s += chunkSec) {
      final cDur = (totalDuration - s).clamp(0.0, chunkSec);
      if (cDur < 4.0) break;
      final cFile = File('${workDir.path}/src_chunk_$idx.mp4');
      final cmd = '-y -ss ${s.toStringAsFixed(2)} -i "${src.path}" -t ${cDur.toStringAsFixed(2)} -c copy -avoid_negative_ts make_zero "${cFile.path}"';
      final res = await FFmpegKit.execute(cmd);
      if (ReturnCode.isSuccess(await res.getReturnCode()) && await cFile.exists() && await cFile.length() > 4096) {
        final m = await probeVideo(cFile, titleOverride: 'Chunk ${idx + 1}');
        out.add((index: idx, startOffset: s, file: cFile, meta: m));
      }
      idx++;
    }
    return out;
  }

  /// Smart Recap Trim: keep ONLY the narrated highlight ranges & cut out boring filler scenes (3x faster render + tighter storytelling!).
  static Future<({File trimmedFile, VideoMeta meta, List<ScriptSegment> remappedSegments})> trimToRecapHighlights({
    required VideoMeta meta,
    required List<ScriptSegment> segments,
    required Directory workDir,
  }) async {
    if (segments.isEmpty || meta.durationSec < 25) {
      return (trimmedFile: File(meta.path), meta: meta, remappedSegments: segments);
    }
    // Merge nearby highlight windows (within 3.5s) into smooth continuous clips
    final windows = <({double start, double end, List<ScriptSegment> segs})>[];
    for (final s in segments) {
      final wStart = (s.startSec - 0.35).clamp(0.0, meta.durationSec);
      final wEnd = (s.endSec + 0.45).clamp(wStart + 0.8, meta.durationSec);
      if (windows.isNotEmpty && wStart <= windows.last.end + 3.5) {
        final prev = windows.removeLast();
        windows.add((start: prev.start, end: wEnd > prev.end ? wEnd : prev.end, segs: [...prev.segs, s]));
      } else {
        windows.add((start: wStart, end: wEnd, segs: [s]));
      }
    }
    final keptSec = windows.fold<double>(0.0, (a, w) => a + (w.end - w.start));
    // Only trim if we actually cut at least 15% dead filler (otherwise keep original untouched for max quality & speed)
    if (keptSec >= meta.durationSec * 0.85 || windows.isEmpty) {
      return (trimmedFile: File(meta.path), meta: meta, remappedSegments: segments);
    }

    final clipFiles = <File>[];
    final remapped = <ScriptSegment>[];
    double newOffset = 0.0;
    int newId = 1;
    for (int i = 0; i < windows.length; i++) {
      final w = windows[i];
      final dur = (w.end - w.start).clamp(0.5, meta.durationSec);
      final cf = File('${workDir.path}/hl_$i.mp4');
      final cmd = '-y -ss ${w.start.toStringAsFixed(2)} -i "${meta.path}" -t ${dur.toStringAsFixed(2)} -c:v libx264 -preset ultrafast -crf 22 -c:a aac -ar 44100 -ac 2 "${cf.path}"';
      final r = await FFmpegKit.execute(cmd);
      if (!ReturnCode.isSuccess(await r.getReturnCode()) || !await cf.exists()) {
        return (trimmedFile: File(meta.path), meta: meta, remappedSegments: segments);
      }
      clipFiles.add(cf);
      for (final s in w.segs) {
        final ns = (s.startSec - w.start + newOffset).clamp(newOffset, newOffset + dur - 0.3);
        final ne = (s.endSec - w.start + newOffset).clamp(ns + 0.35, newOffset + dur);
        remapped.add(ScriptSegment(
          id: newId++,
          startSec: double.parse(ns.toStringAsFixed(2)),
          endSec: double.parse(ne.toStringAsFixed(2)),
          originalText: s.originalText,
          burmeseText: s.burmeseText,
          deliveryStyle: s.deliveryStyle,
        ));
      }
      newOffset += dur;
    }

    final listFile = File('${workDir.path}/hl_concat.txt');
    await listFile.writeAsString(clipFiles.map((f) => "file '${f.path.replaceAll("'", "'\\''")}'").join('\n'));
    final trimmed = File('${workDir.path}/trimmed_highlights.mp4');
    final cr = await FFmpegKit.execute('-y -f concat -safe 0 -i "${listFile.path}" -c copy -movflags +faststart "${trimmed.path}"');
    if (!ReturnCode.isSuccess(await cr.getReturnCode()) || !await trimmed.exists()) {
      return (trimmedFile: File(meta.path), meta: meta, remappedSegments: segments);
    }
    final newMeta = await probeVideo(trimmed, titleOverride: meta.title);
    return (trimmedFile: trimmed, meta: newMeta, remappedSegments: remapped);
  }

  /// Lossless instant merge of already-rendered chunks into final output MP4 in Download/RecapFlow!
  static Future<File> concatRenderedChunks({
    required List<File> chunkMp4s,
    required Directory workDir,
    required String projectName,
  }) async {
    final outDir = await getOutputDir();
    final safeName = projectName.replaceAll(RegExp(r'[^\w\-\u1000-\u109F]+'), '_');
    final stamp = DateTime.now().millisecondsSinceEpoch % 10000;
    final outMp4 = File('${outDir.path}/RecapFlow_${safeName}_$stamp.mp4');
    if (chunkMp4s.length == 1) {
      await chunkMp4s.first.copy(outMp4.path);
      return outMp4;
    }
    final listFile = File('${workDir.path}/final_chunks_concat.txt');
    await listFile.writeAsString(chunkMp4s.map((f) => "file '${f.path.replaceAll("'", "'\\''")}'").join('\n'));
    final res = await FFmpegKit.execute('-y -f concat -safe 0 -i "${listFile.path}" -c copy -movflags +faststart "${outMp4.path}"');
    if (!ReturnCode.isSuccess(await res.getReturnCode()) || !await outMp4.exists()) {
      throw Exception('Chunk merge failed: ${await res.getOutput()}');
    }
    return outMp4;
  }

  /// Build ASS + SRT files with HarfBuzz Myanmar Unicode support.
  static Future<({File assFile, File srtFile})> buildSubtitles({
    required List<ScriptSegment> segments,
    required Directory workDir,
    required int width,
    required int height,
    required StudioRenderSettings cfg,
    required String fontName,
  }) async {
    final isVert = height > width;
    final baseDim = width < height ? width : height;
    final fontSize = ((baseDim * (isVert ? 0.048 : 0.052)) * (cfg.subSizePct / 100.0)).round().clamp(24, 88);
    final marginLr = (width * 0.06).round();
    final marginV = (height * ((100.0 - cfg.subYPct.clamp(10.0, 94.0)) / 100.0)).round().clamp(14, height - 40);

    final pri = _hexToAssBgr(cfg.subColorHex);
    final borderStyle = cfg.subtitleBlackBox ? 3 : 1;
    final outlineCol = cfg.subtitleBlackBox ? '&H3405070C' : '&H00090C12';
    final outlinePx = cfg.subtitleBlackBox ? 14 : (fontSize * 0.09).round().clamp(3, 7);
    final shadowPx = cfg.subtitleBlackBox ? 0 : 3;

    final assBuf = StringBuffer()
      ..writeln('[Script Info]')
      ..writeln('ScriptType: v4.00+')
      ..writeln('PlayResX: $width')
      ..writeln('PlayResY: $height')
      ..writeln('WrapStyle: 1')
      ..writeln('ScaledBorderAndShadow: yes\n')
      ..writeln('[V4+ Styles]')
      ..writeln('Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding')
      ..writeln('Style: Sub,$fontName,$fontSize,$pri,&H00FFFFFF,$outlineCol,&H70000000,1,0,0,0,100,100,0,0,$borderStyle,$outlinePx,$shadowPx,2,$marginLr,$marginLr,$marginV,1\n')
      ..writeln('[Events]')
      ..writeln('Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text');

    final srtBuf = StringBuffer();
    int srtIdx = 1;
    final maxChars = cfg.chunkMode == 'whole' ? (isVert ? 92 : 128) : (isVert ? 44 : 66);

    for (final seg in segments) {
      final txt = seg.burmeseText.trim();
      if (txt.isEmpty) continue;
      final chunks = _splitBurmese(txt, maxChars);
      final totalLen = chunks.fold<int>(0, (a, b) => a + b.length.clamp(1, 999));
      double cur = seg.startSec;
      for (int i = 0; i < chunks.length; i++) {
        final ch = chunks[i];
        final frac = ch.length.clamp(1, 999) / totalLen;
        final end = (i == chunks.length - 1) ? seg.endSec : (cur + (seg.endSec - seg.startSec) * frac).clamp(cur + 0.25, seg.endSec);
        final esc = ch.replaceAll('\\', '\\\\').replaceAll('{', '\\{').replaceAll('}', '\\}').replaceAll('\n', '\\N');
        assBuf.writeln('Dialogue: 0,${_assTime(cur)},${_assTime(end)},Sub,,0,0,0,,{\\fad(80,70)}$esc');
        srtBuf
          ..writeln('$srtIdx')
          ..writeln('${_srtTime(cur)} --> ${_srtTime(end)}')
          ..writeln('$ch\n');
        srtIdx++;
        cur = end;
      }
    }

    final assFile = File('${workDir.path}/captions.ass');
    final srtFile = File('${workDir.path}/captions.srt');
    await assFile.writeAsString(assBuf.toString());
    await srtFile.writeAsString(srtBuf.toString());
    return (assFile: assFile, srtFile: srtFile);
  }

  /// Full On-Device Studio Render with Live Progress Callback!
  static Future<({File outMp4, File outSrt})> renderOnDevice({
    required VideoMeta meta,
    required List<ScriptSegment> segments,
    required StudioRenderSettings cfg,
    required Directory workDir,
    required String projectName,
    File? voiceMasterWav,
    double? totalDurationOverride,
    List<DetectedLogo> detectedLogos = const [],
    DetectedSubBand subBand = const DetectedSubBand(),
    File? outputMp4Override,
    void Function(double frac, String status)? onProgress,
  }) async {
    final fontsDir = await ensureFontsDir();
    var fontName = 'Noto Sans Myanmar';
    if (cfg.customFontPath != null && await File(cfg.customFontPath!).exists()) {
      final f = File(cfg.customFontPath!);
      final dest = File('${fontsDir.path}/${f.uri.pathSegments.last}');
      if (!await dest.exists()) await f.copy(dest.path);
      if (cfg.customFontName.trim().isNotEmpty) fontName = cfg.customFontName.trim();
    }

    final (tw, th) = _targetDims(meta.width, meta.height, cfg.aspectRatio);
    final subs = await buildSubtitles(
      segments: segments,
      workDir: workDir,
      width: tw,
      height: th,
      cfg: cfg,
      fontName: fontName,
    );

    final parts = <String>[];
    String curV = '[0:v]';

    // 1. Auto AI Logo Removal (delogo)
    if (cfg.removeLogo) {
      final boxes = _resolveLogoBoxes(meta.width, meta.height, cfg.logoRegion, detectedLogos);
      if (boxes.isNotEmpty) {
        final chain = boxes.map((b) => 'delogo=x=${b.$1}:y=${b.$2}:w=${b.$3}:h=${b.$4}').join(',');
        parts.add('$curV$chain[v_delogo]');
        curV = '[v_delogo]';
      }
    }

    // 2. AI Auto Subtitle Blur on source coordinates (when Manual Blur Box is OFF)
    if (cfg.autoClean && !cfg.manualBlur && subBand.hasBurnedSubs) {
      final by = ((meta.height * ((subBand.yPct - 1.5).clamp(40, 92) / 100.0)).round() ~/ 2) * 2;
      final bh = ((meta.height * ((subBand.hPct + 3.0).clamp(6, 30) / 100.0)).round() ~/ 2) * 2;
      if (by + bh <= meta.height && bh >= 20) {
        final rad = (bh ~/ 4).clamp(6, 18);
        parts.add('${curV}split=2[ab_base][ab_src];[ab_src]crop=iw:$bh:0:$by,boxblur=$rad:2[ab_blur];[ab_base][ab_blur]overlay=0:$by[v_ab]');
        curV = '[v_ab]';
      }
    }

    // 3. Mirror, Zoom, Color Look, Tail Pad
    final pre = <String>[];
    if (cfg.mirrorVideo) pre.add('hflip');
    double z = cfg.videoZoom.clamp(1.0, 1.45);
    if (cfg.videoLook == 'copyright_safe' && z < 1.05) z = 1.05;
    if (z > 1.005) {
      final inv = (1.0 / z).toStringAsFixed(4);
      pre.add('crop=iw*$inv:ih*$inv');
    }
    if (cfg.videoLook == 'copyright_safe' || cfg.videoLook == 'cinema') {
      pre.add('eq=contrast=1.05:saturation=1.06');
    } else if (cfg.videoLook == 'vivid') {
      pre.add('eq=contrast=1.08:saturation=1.18:brightness=0.02');
    } else if (cfg.videoLook == 'moody') {
      pre.add('eq=contrast=1.12:saturation=0.88:brightness=-0.03');
    }
    final finalDur = totalDurationOverride ?? meta.durationSec;
    final padExtra = finalDur - meta.durationSec;
    if (padExtra > 0.2) pre.add('tpad=stop_mode=clone:stop_duration=${padExtra.toStringAsFixed(2)}');
    if (pre.isNotEmpty) {
      parts.add('$curV${pre.join(",")}[v_pre]');
      curV = '[v_pre]';
    }

    // 4. Aspect Ratio Layout (Full Fill Crop OR Cinematic Blurred Background)
    final srcAr = meta.width / (meta.height > 0 ? meta.height : 1);
    final dstAr = tw / th;
    if (cfg.aspectRatio != 'original' && (srcAr - dstAr).abs() > 0.05) {
      if (cfg.ratioFitMode == 'fill') {
        parts.add('${curV}scale=$tw:$th:force_original_aspect_ratio=increase,crop=$tw:$th[v_can]');
      } else {
        parts.add(
          '${curV}split=2[bg_r][fg_r];'
          '[bg_r]scale=$tw:$th:force_original_aspect_ratio=increase,crop=$tw:$th,boxblur=20:2,eq=brightness=-0.16[bg];'
          '[fg_r]scale=$tw:$th:force_original_aspect_ratio=decrease[fg];'
          '[bg][fg]overlay=(W-w)/2:(H-h)/2[v_can]',
        );
      }
    } else {
      parts.add('${curV}scale=$tw:$th:force_original_aspect_ratio=decrease,pad=$tw:$th:(ow-iw)/2:(oh-ih)/2:black[v_can]');
    }
    curV = '[v_can]';

    // 5. Manual Interactive Dragged Blur Box on canvas
    if (cfg.manualBlur) {
      final bx = ((tw * (cfg.blurXPct.clamp(0, 90) / 100.0)).round() ~/ 2) * 2;
      final by = ((th * (cfg.blurYPct.clamp(0, 92) / 100.0)).round() ~/ 2) * 2;
      final bw = ((tw * (cfg.blurWPct.clamp(10, 100 - cfg.blurXPct) / 100.0)).round() ~/ 2) * 2;
      final bh = ((th * (cfg.blurHPct.clamp(5, 60) / 100.0)).round() ~/ 2) * 2;
      if (bx + bw <= tw && by + bh <= th && bw >= 24 && bh >= 20) {
        final rad = cfg.blurStrength.clamp(4, 22).clamp(2, (bh ~/ 4).clamp(2, 22));
        parts.add('${curV}split=2[mb_base][mb_src];[mb_src]crop=$bw:$bh:$bx:$by,boxblur=$rad:2[mb_p];[mb_base][mb_p]overlay=$bx:$by[v_mb]');
        curV = '[v_mb]';
      }
    }

    // 6. Burn HarfBuzz Myanmar Subtitles
    if (cfg.subtitlesEnabled) {
      final assEsc = _escFilterPath(subs.assFile.path);
      final fontEsc = _escFilterPath(fontsDir.path);
      parts.add('${curV}ass=$assEsc:fontsdir=$fontEsc[v_sub]');
      curV = '[v_sub]';
    }

    // Inputs assembly
    final inputArgs = <String>['-i "${meta.path}"'];
    int nextIn = 1;
    int? voIdx;
    if (cfg.studioMode != 'subtitle' && voiceMasterWav != null) {
      inputArgs.add('-i "${voiceMasterWav.path}"');
      voIdx = nextIn++;
    }

    // 7. Custom Channel Logo Overlay
    if (cfg.customLogoEnabled && cfg.customLogoPath != null && await File(cfg.customLogoPath!).exists()) {
      inputArgs.add('-i "${cfg.customLogoPath!}"');
      final logoIdx = nextIn++;
      final frac = switch (cfg.logoSize) { 'small' => 0.11, 'large' => 0.23, _ => 0.16 };
      final lw = ((tw < th ? tw : th) * frac).round().clamp(48, tw ~/ 2);
      final lx = (tw * (cfg.logoXPct.clamp(0, 88) / 100.0)).round();
      final ly = (th * (cfg.logoYPct.clamp(0, 88) / 100.0)).round();
      final op = cfg.logoOpacity.clamp(0.25, 1.0).toStringAsFixed(2);
      parts.add('[$logoIdx:v]scale=$lw:-1,format=rgba,colorchannelmixer=aa=$op[lg];$curV[lg]overlay=x=\'min($lx,W-w)\':y=\'min($ly,H-h)\',format=yuv420p[vout]');
    } else {
      parts.add('${curV}format=yuv420p[vout]');
    }

    // 8. Audio Mix (KOV Smart SFX Ducking OR Mute OR Background Volume OR Original)
    String mapAudio;
    if (voIdx != null) {
      if (meta.hasAudio && cfg.sfxDucking) {
        parts.add(
          '[$voIdx:a]aresample=44100,asplit=2[vo_m][vo_sc];'
          '[0:a]aresample=44100,volume=0.72[og_r];'
          '[og_r][vo_sc]sidechaincompress=threshold=0.025:ratio=9:attack=15:release=320[og_d];'
          '[og_d][vo_m]amix=inputs=2:duration=longest:dropout_transition=2,alimiter=limit=0.95[aout]',
        );
        mapAudio = '-map "[aout]"';
      } else if (meta.hasAudio && cfg.originalAudioVolume > 0.01) {
        final v = cfg.originalAudioVolume.toStringAsFixed(2);
        parts.add('[0:a]volume=$v,aresample=44100[og_a];[$voIdx:a]volume=1.08,aresample=44100[vo_a];[og_a][vo_a]amix=inputs=2:duration=longest,alimiter=limit=0.95[aout]');
        mapAudio = '-map "[aout]"';
      } else {
        mapAudio = '-map $voIdx:a';
      }
    } else {
      mapAudio = meta.hasAudio ? '-map 0:a' : '-an';
    }

    final outDir = await getOutputDir();
    final safeName = projectName.replaceAll(RegExp(r'[^\w\-\u1000-\u109F]+'), '_');
    final stamp = DateTime.now().millisecondsSinceEpoch % 10000;
    final outMp4 = outputMp4Override ?? File('${outDir.path}/RecapFlow_${safeName}_$stamp.mp4');
    final outSrt = outputMp4Override != null
        ? File('${workDir.path}/chunk_subs.srt')
        : File('${outDir.path}/RecapFlow_${safeName}_$stamp.srt');
    await subs.srtFile.copy(outSrt.path);

    final preset = cfg.fastRender ? 'ultrafast' : 'veryfast';
    final crf = cfg.fastRender ? '24' : '21';
    final cmd = '-y ${inputArgs.join(' ')} -filter_complex "${parts.join(';')}" -map "[vout]" $mapAudio -c:v libx264 -preset $preset -crf $crf -threads 0 -c:a aac -b:a 160k -movflags +faststart "${outMp4.path}"';

    final comp = Completer<void>();
    await FFmpegKit.executeAsync(
      cmd,
      (session) async {
        final rc = await session.getReturnCode();
        if (ReturnCode.isSuccess(rc)) {
          comp.complete();
        } else {
          final logs = await session.getOutput();
          comp.completeError(Exception('FFmpeg Render Error: ${(logs ?? '').substring(((logs ?? '').length - 500).clamp(0, (logs ?? '').length))}'));
        }
      },
      null,
      (stats) {
        final ms = stats.getTime();
        if (ms > 0 && finalDur > 0) {
          final frac = ((ms / 1000.0) / finalDur).clamp(0.0, 0.99);
          onProgress?.call(frac, 'ဖုန်း CPU ဖြင့် Render ထုတ်နေပါတယ် (${(frac * 100).round()}%)...');
        }
      },
    );
    await comp.future;
    return (outMp4: outMp4, outSrt: outSrt);
  }

  /// Lossless fast merge of up to 30 video clips directly on phone!
  static Future<File> combineClipsOnDevice(List<File> clips) async {
    final outDir = await getOutputDir();
    final work = await getTemporaryDirectory();
    final listFile = File('${work.path}/rf_concat_${DateTime.now().millisecondsSinceEpoch}.txt');
    await listFile.writeAsString(clips.map((f) => "file '${f.path.replaceAll("'", "'\\''")}'").join('\n'));
    final outMp4 = File('${outDir.path}/RecapFlow_Combined_${DateTime.now().millisecondsSinceEpoch % 10000}.mp4');

    final res = await FFmpegKit.execute('-y -f concat -safe 0 -i "${listFile.path}" -c copy -movflags +faststart "${outMp4.path}"');
    if (!ReturnCode.isSuccess(await res.getReturnCode())) {
      throw Exception('Combine Clips failed (ensure clips have matching format)');
    }
    return outMp4;
  }

  /// Fast stream-copy Episode Splitter directly on phone!
  static Future<List<File>> splitEpisodesOnDevice(File src, int episodeSec) async {
    final meta = await probeVideo(src);
    final outDir = await getOutputDir();
    final parts = <File>[];
    int idx = 1;
    for (double s = 0; s < meta.durationSec - 0.5 && idx <= 30; s += episodeSec) {
      final p = File('${outDir.path}/RecapFlow_Part${idx}_${DateTime.now().millisecondsSinceEpoch % 1000}.mp4');
      final r = await FFmpegKit.execute('-y -ss ${s.toStringAsFixed(2)} -i "${src.path}" -t $episodeSec -c copy -movflags +faststart "${p.path}"');
      if (ReturnCode.isSuccess(await r.getReturnCode()) && await p.exists()) {
        parts.add(p);
      }
      idx++;
    }
    return parts;
  }

  static Future<void> cancelAll() => FFmpegKit.cancel();

  // Helpers
  static (int, int) _targetDims(int sw, int sh, String ratio) => switch (ratio) {
        'tiktok_9_16' => (1080, 1920),
        'youtube_16_9' => (1920, 1080),
        'square_1_1' => (1080, 1080),
        'portrait_4_5' => (1080, 1350),
        'portrait_3_4' => (1080, 1440),
        _ => ((sw ~/ 2) * 2, (sh ~/ 2) * 2),
      };

  static List<(int, int, int, int)> _resolveLogoBoxes(int w, int h, String region, List<DetectedLogo> detected) {
    final boxes = <(double, double, double, double)>[];
    if (region == 'auto') {
      for (final d in detected) {
        boxes.add(((d.xPct - 1.2).clamp(0.5, 95), (d.yPct - 1.2).clamp(0.5, 95), d.wPct + 2.4, d.hPct + 2.4));
      }
    } else if (region == 'top_right') {
      boxes.add((78, 2, 20, 12));
    } else if (region == 'top_left') {
      boxes.add((2, 2, 20, 12));
    } else if (region == 'top_both') {
      boxes.add((2, 2, 20, 12));
      boxes.add((78, 2, 20, 12));
    } else if (region == 'bottom_right') {
      boxes.add((78, 86, 20, 12));
    } else if (region == 'bottom_left') {
      boxes.add((2, 86, 20, 12));
    }
    final px = <(int, int, int, int)>[];
    for (final (xp, yp, wp, hp) in boxes) {
      final x = (w * xp / 100).round().clamp(2, w - 20);
      final y = (h * yp / 100).round().clamp(2, h - 20);
      final bw = (w * wp / 100).round().clamp(16, w - x - 2);
      final bh = (h * hp / 100).round().clamp(16, h - y - 2);
      px.add((x, y, bw, bh));
    }
    return px;
  }

  static String _escFilterPath(String p) => p.replaceAll('\\', '/').replaceAll(':', '\\:').replaceAll("'", "\\'");

  static String _hexToAssBgr(String hex) {
    var h = hex.replaceAll('#', '').trim();
    if (h.length != 6) h = 'FFE233';
    return '&H00${h.substring(4, 6)}${h.substring(2, 4)}${h.substring(0, 2)}'.toUpperCase();
  }

  static String _assTime(double sec) {
    sec = sec.clamp(0, 35999);
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    final s = (sec % 60).floor();
    final cs = (((sec - sec.floor()) * 100).round()).clamp(0, 99);
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}.${cs.toString().padLeft(2, '0')}';
  }

  static String _srtTime(double sec) {
    sec = sec.clamp(0, 35999);
    final h = sec ~/ 3600;
    final m = (sec % 3600) ~/ 60;
    final s = (sec % 60).floor();
    final ms = (((sec - sec.floor()) * 1000).round()).clamp(0, 999);
    return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')},${ms.toString().padLeft(3, '0')}';
  }

  static List<String> _splitBurmese(String text, int maxChars) {
    if (text.length <= maxChars) return [text];
    final out = <String>[];
    var cur = text;
    while (cur.length > maxChars) {
      int cut = -1;
      for (int i = maxChars.clamp(1, cur.length - 1); i >= (maxChars ~/ 2).clamp(6, maxChars); i--) {
        if ('။၊ .,?!'.contains(cur[i])) {
          cut = i + (cur[i] == ' ' ? 0 : 1);
          break;
        }
      }
      if (cut <= 0) cut = maxChars;
      out.add(cur.substring(0, cut).trim());
      cur = cur.substring(cut).trim();
    }
    if (cur.isNotEmpty) out.add(cur);
    return out;
  }
}
