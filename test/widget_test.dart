import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sonify/app/splash_screen.dart';
import 'package:sonify/core/widgets/sound_wave_animation.dart';
import 'package:sonify/features/theme/presentation/providers/theme_provider.dart';
import 'package:sonify/main.dart';

void main() {
  testWidgets('App renders splash screen on startup', (
    WidgetTester tester,
  ) async {
    final completer = Completer<void>();
    await tester.pumpWidget(
      MultiProvider(
        providers: [ChangeNotifierProvider(create: (_) => ThemeProvider())],
        child: MyApp(
          home: SplashScreen(
            onInitializeOverride: () => completer.future,
          ),
        ),
      ),
    );

    expect(find.byType(SplashScreen), findsOneWidget);
    expect(find.byType(SoundWaveAnimation), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Theme toggle works correctly', (WidgetTester tester) async {
    final themeProvider = ThemeProvider();

    await tester.pumpWidget(
      MultiProvider(
        providers: [ChangeNotifierProvider.value(value: themeProvider)],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer<ThemeProvider>(
              builder: (context, provider, child) {
                return Text(provider.isDarkMode ? 'Dark' : 'Light');
              },
            ),
          ),
        ),
      ),
    );

    expect(find.text('Light'), findsOneWidget);
    expect(find.text('Dark'), findsNothing);

    themeProvider.toggleTheme();
    await tester.pump();

    expect(find.text('Dark'), findsOneWidget);
    expect(find.text('Light'), findsNothing);
  });
}
