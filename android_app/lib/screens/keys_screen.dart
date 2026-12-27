/// Unified API Keys Manager: 1-Tap Official Key Links + Paste + AssemblyAI + Groq + Multi-Key Gemini Pool.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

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
  final _gmailCtrl = TextEditingController();
  final _voiceKeyCtrl = TextEditingController();
  final _openRouterCtrl = TextEditingController();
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

  @override
  void dispose() {
    _geminiCtrl.dispose();
    _gmailCtrl.dispose();
    _voiceKeyCtrl.dispose();
    _openRouterCtrl.dispose();
    _aaiCtrl.dispose();
    _groqCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final keys = await StorageService.loadGeminiKeys();
    final voiceKey = await StorageService.loadVoiceTtsKey();
    final orKey = await StorageService.loadOpenRouterKey();
    final aai = await StorageService.loadAaiKey();
    final groq = await StorageService.loadGroqKey();
    if (!mounted) return;
    setState(() {
      _keys = keys;
      _voiceKeyCtrl.text = voiceKey;
      _openRouterCtrl.text = orKey;
      _aaiCtrl.text = aai;
      _groqCtrl.text = groq;
    });
  }

  Future<void> _openUrl(String rawUrl) async {
    final uri = Uri.parse(rawUrl);
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      await launchUrl(uri, mode: LaunchMode.platformDefault);
    }
  }

  Future<void> _openGeminiStudio() async {
    final email = _gmailCtrl.text.trim();
    const target = 'https://aistudio.google.com/app/apikey';
    if (email.isNotEmpty && email.contains('@')) {
      final url =
          'https://accounts.google.com/AccountChooser?Email=${Uri.encodeComponent(email)}&continue=${Uri.encodeComponent(target)}';
      await _openUrl(url);
    } else {
      await _openUrl(target);
    }
  }

  Future<void> _pasteInto(TextEditingController ctrl) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      if (!mounted) return;
      setState(() => _statusMsg = '⚠️ Clipboard ထဲမှာ Copy ကူးထားတာ မရှိသေးပါ။');
      return;
    }
    ctrl.text = text;
    if (!mounted) return;
    setState(() => _statusMsg = '📋 Paste ထည့်ပြီးပါပြီ — Save / Add နှိပ်ပါ။');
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

  Future<void> _saveVoiceKey() async {
    final k = _voiceKeyCtrl.text.trim();
    if (k.isEmpty) {
      await StorageService.saveVoiceTtsKey('');
      setState(() => _statusMsg = 'Dedicated Voice Key ဖျက်လိုက်ပါပြီ (Gemini Pool ကို အလိုအလျောက် သုံးပါမယ်)။');
      return;
    }
    setState(() => _statusMsg = 'Google AI Studio Voice Key စစ်နေပါတယ်...');
    final r = await AiService.verifyGeminiKey(k);
    if (r.ok) {
      await StorageService.saveVoiceTtsKey(k);
      widget.onKeysChanged();
      setState(() => _statusMsg = '✅ Dedicated Google AI Studio Voice Key Ready!');
    } else {
      setState(() => _statusMsg = '❌ Voice Key: ${r.error}');
    }
  }

  Future<void> _saveOpenRouter() async {
    final k = _openRouterCtrl.text.trim();
    if (k.isEmpty) {
      await StorageService.saveOpenRouterKey('');
      setState(() => _statusMsg = 'OpenRouter Key ဖျက်လိုက်ပါပြီ။');
      return;
    }
    setState(() => _statusMsg = 'OpenRouter Free Key စစ်နေပါတယ်...');
    final r = await AiService.verifyOpenRouter(k);
    if (r.ok) {
      await StorageService.saveOpenRouterKey(k);
      widget.onKeysChanged();
      setState(() => _statusMsg = '✅ OpenRouter Free Script Engine Ready!');
    } else {
      setState(() => _statusMsg = '❌ OpenRouter: ${r.error}');
    }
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

  Widget _getKeyPill({
    required String label,
    required VoidCallback onTap,
    Color color = AppColors.cyan,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.open_in_new_rounded, size: 13, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: color),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = _keys.where((k) => k.status == 'ready').length;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('🔑 API Keys Hub', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 4),
        const Text(
          'အောက်က "Key သွားယူမယ်" ခလုတ်ကို တစ်ချက်နှိပ်ပြီး Key ကူးယူကာ Paste ထည့်နိုင်ပါတယ်။',
          style: TextStyle(fontSize: 12, color: AppColors.muted),
        ),
        const SizedBox(height: 14),

        // 1. Multi-Key Gemini Pool (Primary — put first for easiest onboarding!)
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.cyan.withValues(alpha: 0.25)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('✨ Gemini Pool • $ready/${_keys.length} Ready',
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  TextButton.icon(
                    onPressed: _busy ? null : _checkAll,
                    icon: const Icon(Icons.refresh, size: 16),
                    label: const Text('Check All'),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'မရှိမဖြစ်လိုအပ် (100% Free) — နှိပ်လိုက်တာနဲ့ Google AI Studio API Key နေရာ တိုက်ရိုက်ရောက်ပါမယ်။',
                style: TextStyle(fontSize: 11.5, color: AppColors.muted),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _gmailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  hintText: 'Gmail (Optional — ဥပမာ name@gmail.com)',
                  prefixIcon: Icon(Icons.mail_outline_rounded, size: 18),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _openGeminiStudio,
                  icon: const Icon(Icons.open_in_new_rounded, size: 17, color: AppColors.cyan),
                  label: const Text('🔑 Gemini API Key တိုက်ရိုက်သွားယူမယ် (Google AI Studio)'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.cyan,
                    side: BorderSide(color: AppColors.cyan.withValues(alpha: 0.55)),
                    padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 12),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _geminiCtrl,
                      obscureText: true,
                      decoration: InputDecoration(
                        hintText: 'AIzaSy... (Paste Key)',
                        suffixIcon: IconButton(
                          tooltip: 'Paste',
                          icon: const Icon(Icons.content_paste_rounded, size: 18, color: AppColors.cyan),
                          onPressed: () => _pasteInto(_geminiCtrl),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _addGeminiKey,
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.cyan,
                      foregroundColor: const Color(0xFF03151D),
                    ),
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
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(13),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                title: Text(_keys[i].masked, style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700)),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Chip(
                      label: Text(_keys[i].status, style: const TextStyle(fontSize: 11)),
                      backgroundColor: _keys[i].status == 'ready'
                          ? AppColors.mint.withValues(alpha: 0.2)
                          : AppColors.danger.withValues(alpha: 0.2),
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
          ),

        const SizedBox(height: 8),

        // 2. Dedicated Google AI Studio Voice Key (Optional — runs Voice in parallel while Script runs on Pool/Groq/OpenRouter!)
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppColors.mint.withValues(alpha: 0.25)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Expanded(
                    child: Text(
                      '🎙 Dedicated Voice Key (Google AI Studio)',
                      style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                    ),
                  ),
                  _getKeyPill(
                    label: 'Voice Key ယူမယ်',
                    color: AppColors.mint,
                    onTap: _openGeminiStudio,
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Optional — တခြား Gmail က Google AI Studio Key သီးသန့်ထည့်ထားရင် Script နဲ့ Human Voice တပြိုင်တည်း Run နိုင်ပါတယ် (မထည့်ရင် Gemini Pool ကိုပဲ သုံးပါမယ်)။',
                style: TextStyle(fontSize: 11.5, color: AppColors.muted),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _voiceKeyCtrl,
                      obscureText: true,
                      decoration: InputDecoration(
                        hintText: 'AIzaSy... (Dedicated Voice Key)',
                        suffixIcon: IconButton(
                          tooltip: 'Paste',
                          icon: const Icon(Icons.content_paste_rounded, size: 18, color: AppColors.mint),
                          onPressed: () => _pasteInto(_voiceKeyCtrl),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _saveVoiceKey, child: const Text('Save')),
                ],
              ),
            ],
          ),
        ),

        const SizedBox(height: 10),

        // 3. Free Script & Fast Transcription Engines (Groq + OpenRouter + AssemblyAI)
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '⚡ Free Script & Fast Transcription Engines',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
              ),
              const SizedBox(height: 4),
              const Text(
                'Groq သို့မဟုတ် OpenRouter (100% Free) ထည့်ထားရင် Script ကို အခမဲ့အမြန်ရေးပေးပြီး Google AI Studio Key ကို Human Voice အတွက်ပဲ ချွေတာသုံးနိုင်ပါတယ်။',
                style: TextStyle(fontSize: 11.5, color: AppColors.muted),
              ),
              const SizedBox(height: 12),

              // Groq Whisper + Free Script LLM
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Groq (Free Transcribe + Free Script)',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  _getKeyPill(
                    label: 'Free Key ယူမယ်',
                    color: AppColors.mint,
                    onTap: () => _openUrl('https://console.groq.com/keys'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _groqCtrl,
                      obscureText: true,
                      decoration: InputDecoration(
                        hintText: 'gsk_... (Groq API Key)',
                        suffixIcon: IconButton(
                          tooltip: 'Paste',
                          icon: const Icon(Icons.content_paste_rounded, size: 18, color: AppColors.mint),
                          onPressed: () => _pasteInto(_groqCtrl),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _saveGroq, child: const Text('Save')),
                ],
              ),
              const SizedBox(height: 14),

              // OpenRouter 100% Free Script Models (Qwen / DeepSeek / Llama 4 / Gemma)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('OpenRouter Free Script (Qwen/Llama4)',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  _getKeyPill(
                    label: 'Free Key ယူမယ်',
                    color: AppColors.cyan,
                    onTap: () => _openUrl('https://openrouter.ai/keys'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _openRouterCtrl,
                      obscureText: true,
                      decoration: InputDecoration(
                        hintText: 'sk-or-... (OpenRouter Key)',
                        suffixIcon: IconButton(
                          tooltip: 'Paste',
                          icon: const Icon(Icons.content_paste_rounded, size: 18, color: AppColors.cyan),
                          onPressed: () => _pasteInto(_openRouterCtrl),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _saveOpenRouter, child: const Text('Save')),
                ],
              ),
              const SizedBox(height: 14),

              // AssemblyAI
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('AssemblyAI (၂–၃ နာရီ ရုပ်ရှင်ရှည်)',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                  _getKeyPill(
                    label: 'Key သွားယူမယ်',
                    color: AppColors.cyan,
                    onTap: () => _openUrl('https://www.assemblyai.com/dashboard/signup'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _aaiCtrl,
                      obscureText: true,
                      decoration: InputDecoration(
                        hintText: 'AssemblyAI API Key',
                        suffixIcon: IconButton(
                          tooltip: 'Paste',
                          icon: const Icon(Icons.content_paste_rounded, size: 18, color: AppColors.cyan),
                          onPressed: () => _pasteInto(_aaiCtrl),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _saveAai, child: const Text('Save')),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
