/// Unified API Keys Manager: AssemblyAI + Groq Whisper + Multi-Key Gemini Pool.
library;

import 'package:flutter/material.dart';

import '../main.dart';
import '../models/studio_models.dart';
import '../services/ai_service.dart';
import '../services/storage_service.dart';

class KeysScreen extends StatefulWidget {
  final VoidCallback onKeysChanged;
  const KeysScreen({super.key, required this.onKeysChanged});

  @override
  State<KeysScreen> createState() => _KeysScreenState();
}

class _KeysScreenState extends State<KeysScreen> {
  final _geminiCtrl = TextEditingController();
  final _aaiCtrl = TextEditingController();
  final _groqCtrl = TextEditingController();

  List<ApiKeyEntry> _keys = [];
  String _statusMsg = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final keys = await StorageService.loadGeminiKeys();
    final aai = await StorageService.loadAaiKey();
    final groq = await StorageService.loadGroqKey();
    if (!mounted) return;
    setState(() {
      _keys = keys;
      _aaiCtrl.text = aai;
      _groqCtrl.text = groq;
    });
  }

  Future<void> _addGeminiKey() async {
    final val = _geminiCtrl.text.trim();
    if (val.isEmpty) return;
    if (_keys.any((k) => k.key == val)) {
      setState(() => _statusMsg = '⚠️ ဒီ Gemini Key ထည့်ပြီးသားပါ။');
      return;
    }
    setState(() {
      _busy = true;
      _statusMsg = 'Key စစ်ဆေးနေပါတယ်...';
    });
    final res = await AiService.verifyGeminiKey(val);
    _keys.add(ApiKeyEntry(key: val, status: res.status));
    await StorageService.saveGeminiKeys(_keys);
    _geminiCtrl.clear();
    widget.onKeysChanged();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _statusMsg = res.ok ? '✅ Gemini Key ထည့်သွင်းပြီးပါပြီ!' : '⚠️ ${res.error}';
    });
  }

  Future<void> _checkAll() async {
    if (_keys.isEmpty) return;
    setState(() {
      _busy = true;
      _statusMsg = 'Key အားလုံး စစ်ဆေးနေပါတယ်...';
    });
    for (final k in _keys) {
      final r = await AiService.verifyGeminiKey(k.key);
      k.status = r.status;
    }
    await StorageService.saveGeminiKeys(_keys);
    widget.onKeysChanged();
    if (!mounted) return;
    final ready = _keys.where((k) => k.status == 'ready').length;
    setState(() {
      _busy = false;
      _statusMsg = '✅ စစ်ဆေးပြီးပါပြီ ($ready/${_keys.length} Ready)';
    });
  }

  Future<void> _saveAai() async {
    final k = _aaiCtrl.text.trim();
    if (k.isEmpty) {
      await StorageService.saveAaiKey('');
      setState(() => _statusMsg = 'AssemblyAI Key ဖျက်လိုက်ပါပြီ။');
      return;
    }
    setState(() => _statusMsg = 'AssemblyAI Key စစ်နေပါတယ်...');
    final r = await AiService.verifyAssemblyAi(k);
    if (r.ok) {
      await StorageService.saveAaiKey(k);
      widget.onKeysChanged();
      setState(() => _statusMsg = '✅ AssemblyAI Ready!');
    } else {
      setState(() => _statusMsg = '❌ AssemblyAI: ${r.error}');
    }
  }

  Future<void> _saveGroq() async {
    final k = _groqCtrl.text.trim();
    if (k.isEmpty) {
      await StorageService.saveGroqKey('');
      setState(() => _statusMsg = 'Groq Key ဖျက်လိုက်ပါပြီ။');
      return;
    }
    setState(() => _statusMsg = 'Groq Whisper Key စစ်နေပါတယ်...');
    final r = await AiService.verifyGroq(k);
    if (r.ok) {
      await StorageService.saveGroqKey(k);
      widget.onKeysChanged();
      setState(() => _statusMsg = '✅ Groq Whisper-v3-Turbo Ready!');
    } else {
      setState(() => _statusMsg = '❌ Groq: ${r.error}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready = _keys.where((k) => k.status == 'ready').length;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('🔑 API Keys Hub', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text('Key တွေကို သင့်ဖုန်းထဲမှာပဲ လုံခြုံစွာ သိမ်းထားပါတယ်။', style: TextStyle(fontSize: 12, color: AppColors.muted)),
        const SizedBox(height: 14),
        // Fast Transcribe Card
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('⚡ Fast Transcription (Optional — ၂ နာရီဗီဒီယိုများအတွက်)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _aaiCtrl, obscureText: true, decoration: const InputDecoration(labelText: 'AssemblyAI API Key'))),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _saveAai, child: const Text('Save')),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _groqCtrl, obscureText: true, decoration: const InputDecoration(labelText: 'Groq Whisper Key (gsk_...)'))),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _saveGroq, child: const Text('Save')),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        // Multi-Key Gemini Pool
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Gemini Pool • $ready/${_keys.length} Ready', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  TextButton.icon(onPressed: _busy ? null : _checkAll, icon: const Icon(Icons.refresh, size: 16), label: const Text('Check All')),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: TextField(controller: _geminiCtrl, obscureText: true, decoration: const InputDecoration(hintText: 'AIzaSy... (Google AI Studio Key)'))),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _addGeminiKey,
                    style: FilledButton.styleFrom(backgroundColor: AppColors.cyan, foregroundColor: const Color(0xFF03151D)),
                    child: const Text('Add'),
                  ),
                ],
              ),
              if (_statusMsg.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(_statusMsg, style: const TextStyle(fontSize: 12, color: AppColors.cyan)),
              ],
            ],
          ),
        ),
        const SizedBox(height: 10),
        for (int i = 0; i < _keys.length; i++)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(13)),
            child: ListTile(
              title: Text(_keys[i].masked, style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700)),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Chip(
                    label: Text(_keys[i].status, style: const TextStyle(fontSize: 11)),
                    backgroundColor: _keys[i].status == 'ready' ? AppColors.mint.withValues(alpha: 0.2) : AppColors.danger.withValues(alpha: 0.2),
                    side: BorderSide.none,
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, color: AppColors.muted),
                    onPressed: () async {
                      _keys.removeAt(i);
                      await StorageService.saveGeminiKeys(_keys);
                      widget.onKeysChanged();
                      setState(() {});
                    },
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
