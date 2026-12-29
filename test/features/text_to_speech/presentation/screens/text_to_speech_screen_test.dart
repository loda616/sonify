import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sonify/core/constants/constants.dart';
import 'package:sonify/features/text_to_speech/presentation/screens/text_to_speech_screen.dart';
import 'package:sonify/features/theme/presentation/providers/theme_provider.dart';
import 'package:sonify/l10n/app_localizations.dart';
import 'package:sonify/services/audio_storage_service.dart';
import 'package:sonify/services/tts_engine.dart';
import 'package:sonify/services/tts_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('typing updates character counter, word count, and batch indicator',
      (tester) async {
    final ttsService = TTSService(
      engine: TtsEngine(),
      storage: AudioStorageService(),
      autoLoadDefaultModel: false,
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => ThemeProvider()),
          ChangeNotifierProvider.value(value: ttsService),
        ],
        child: const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: TextToSpeechScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('0 / ${AppConstants.maxTextLength}'), findsOneWidget);
    expect(find.text('Generate Speech'), findsOneWidget);

    // Type a single paragraph
    const singleParagraph = 'Hello world from Sonify';
    await tester.enterText(find.byType(TextField), singleParagraph);
    await tester.pump();

    expect(
      find.text('${singleParagraph.length} / ${AppConstants.maxTextLength}'),
      findsOneWidget,
    );
    expect(find.textContaining('4 words'), findsOneWidget);
    expect(find.text('Generate Speech'), findsOneWidget);

    // Type two paragraphs -> switches to batch mode indicator
    const twoParagraphs = 'First paragraph here.\n\nSecond paragraph here.';
    await tester.enterText(find.byType(TextField), twoParagraphs);
    await tester.pump();

    expect(
      find.text('${twoParagraphs.length} / ${AppConstants.maxTextLength}'),
      findsOneWidget,
    );
    expect(find.text('Generate 2 Parts'), findsOneWidget);

    ttsService.dispose();
  });
}
