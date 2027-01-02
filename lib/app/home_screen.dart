import 'package:flutter/material.dart';
import 'package:sonify/features/saved_audios/presentation/screens/saved_audios_screen.dart';
import 'package:sonify/features/settings/presentation/screens/settings_screen.dart';
import 'package:sonify/features/text_to_speech/presentation/screens/text_to_speech_screen.dart';
import 'package:sonify/l10n/app_localizations.dart';

import '../core/widgets/theme_switch_widget.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _selectedIndex = 0;

  final List<Widget> _screens = [
    const TextToSpeechScreen(),
    const SavedAudiosScreen(),
    const SettingsScreen(),
  ];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          l10n.appTitle,
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [const ThemeSwitchWidget(), const SizedBox(width: 16)],
      ),
      body: SafeArea(child: _screens[_selectedIndex]),
      bottomNavigationBar: SlideTransition(
        position: (ModalRoute.of(context)?.animation ??
                kAlwaysCompleteAnimation)
            .drive(
              CurveTween(
                curve: const Interval(.15, 1, curve: Curves.easeOutCubic),
              ),
            )
            .drive(
              Tween(
                begin:
                    MediaQuery.disableAnimationsOf(context)
                        ? Offset.zero
                        : const Offset(0, .22),
                end: Offset.zero,
              ),
            ),
        child: BottomNavigationBar(
          currentIndex: _selectedIndex,
          onTap: (index) {
            setState(() {
              _selectedIndex = index;
            });
          },
          items: [
            BottomNavigationBarItem(
              icon: const Icon(Icons.record_voice_over),
              label: l10n.navTextToSpeech,
            ),
            BottomNavigationBarItem(
              icon: const Icon(Icons.library_music),
              label: l10n.navSavedAudio,
            ),
            BottomNavigationBarItem(
              icon: const Icon(Icons.settings),
              label: l10n.navSettings,
            ),
          ],
        ),
      ),
    );
  }
}
