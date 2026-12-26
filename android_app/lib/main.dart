/// RecapFlow Studio 3.0 Pro — On-Device Android App (Midnight Sapphire + Cyan/Mint Theme).
library;

import 'package:flutter/material.dart';

import 'models/studio_models.dart';
import 'screens/keys_screen.dart';
import 'screens/studio_screen.dart';
import 'screens/tools_screen.dart';
import 'screens/vip_screen.dart';
import 'services/storage_service.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const RecapFlowApp());
}

class AppColors {
  static const bg = Color(0xFF060A13);
  static const surface = Color(0xFF0D1424);
  static const surface2 = Color(0xFF131D33);
  static const cyan = Color(0xFF22D3EE);
  static const teal = Color(0xFF06B6D4);
  static const mint = Color(0xFF10B981);
  static const text = Color(0xFFF0F6FC);
  static const muted = Color(0xFF8EA3C1);
  static const danger = Color(0xFFF43F5E);
  static const warn = Color(0xFFFBBF24);
}

class RecapFlowApp extends StatelessWidget {
  const RecapFlowApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'RecapFlow Studio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: AppColors.bg,
        fontFamily: 'Roboto',
        fontFamilyFallback: const ['NotoSansMyanmar'],
        colorScheme: const ColorScheme.dark(
          primary: AppColors.cyan,
          secondary: AppColors.mint,
          surface: AppColors.surface,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: AppColors.bg,
          foregroundColor: AppColors.text,
          elevation: 0,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: AppColors.surface2,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: BorderSide(color: AppColors.cyan.withValues(alpha: 0.16)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(13),
            borderSide: const BorderSide(color: AppColors.cyan),
          ),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
      ),
      home: const HomeShell(),
    );
  }
}

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;
  int _readyKeys = 0;
  LicenseInfo _license = const LicenseInfo();
  String _announcement = 'On-Device FFmpeg • YouTube & TikTok Phone IP • 3.5 Hr Movies • Multi-Key Gemini Pool!';

  @override
  void initState() {
    super.initState();
    _refreshStatus();
  }

  Future<void> _refreshStatus() async {
    final keys = await StorageService.loadGeminiKeys();
    final licCode = await StorageService.loadLicenseCode();
    final lic = await StorageService.checkLicenseStatus(licCode);
    final cfg = await StorageService.fetchCloudConfig();
    if (!mounted) return;
    setState(() {
      _readyKeys = keys.where((k) => k.status == 'ready').length;
      _license = lic;
      final ann = (cfg['announcement'] ?? '').toString().trim();
      if (ann.isNotEmpty) _announcement = ann;
    });
  }

  @override
  Widget build(BuildContext context) {
    final screens = [
      _buildHomeHub(),
      StudioScreen(onStatusChanged: _refreshStatus),
      const ToolsScreen(),
      KeysScreen(onKeysChanged: _refreshStatus),
      VipScreen(onLicenseChanged: _refreshStatus),
    ];

    return Scaffold(
      body: SafeArea(child: IndexedStack(index: _tab, children: screens)),
      bottomNavigationBar: NavigationBar(
        backgroundColor: const Color(0xFF090E1A),
        indicatorColor: AppColors.cyan.withValues(alpha: 0.18),
        selectedIndex: _tab,
        onDestinationSelected: (i) {
          setState(() => _tab = i);
          if (i == 0) _refreshStatus();
        },
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home, color: AppColors.cyan), label: 'Home'),
          NavigationDestination(icon: Icon(Icons.movie_creation_outlined), selectedIcon: Icon(Icons.movie_creation, color: AppColors.cyan), label: 'Create'),
          NavigationDestination(icon: Icon(Icons.handyman_outlined), selectedIcon: Icon(Icons.handyman, color: AppColors.cyan), label: 'Tools'),
          NavigationDestination(icon: Icon(Icons.key_outlined), selectedIcon: Icon(Icons.key, color: AppColors.cyan), label: 'Keys'),
          NavigationDestination(icon: Icon(Icons.workspace_premium_outlined), selectedIcon: Icon(Icons.workspace_premium, color: AppColors.mint), label: 'VIP'),
        ],
      ),
    );
  }

  Widget _buildHomeHub() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                gradient: const LinearGradient(colors: [AppColors.teal, AppColors.mint]),
              ),
              child: const Icon(Icons.play_arrow_rounded, color: Color(0xFF03151D), size: 28),
            ),
            const SizedBox(width: 10),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('RecapFlow Studio', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
                  Text('On-Device Android • PRO 3.0', style: TextStyle(fontSize: 11, color: AppColors.muted)),
                ],
              ),
            ),
            ActionChip(
              backgroundColor: _readyKeys > 0 ? AppColors.mint.withValues(alpha: 0.16) : AppColors.warn.withValues(alpha: 0.16),
              side: BorderSide.none,
              label: Text(
                _readyKeys > 0 ? '🔑 $_readyKeys Ready' : '🔑 Add Key',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: _readyKeys > 0 ? AppColors.mint : AppColors.warn),
              ),
              onPressed: () => setState(() => _tab = 3),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            gradient: LinearGradient(
              colors: [AppColors.teal.withValues(alpha: 0.24), AppColors.mint.withValues(alpha: 0.14)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            border: Border.all(color: AppColors.cyan.withValues(alpha: 0.3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('⚡ PROCESSED ON YOUR PHONE', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AppColors.cyan)),
              const SizedBox(height: 6),
              const Text('YouTube & TikTok ဗီဒီယိုများကို ဖုန်းထဲမှာတင် မြန်မာအသံ Recap & စာတန်း ထုတ်ပါ', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800, height: 1.35)),
              const SizedBox(height: 6),
              Text(_announcement, style: const TextStyle(fontSize: 12, color: Color(0xFFC2D4EB))),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: const [
                  _MiniChip('📱 On-Device FFmpeg'),
                  _MiniChip('▶️ YouTube Direct'),
                  _MiniChip('✨ AI Auto-Clean'),
                  _MiniChip('🔊 KOV SFX'),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _actionTile(
          featured: true,
          icon: Icons.movie_filter_rounded,
          title: 'Create Dubbing / Movie Recap',
          subtitle: 'YouTube, TikTok သို့မဟုတ် ဖုန်းဗီဒီယိုမှ Retell / Translate / Subtitle ဖန်တီးမယ်',
          onTap: () => setState(() => _tab = 1),
        ),
        _actionTile(
          icon: Icons.merge_type_rounded,
          title: 'Combine Clips & Episode Maker',
          subtitle: 'ဗီဒီယို ၃၀ အထိ Lossless ပေါင်းမယ် • YouTube/TikTok ဒေါင်းမယ် • အပိုင်းခွဲမယ်',
          onTap: () => setState(() => _tab = 2),
        ),
        _actionTile(
          icon: Icons.vpn_key_rounded,
          title: 'API Keys Hub (AssemblyAI • Groq • Gemini)',
          subtitle: 'Gemini Key အများကြီး ပေါင်းထည့်ပြီး Auto-Rotate သုံးနိုင်ပါတယ်',
          onTap: () => setState(() => _tab = 3),
        ),
        _actionTile(
          icon: Icons.workspace_premium_rounded,
          title: 'VIP Supporter & License Key',
          subtitle: _license.message,
          onTap: () => setState(() => _tab = 4),
        ),
      ],
    );
  }

  Widget _actionTile({
    bool featured = false,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: featured ? AppColors.teal.withValues(alpha: 0.14) : AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: featured ? AppColors.cyan.withValues(alpha: 0.4) : Colors.white.withValues(alpha: 0.08)),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          leading: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              gradient: featured ? const LinearGradient(colors: [AppColors.teal, AppColors.mint]) : null,
              color: featured ? null : AppColors.surface2,
            ),
            child: Icon(icon, color: featured ? const Color(0xFF03151D) : AppColors.cyan),
          ),
          title: Text(title, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700)),
          subtitle: Text(subtitle, style: const TextStyle(fontSize: 11.5, color: AppColors.muted)),
          trailing: const Icon(Icons.chevron_right_rounded, color: AppColors.muted),
          onTap: onTap,
        ),
      ),
    );
  }
}

class _MiniChip extends StatelessWidget {
  final String text;
  const _MiniChip(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0x88060A13),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: Text(text, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
    );
  }
}
