/// VIP Supporter, License Key Activation & KBZPay / WavePay / AYAPay Screenshot Submit Screen.
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../main.dart';
import '../models/studio_models.dart';
import '../services/storage_service.dart';

class VipScreen extends StatefulWidget {
  final VoidCallback onLicenseChanged;
  const VipScreen({super.key, required this.onLicenseChanged});

  @override
  State<VipScreen> createState() => _VipScreenState();
}

class _VipScreenState extends State<VipScreen> {
  final _keyCtrl = TextEditingController();
  final _payerCtrl = TextEditingController();
  LicenseInfo _info = const LicenseInfo();
  Map<String, dynamic> _payInfo = {};
  String _planId = '1m';
  String _method = 'KBZPay';
  File? _slipFile;
  String _msg = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final code = await StorageService.loadLicenseCode();
    _keyCtrl.text = code;
    final info = await StorageService.checkLicenseStatus(code);
    final cfg = await StorageService.fetchCloudConfig();
    if (!mounted) return;
    setState(() {
      _info = info;
      _payInfo = Map<String, dynamic>.from(cfg['payment_info'] ?? {});
    });
  }

  Future<void> _activate() async {
    final c = _keyCtrl.text.trim();
    if (c.isEmpty) return;
    setState(() {
      _busy = true;
      _msg = 'License Key စစ်ဆေးနေပါတယ်...';
    });
    try {
      await StorageService.activateLicense(c);
      await _load();
      widget.onLicenseChanged();
      setState(() => _msg = '✅ License Key Activated!');
    } catch (e) {
      setState(() => _msg = '❌ $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  Future<void> _submitPayment() async {
    setState(() {
      _busy = true;
      _msg = 'ငွေလွှဲစာရင်း တင်သွင်းနေပါတယ်...';
    });
    try {
      final res = await StorageService.submitVipPayment(
        licenseCode: _keyCtrl.text.trim(),
        planId: _planId,
        paymentMethod: _method,
        payerName: _payerCtrl.text.trim(),
        screenshotFile: _slipFile,
      );
      _keyCtrl.text = (res['license_code'] ?? '').toString();
      widget.onLicenseChanged();
      setState(() => _msg = '✅ တင်သွင်းပြီးပါပြီ! သင့် License Key: ${res['license_code']} ကို သိမ်းထားပါ — Admin Approve လုပ်တာနဲ့ VIP ရက် တိုးသွားပါမယ်။');
    } catch (e) {
      setState(() => _msg = '❌ $e');
    } finally {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text('💎 VIP Supporter & License', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${_info.tier == 'vip' ? '👑' : '🆓'} ${_info.message}', style: const TextStyle(color: AppColors.mint, fontWeight: FontWeight.w700)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(child: TextField(controller: _keyCtrl, decoration: const InputDecoration(hintText: 'FREE-XXXXXX / VIP-XXXXXX'))),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: _busy ? null : _activate, child: const Text('Activate')),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(color: AppColors.surface, borderRadius: BorderRadius.circular(16)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('VIP Supporter — ၅,၀၀၀ ကျပ် / လ (ကြော်ငြာမပါ)', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: AppColors.bg, borderRadius: BorderRadius.circular(10)),
                child: Text(
                  'KBZPay: ${_payInfo['kbzpay'] ?? '-'}\nWavePay: ${_payInfo['wavepay'] ?? '-'}\nAYAPay: ${_payInfo['ayapay'] ?? '-'}',
                  style: const TextStyle(fontSize: 12, color: AppColors.muted),
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _planId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Plan ရွေးပါ'),
                items: const [
                  DropdownMenuItem(value: '1m', child: Text('1 Month — 5,000 MMK', overflow: TextOverflow.ellipsis)),
                  DropdownMenuItem(value: '6m', child: Text('6 Months (+15d) — 30,000 MMK', overflow: TextOverflow.ellipsis)),
                  DropdownMenuItem(value: '12m', child: Text('12 Months (+30d) — 60,000 MMK', overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => setState(() => _planId = v ?? '1m'),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                initialValue: _method,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'ငွေလွှဲနည်း'),
                items: const [
                  DropdownMenuItem(value: 'KBZPay', child: Text('KBZPay')),
                  DropdownMenuItem(value: 'WavePay', child: Text('WavePay')),
                  DropdownMenuItem(value: 'AYAPay', child: Text('AYAPay')),
                ],
                onChanged: (v) => setState(() => _method = v ?? 'KBZPay'),
              ),
              const SizedBox(height: 10),
              TextField(controller: _payerCtrl, decoration: const InputDecoration(labelText: 'ငွေလွှဲသူ အမည် / @telegram')),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: () async {
                  final res = await FilePicker.pickFile(type: FileType.image);
                  if (res != null && res.path != null) {
                    setState(() => _slipFile = File(res.path!));
                  }
                },
                icon: const Icon(Icons.image_outlined),
                label: Text(_slipFile == null ? 'ငွေလွှဲ Screenshot ရွေးပါ' : '✅ ${_slipFile!.uri.pathSegments.last}'),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: _busy ? null : _submitPayment,
                  style: FilledButton.styleFrom(backgroundColor: AppColors.cyan, foregroundColor: const Color(0xFF03151D), padding: const EdgeInsets.symmetric(vertical: 14)),
                  child: const Text('💎 Submit VIP Payment', style: TextStyle(fontWeight: FontWeight.w800)),
                ),
              ),
              if (_msg.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(_msg, style: const TextStyle(fontSize: 12, color: AppColors.cyan)),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
