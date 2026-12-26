/// On-Device Pro Tools: Combine Clips (up to 30 lossless), YouTube/TikTok Phone-IP Downloader & Episode Maker.
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../main.dart';
import '../services/downloader_service.dart';
import '../services/ffmpeg_service.dart';

class ToolsScreen extends StatefulWidget {
  const ToolsScreen({super.key});

  @override
  State<ToolsScreen> createState() => _ToolsScreenState();
}

class _ToolsScreenState extends State<ToolsScreen> {
  final _dlUrlCtrl = TextEditingController();
  bool _busy = false;
  String _status = '';
  File? _lastOutput;
  List<File> _splitOutputs = [];
  int _epSec = 60;

  Future<void> _combineClips() async {
    final picked = await FilePicker.pickFiles(type: FileType.video);
    final paths = picked.map((e) => e.path).whereType<String>().toList();
    if (paths.length < 2) {
      setState(() => _status = '⚠️ ပေါင်းမယ့် ဗီဒီယို အနည်းဆုံး ၂ ဖိုင် ရွေးပေးပါ။');
      return;
    }
    final files = paths.take(30).map((p) => File(p)).toList();
    setState(() {
      _busy = true;
      _lastOutput = null;
      _status = '⏳ ဗီဒီယို ${files.length} ဖိုင်ကို Lossless ပေါင်းနေပါတယ်...';
    });
    try {
      final out = await FfmpegService.combineClipsOnDevice(files);
      setState(() {
        _lastOutput = out;
        _status = '✅ ပေါင်းပြီးပါပြီ → ${out.path}';
      });
    } catch (e) {
      setState(() => _status = '❌ $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _downloadLink() async {
    final u = _dlUrlCtrl.text.trim();
    if (u.isEmpty) return;
    setState(() {
      _busy = true;
      _lastOutput = null;
      _status = '⏳ ဖုန်း IP နဲ့ တိုက်ရိုက် ဒေါင်းလုဒ်ဆွဲနေပါတယ်...';
    });
    try {
      final outDir = await FfmpegService.getOutputDir();
      final res = await DownloaderService.downloadLink(
        url: u,
        outDir: outDir,
        onProgress: (_, msg) => mounted ? setState(() => _status = msg) : null,
      );
      final safe = res.title.replaceAll(RegExp(r'[^\w\-\u1000-\u109F]+'), '_');
      final renamed = await res.file.rename('${outDir.path}/RecapFlow_DL_${safe.substring(0, safe.length.clamp(0, 28))}_${DateTime.now().millisecondsSinceEpoch % 1000}.mp4');
      setState(() {
        _lastOutput = renamed;
        _status = '✅ ဒေါင်းပြီးပါပြီ → ${renamed.path}';
      });
    } catch (e) {
      setState(() => _status = '❌ $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _splitEpisodes() async {
    final picked = await FilePicker.pickFile(type: FileType.video);
    if (picked == null || picked.path == null) return;
    setState(() {
      _busy = true;
      _splitOutputs = [];
      _status = '⏳ ဗီဒီယိုကို $_epSec စက္ကန့်စီ အပိုင်းခွဲနေပါတယ်...';
    });
    try {
      final parts = await FfmpegService.splitEpisodesOnDevice(File(picked.path!), _epSec);
      setState(() {
        _splitOutputs = parts;
        _status = '✅ စုစုပေါင်း ${parts.length} ပိုင်း ခွဲထုတ်ပြီးပါပြီ (Download/RecapFlow ထဲသိမ်းထားပါတယ်)';
      });
    } catch (e) {
      setState(() => _status = '❌ $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('🛠️ On-Device Pro Tools', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        if (_status.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: AppColors.surface2, borderRadius: BorderRadius.circular(12)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_status, style: const TextStyle(fontSize: 12.5, color: AppColors.cyan)),
                if (_lastOutput != null) ...[
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(_lastOutput!.path)])),
                    icon: const Icon(Icons.share),
                    label: const Text('Open / Share MP4'),
                  ),
                ],
              ],
            ),
          ),
        // 1. On-Device YouTube & TikTok Downloader
        Container(
          padding: const EdgeInsets.all(14),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('📥 YouTube & TikTok Downloader (Phone IP Direct)', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text('Cloud IP Block မရှိဘဲ YouTube & TikTok (Watermark မပါ) တိုက်ရိုက်ဒေါင်းမယ်', style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
              const SizedBox(height: 10),
              TextField(controller: _dlUrlCtrl, decoration: const InputDecoration(hintText: 'YouTube or TikTok URL...')),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _busy ? null : _downloadLink,
                  style: FilledButton.styleFrom(backgroundColor: AppColors.cyan, foregroundColor: const Color(0xFF03151D)),
                  child: const Text('⬇️ Download MP4 to Phone', style: TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
            ],
          ),
        ),
        // 2. Combine Clips
        Container(
          padding: const EdgeInsets.all(14),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('🎞️ Combine Clips (ဗီဒီယို ၃၀ အထိ အမြန်ပေါင်း)', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              const Text('Re-render မလိုဘဲ CapCut ထက်မြန်အောင် ဖုန်းထဲမှာတင် ပေါင်းပေးပါတယ်', style: TextStyle(fontSize: 11.5, color: AppColors.muted)),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _combineClips,
                  icon: const Icon(Icons.merge_type),
                  label: const Text('Pick 2–30 Clips & Combine'),
                ),
              ),
            ],
          ),
        ),
        // 3. Episode Maker
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('✂️ Episode Maker (အပိုင်းခွဲမယ်)', style: TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                initialValue: _epSec,
                decoration: const InputDecoration(labelText: 'တစ်ပိုင်းစီ အရှည်'),
                items: const [
                  DropdownMenuItem(value: 60, child: Text('60 sec (1 Min TikTok)')),
                  DropdownMenuItem(value: 90, child: Text('90 sec (1.5 Min Reels)')),
                  DropdownMenuItem(value: 180, child: Text('180 sec (3 Min)')),
                  DropdownMenuItem(value: 300, child: Text('300 sec (5 Min)')),
                  DropdownMenuItem(value: 600, child: Text('600 sec (10 Min YouTube)')),
                ],
                onChanged: (v) => setState(() => _epSec = v ?? 60),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : _splitEpisodes,
                  icon: const Icon(Icons.content_cut),
                  label: const Text('Pick Video & Split Episodes'),
                ),
              ),
              for (int i = 0; i < _splitOutputs.length; i++)
                ListTile(
                  dense: true,
                  title: Text('Part ${i + 1}: ${_splitOutputs[i].uri.pathSegments.last}', style: const TextStyle(fontSize: 12)),
                  trailing: IconButton(
                    icon: const Icon(Icons.share, size: 18, color: AppColors.cyan),
                    onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(_splitOutputs[i].path)])),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
