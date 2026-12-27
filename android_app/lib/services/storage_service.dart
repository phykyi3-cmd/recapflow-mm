/// Local SharedPreferences persistence + Cloud VIP License / KBZPay Backend Sync.
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/studio_models.dart';

const String kCloudApiBase = 'https://recapflow-mm.onrender.com';

class StorageService {
  static const _kGeminiKeys = 'rf_gemini_keys_v3';
  static const _kVoiceTtsKey = 'rf_voice_tts_key';
  static const _kOpenRouterKey = 'rf_openrouter_key';
  static const _kAaiKey = 'rf_aai_key';
  static const _kGroqKey = 'rf_groq_key';
  static const _kLicense = 'rf_license_code';

  static Future<List<ApiKeyEntry>> loadGeminiKeys() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kGeminiKeys);
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list.map((e) => ApiKeyEntry.fromJson(Map<String, dynamic>.from(e))).where((e) => e.key.isNotEmpty).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> saveGeminiKeys(List<ApiKeyEntry> keys) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kGeminiKeys, jsonEncode(keys.map((e) => e.toJson()).toList()));
  }

  static Future<String> loadVoiceTtsKey() async => (await SharedPreferences.getInstance()).getString(_kVoiceTtsKey) ?? '';
  static Future<void> saveVoiceTtsKey(String val) async => (await SharedPreferences.getInstance()).setString(_kVoiceTtsKey, val.trim());

  static Future<String> loadOpenRouterKey() async => (await SharedPreferences.getInstance()).getString(_kOpenRouterKey) ?? '';
  static Future<void> saveOpenRouterKey(String val) async => (await SharedPreferences.getInstance()).setString(_kOpenRouterKey, val.trim());

  static Future<String> loadAaiKey() async => (await SharedPreferences.getInstance()).getString(_kAaiKey) ?? '';
  static Future<void> saveAaiKey(String val) async => (await SharedPreferences.getInstance()).setString(_kAaiKey, val.trim());

  static Future<String> loadGroqKey() async => (await SharedPreferences.getInstance()).getString(_kGroqKey) ?? '';
  static Future<void> saveGroqKey(String val) async => (await SharedPreferences.getInstance()).setString(_kGroqKey, val.trim());

  static Future<String> loadLicenseCode() async => (await SharedPreferences.getInstance()).getString(_kLicense) ?? '';
  static Future<void> saveLicenseCode(String val) async => (await SharedPreferences.getInstance()).setString(_kLicense, val.trim().toUpperCase());

  static Future<LicenseInfo> checkLicenseStatus(String code) async {
    try {
      final r = await http
          .post(
            Uri.parse('$kCloudApiBase/api/license/status'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'code': code}),
          )
          .timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) {
        final d = jsonDecode(r.body) as Map<String, dynamic>;
        return LicenseInfo(
          valid: d['valid'] == true,
          tier: (d['tier'] ?? 'vip').toString(),
          daysLeft: (d['days_left'] ?? 0) as int,
          gateEnabled: d['gate_enabled'] == true,
          maxDurationSec: (d['max_duration_sec'] ?? 12600) as int,
          message: (d['message'] ?? '').toString(),
        );
      }
    } catch (_) {}
    return const LicenseInfo();
  }

  static Future<Map<String, dynamic>> activateLicense(String code) async {
    final r = await http
        .post(
          Uri.parse('$kCloudApiBase/api/license/activate'),
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'code': code.trim().toUpperCase()}),
        )
        .timeout(const Duration(seconds: 20));
    final d = jsonDecode(r.body) as Map<String, dynamic>;
    if (r.statusCode != 200) {
      throw Exception(d['detail'] ?? 'License Key မမှန်ပါ။');
    }
    await saveLicenseCode(code.trim().toUpperCase());
    return d;
  }

  static Future<Map<String, dynamic>> fetchCloudConfig() async {
    try {
      final r = await http.get(Uri.parse('$kCloudApiBase/api/config')).timeout(const Duration(seconds: 15));
      if (r.statusCode == 200) return jsonDecode(r.body) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  static Future<Map<String, dynamic>> submitVipPayment({
    required String licenseCode,
    required String planId,
    required String paymentMethod,
    required String payerName,
    File? screenshotFile,
  }) async {
    final req = http.MultipartRequest('POST', Uri.parse('$kCloudApiBase/api/support/submit'));
    req.fields['license_code'] = licenseCode;
    req.fields['plan_id'] = planId;
    req.fields['payment_method'] = paymentMethod;
    req.fields['payer_name'] = payerName;
    if (screenshotFile != null && await screenshotFile.exists()) {
      req.files.add(await http.MultipartFile.fromPath('screenshot', screenshotFile.path));
    }
    final streamed = await req.send().timeout(const Duration(seconds: 45));
    final body = await streamed.stream.bytesToString();
    final data = jsonDecode(body) as Map<String, dynamic>;
    if (streamed.statusCode != 200) {
      throw Exception(data['detail'] ?? 'Payment submit failed');
    }
    if ((data['license_code'] ?? '').toString().isNotEmpty) {
      await saveLicenseCode(data['license_code'].toString());
    }
    return data;
  }
}
