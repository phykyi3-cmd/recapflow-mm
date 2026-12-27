/// Core data models for RecapFlow Studio 3.0 Pro (Android On-Device).
library;

class ApiKeyEntry {
  final String key;
  String status; // ready | cooling | unusable | unknown

  ApiKeyEntry({required this.key, this.status = 'unknown'});

  String get masked => key.length >= 6 ? '••••${key.substring(key.length - 4)}' : '••••';

  Map<String, dynamic> toJson() => {'key': key, 'status': status};

  factory ApiKeyEntry.fromJson(Map<String, dynamic> m) => ApiKeyEntry(
        key: (m['key'] ?? '').toString(),
        status: (m['status'] ?? 'unknown').toString(),
      );
}

class VoiceItem {
  final String id;
  final String name;
  final String subtitle;
  final String gender; // male | female
  final String badge; // Native | Gemini AI

  const VoiceItem({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.gender,
    required this.badge,
  });
}

const List<VoiceItem> kVoiceCatalog = [
  VoiceItem(
    id: 'edge:my-MM-ThihaNeural',
    name: 'ကိုအာကာ',
    subtitle: 'Male • Native Myanmar (Unlimited)',
    gender: 'male',
    badge: 'Native',
  ),
  VoiceItem(
    id: 'edge:my-MM-NilarNeural',
    name: 'မအိမ့်ချမ်း',
    subtitle: 'Female • Native Myanmar (Unlimited)',
    gender: 'female',
    badge: 'Native',
  ),
  VoiceItem(
    id: 'gemini:Puck',
    name: 'ကိုမင်းခန့် (Puck)',
    subtitle: 'Male • Energetic Movie Recap',
    gender: 'male',
    badge: 'Gemini AI',
  ),
  VoiceItem(
    id: 'gemini:Charon',
    name: 'ဦးကျော်ဇင် (Charon)',
    subtitle: 'Male • Deep Suspense Narrator',
    gender: 'male',
    badge: 'Gemini AI',
  ),
  VoiceItem(
    id: 'gemini:Fenrir',
    name: 'ကိုသက်ပိုင် (Fenrir)',
    subtitle: 'Male • Action & Intense Drama',
    gender: 'male',
    badge: 'Gemini AI',
  ),
  VoiceItem(
    id: 'gemini:Kore',
    name: 'မနှင်းဝေ (Kore)',
    subtitle: 'Female • Clear Storyteller',
    gender: 'female',
    badge: 'Gemini AI',
  ),
  VoiceItem(
    id: 'gemini:Aoede',
    name: 'မရွှေရည် (Aoede)',
    subtitle: 'Female • Warm & Friendly',
    gender: 'female',
    badge: 'Gemini AI',
  ),
  VoiceItem(
    id: 'gemini:Sulafat',
    name: 'မမေသက် (Sulafat)',
    subtitle: 'Female • Soft Cinema Narrator',
    gender: 'female',
    badge: 'Gemini AI',
  ),
];

class VideoMeta {
  final String path;
  final String title;
  final double durationSec;
  final int width;
  final int height;
  final double sizeMb;
  final bool hasAudio;

  const VideoMeta({
    required this.path,
    required this.title,
    required this.durationSec,
    required this.width,
    required this.height,
    required this.sizeMb,
    required this.hasAudio,
  });
}

class ScriptSegment {
  int id;
  double startSec;
  double endSec;
  String originalText;
  String burmeseText;
  String deliveryStyle;

  ScriptSegment({
    required this.id,
    required this.startSec,
    required this.endSec,
    this.originalText = '',
    required this.burmeseText,
    this.deliveryStyle = 'Engaging Myanmar movie recap narrator',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'start_sec': startSec,
        'end_sec': endSec,
        'original_text': originalText,
        'burmese_text': burmeseText,
        'delivery_style': deliveryStyle,
      };
}

class DetectedLogo {
  final String label;
  final double xPct;
  final double yPct;
  final double wPct;
  final double hPct;

  const DetectedLogo({
    required this.label,
    required this.xPct,
    required this.yPct,
    required this.wPct,
    required this.hPct,
  });
}

class DetectedSubBand {
  final bool hasBurnedSubs;
  final double yPct;
  final double hPct;

  const DetectedSubBand({
    this.hasBurnedSubs = false,
    this.yPct = 82.0,
    this.hPct = 13.0,
  });
}

class AnalysisResult {
  final String titleMm;
  final String summaryMm;
  final String detectedLanguage;
  final String engineUsed;
  final List<ScriptSegment> segments;
  final List<DetectedLogo> detectedLogos;
  final DetectedSubBand subBand;

  const AnalysisResult({
    required this.titleMm,
    required this.summaryMm,
    required this.detectedLanguage,
    required this.engineUsed,
    required this.segments,
    this.detectedLogos = const [],
    this.subBand = const DetectedSubBand(),
  });
}

class StudioRenderSettings {
  String studioMode = 'retell'; // retell | translate | subtitle
  String transcribeEngine = 'auto'; // auto | groq | assemblyai | gemini
  String scriptEngine = 'auto'; // auto (Gemini → Groq → OpenRouter) | gemini | groq | openrouter
  String targetLanguage = 'myanmar'; // myanmar | english | thai
  String tone = 'viral_recap';
  String customInstruction = '';
  bool reviewScriptFirst = false;
  bool smartRecapTrim = true; // Trim boring filler scenes automatically in Recap mode!
  bool turboChunkPipeline = true; // Split 10+ min videos into 10-min parallel pipelined chunks!

  String voiceSpec = 'gemini:Puck'; // Default: Expressive Human-Emotion Google AI Studio Voice!
  double voiceSpeed = 1.08;
  int voicePitchHz = 0;
  bool pauseBetweenLines = true;
  bool sfxDucking = false;
  double originalAudioVolume = 0.04;

  String aspectRatio = 'original'; // original | tiktok_9_16 | youtube_16_9 | square_1_1 | portrait_4_5 | portrait_3_4
  String ratioFitMode = 'fill'; // fill (full edge-to-edge crop) | blur (cinematic blurred bg)
  double videoZoom = 1.0;
  String videoLook = 'none'; // none | copyright_safe | cinema | vivid | moody
  bool mirrorVideo = false;
  bool fastRender = true;

  bool autoClean = true;
  bool removeLogo = true;
  String logoRegion = 'auto';
  bool manualBlur = false;
  double blurXPct = 5.0;
  double blurYPct = 78.0;
  double blurWPct = 90.0;
  double blurHPct = 14.0;
  int blurStrength = 14;

  bool subtitlesEnabled = true;
  bool subtitleBlackBox = false;
  String chunkMode = 'short'; // short | whole
  int subSizePct = 100;
  double subYPct = 86.0;
  String subColorHex = '#FFE233';
  String? customFontPath;
  String customFontName = 'Noto Sans Myanmar';

  bool customLogoEnabled = false;
  String? customLogoPath;
  double logoXPct = 74.0;
  double logoYPct = 5.0;
  String logoSize = 'medium'; // small | medium | large
  double logoOpacity = 0.90;
}

class LicenseInfo {
  final bool valid;
  final String tier; // vip | basic
  final int daysLeft;
  final bool gateEnabled;
  final int maxDurationSec;
  final String message;

  const LicenseInfo({
    this.valid = true,
    this.tier = 'vip',
    this.daysLeft = 999,
    this.gateEnabled = false,
    this.maxDurationSec = 12600,
    this.message = 'Free Open Access',
  });
}
