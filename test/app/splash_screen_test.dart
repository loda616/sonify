import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sonify/app/splash_screen.dart';
import 'package:sonify/l10n/app_localizations.dart';

void main() {
  testWidgets('SplashScreen shows error state on startup failure and retries on tap',
      (tester) async {
    int attempts = 0;

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SplashScreen(
          onInitializeOverride: () async {
            attempts++;
            throw Exception('Simulated startup failure');
          },
        ),
      ),
    );

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(attempts, 1);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
    expect(find.text('Failed to load. Tap to retry.'), findsOneWidget);

    // Tap to retry
    await tester.tap(find.byType(GestureDetector).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(attempts, 2);
    expect(find.byIcon(Icons.refresh), findsOneWidget);
  });
}
