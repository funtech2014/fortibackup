import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:fortibackup/providers/auth_provider.dart';
import 'package:fortibackup/theme/app_theme.dart';
import 'package:fortibackup/views/login_screen.dart';

/// AuthProvider falls back to demo mode when Firebase is unavailable, which is
/// exactly the case under `flutter test`, so no mocking is required here.
Widget _harness() {
  return ChangeNotifierProvider<AuthProvider>(
    create: (_) => AuthProvider(),
    child: MaterialApp(theme: FortiTheme.dark, home: const LoginScreen()),
  );
}

Future<void> _pumpAt(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(_harness());
  // Let the staggered entrance animation settle.
  await tester.pump(const Duration(milliseconds: 1200));
}

void main() {
  group('LoginScreen', () {
    testWidgets('wide viewport shows brand panel and form', (
      WidgetTester tester,
    ) async {
      await _pumpAt(tester, const Size(1400, 900));

      expect(find.text('Sign in to console'), findsOneWidget);
      expect(
        find.text('Immutable backups that\nransomware cannot touch.'),
        findsOneWidget,
      );
      expect(find.text('SHA-256 block deduplication'), findsOneWidget);
      expect(find.byType(TextFormField), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('narrow viewport drops the brand panel', (
      WidgetTester tester,
    ) async {
      await _pumpAt(tester, const Size(600, 900));

      expect(find.text('Sign in to console'), findsOneWidget);
      // Marketing headline is wide-only; the compact layout keeps just the form.
      expect(
        find.text('Immutable backups that\nransomware cannot touch.'),
        findsNothing,
      );
      expect(find.byType(TextFormField), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('toggling to register swaps the headline', (
      WidgetTester tester,
    ) async {
      await _pumpAt(tester, const Size(1400, 900));

      await tester.tap(find.text('Need an account? Register'));
      // The backdrop animates forever, so pumpAndSettle would never return;
      // pump past the 260ms headline switch instead.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Create console account'), findsOneWidget);
      expect(find.text('Create account'), findsOneWidget);
      // The reset-password affordance only belongs on the sign-in variant.
      expect(find.text('Forgot password?'), findsNothing);
    });

    testWidgets('empty email fails validation', (WidgetTester tester) async {
      await _pumpAt(tester, const Size(1400, 900));

      await tester.enterText(find.byType(TextFormField).first, '');
      await tester.tap(find.text('Sign in'));
      await tester.pump();

      expect(find.text('Email is required.'), findsOneWidget);
    });
  });
}
