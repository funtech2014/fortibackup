import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Where the auth flow currently is.
enum AuthStatus {
  /// Waiting for the first event from Supabase.
  unknown,

  /// No session.
  signedOut,

  /// A sign-in/registration request is in flight.
  authenticating,

  /// Session established.
  signedIn,
}

/// Owns the Supabase Auth session for the whole app.
///
/// If Supabase failed to initialise (no config, offline build, CI) the
/// provider still constructs without throwing - [signIn]/[register] simply
/// fail with a clear error instead of a session ever being granted.
class AuthProvider extends ChangeNotifier {
  AuthProvider({GoTrueClient? auth}) {
    try {
      _auth = auth ?? Supabase.instance.client.auth;
      _sub = _auth!.onAuthStateChange.listen(
        _onAuthStateChanged,
        onError: (Object error) => _fail(error.toString()),
      );
    } catch (e) {
      // Supabase.initialize() never ran or has no platform config.
      _auth = null;
      _status = AuthStatus.signedOut;
      debugPrint('AuthProvider: Supabase unavailable ($e)');
    }
  }

  GoTrueClient? _auth;
  StreamSubscription<AuthState>? _sub;

  AuthStatus _status = AuthStatus.unknown;
  User? _currentUser;
  String? _errorMessage;

  AuthStatus get status => _status;
  User? get currentUser => _currentUser;
  String? get errorMessage => _errorMessage;

  bool get isSignedIn => _status == AuthStatus.signedIn;
  bool get isBusy => _status == AuthStatus.authenticating;

  String get displayEmail => _currentUser?.email ?? '';

  String get displayName {
    final Object? metaName = _currentUser?.userMetadata?['full_name'];
    if (metaName is String && metaName.trim().isNotEmpty) return metaName;
    final String email = displayEmail;
    if (email.isEmpty) return 'Operator';
    return email.split('@').first;
  }

  /// Two-letter monogram for the sidebar avatar.
  String get initials {
    final String name = displayName.replaceAll(RegExp(r'[^A-Za-z ]'), ' ');
    final List<String> parts = name
        .split(' ')
        .where((String p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return 'OP';
    if (parts.length == 1) {
      return parts.first
          .substring(0, parts.first.length >= 2 ? 2 : 1)
          .toUpperCase();
    }
    return (parts[0][0] + parts[1][0]).toUpperCase();
  }

  void _onAuthStateChanged(AuthState state) {
    final User? user = state.session?.user;
    _currentUser = user;
    _status = user == null ? AuthStatus.signedOut : AuthStatus.signedIn;
    _errorMessage = null;
    notifyListeners();
  }

  void _fail(String message) {
    _errorMessage = message;
    _status = _currentUser == null ? AuthStatus.signedOut : AuthStatus.signedIn;
    notifyListeners();
  }

  /// Email + password sign-in. Returns true on success.
  Future<bool> signIn(String email, String password) async {
    if (_auth == null) {
      _fail('No Supabase project is configured for this build.');
      return false;
    }

    _status = AuthStatus.authenticating;
    _errorMessage = null;
    notifyListeners();

    try {
      await _auth!.signInWithPassword(
        email: email.trim(),
        password: password,
      );
      return true;
    } on AuthException catch (e) {
      _fail(_readableAuthError(e));
      return false;
    } catch (e) {
      _fail('Sign-in failed: $e');
      return false;
    }
  }

  /// Creates a new console account, then signs it in.
  Future<bool> register(String email, String password) async {
    if (_auth == null) {
      _fail('No Supabase project is configured for this build.');
      return false;
    }

    _status = AuthStatus.authenticating;
    _errorMessage = null;
    notifyListeners();

    try {
      final AuthResponse response = await _auth!.signUp(
        email: email.trim(),
        password: password,
      );
      // A project with "Confirm email" turned on returns a user but no
      // session; the operator cannot be treated as signed in yet.
      if (response.session == null) {
        _fail('Check your email to confirm the account, then sign in.');
        return false;
      }
      return true;
    } on AuthException catch (e) {
      _fail(_readableAuthError(e));
      return false;
    } catch (e) {
      _fail('Registration failed: $e');
      return false;
    }
  }

  Future<void> sendPasswordReset(String email) async {
    if (_auth == null) return;
    try {
      await _auth!.resetPasswordForEmail(email.trim());
    } on AuthException catch (e) {
      _fail(_readableAuthError(e));
    }
  }

  Future<void> signOut() async {
    if (_auth == null) {
      _currentUser = null;
      _status = AuthStatus.signedOut;
      notifyListeners();
      return;
    }
    try {
      await _auth!.signOut();
    } catch (e) {
      _fail('Sign-out failed: $e');
    }
  }

  void clearError() {
    if (_errorMessage == null) return;
    _errorMessage = null;
    notifyListeners();
  }

  String _readableAuthError(AuthException e) {
    return switch (e.code) {
      'email_address_invalid' => 'That email address is not valid.',
      'user_banned' => 'This account has been disabled by an administrator.',
      'invalid_credentials' => 'Incorrect email or password.',
      'user_already_exists' => 'An account already exists for that email.',
      'weak_password' => 'Password must be at least 6 characters.',
      'over_email_send_rate_limit' ||
      'over_request_rate_limit' => 'Too many attempts. Try again in a few minutes.',
      'signup_disabled' => 'Email/password sign-up is disabled for this project.',
      _ => e.message.isNotEmpty
          ? e.message
          : 'Authentication failed (${e.code}).',
    };
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
