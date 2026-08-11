import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:window_manager/window_manager.dart';

import 'providers/auth_provider.dart';
import 'providers/dashboard_provider.dart';
import 'supabase_options.dart';
import 'theme/app_theme.dart';
import 'views/desktop_agent/agent_tray_view.dart';
import 'views/login_screen.dart';
import 'views/web_dashboard/dashboard_layout.dart';

/// True when this build should present the compact desktop agent instead of
/// the full web console.
bool get isDesktopAgent =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.macOS);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // A missing/incomplete Supabase config must not stop the UI from booting;
  // the providers fall back to mock data when initialisation fails.
  try {
    if (!SupabaseCredentials.isConfigured) {
      throw StateError('lib/supabase_options.dart has no project configured');
    }
    await Supabase.initialize(
      url: SupabaseCredentials.url,
      publishableKey: SupabaseCredentials.publishableKey,
    );
  } catch (e) {
    debugPrint('Supabase initialisation skipped: $e');
  }

  if (isDesktopAgent) {
    await _configureAgentWindow();
  }

  runApp(const FortiBackupApp());
}

/// Sizes the agent window like a tray popover: small, fixed, frameless-ish,
/// and hidden rather than destroyed when the operator closes it.
Future<void> _configureAgentWindow() async {
  await windowManager.ensureInitialized();

  const WindowOptions options = WindowOptions(
    size: Size(420, 640),
    minimumSize: Size(380, 560),
    center: true,
    skipTaskbar: false,
    backgroundColor: FortiColors.canvas,
    titleBarStyle: TitleBarStyle.hidden,
    windowButtonVisibility: false,
    title: 'FortiBackup Agent',
  );

  await windowManager.waitUntilReadyToShow(options, () async {
    await windowManager.show();
    await windowManager.focus();
  });

  // Route the close button to the tray instead of terminating the agent.
  await windowManager.setPreventClose(true);
}

class FortiBackupApp extends StatelessWidget {
  const FortiBackupApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: <ChangeNotifierProvider<ChangeNotifier>>[
        ChangeNotifierProvider<AuthProvider>(create: (_) => AuthProvider()),
        ChangeNotifierProvider<DashboardProvider>(
          create: (_) => DashboardProvider(),
        ),
      ],
      child: MaterialApp(
        title: 'FortiBackup',
        debugShowCheckedModeBanner: false,
        themeMode: ThemeMode.dark,
        theme: FortiTheme.dark,
        darkTheme: FortiTheme.dark,
        home: const _RootGate(),
      ),
    );
  }
}

/// Decides what the operator sees: the agent popover on desktop, or the
/// login screen / web console depending on the auth session.
class _RootGate extends StatelessWidget {
  const _RootGate();

  @override
  Widget build(BuildContext context) {
    final AuthProvider auth = context.watch<AuthProvider>();

    if (auth.status == AuthStatus.unknown) {
      return const _BootSplash();
    }

    if (!auth.isSignedIn) {
      return const LoginScreen();
    }

    return isDesktopAgent ? const AgentTrayView() : const DashboardLayout();
  }
}

class _BootSplash extends StatelessWidget {
  const _BootSplash();

  @override
  Widget build(BuildContext context) {
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: <Widget>[
            Icon(
              Icons.shield_moon_outlined,
              size: 44,
              color: FortiColors.accent,
            ),
            SizedBox(height: 20),
            SizedBox(width: 160, child: LinearProgressIndicator(minHeight: 3)),
            SizedBox(height: 16),
            Text(
              'Establishing secure channel…',
              style: TextStyle(color: FortiColors.textSecondary, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
