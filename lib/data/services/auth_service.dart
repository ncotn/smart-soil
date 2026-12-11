import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Authentication service with encrypted credential storage.
///
/// Accounts are registered and stored on the device itself
/// (SharedPreferences). Passwords are NEVER stored in plain text:
/// each account gets a per-user random salt, and only the salt and the
/// SHA-256 hash of (salt + password) are stored. Login re-hashes the
/// entered password with the stored salt and compares hashes.
///
/// When a real Firebase Realtime Database URL is configured (see
/// [databaseUrlProvider], wired to the same URL the sensor data service
/// uses), the same hashed credentials — email, salt and password hash
/// only, never the plain password — are also stored under the `users`
/// node in Firebase, so the account can be used from another device
/// once that device is pointed at the same database. Until a real
/// database URL is configured, auth stays local-only and works exactly
/// as before; a failed or unreachable Firebase write never blocks
/// registration or login.
///
/// This is a lightweight solution for the FYP demo app — it is NOT a
/// replacement for a real backend auth system such as Firebase Auth.
class AuthService {
  static const String _usersKey = 'smart_soil_users';
  static const String _currentUserKey = 'smart_soil_current_user';

  /// Returns the currently configured Firebase Realtime Database URL,
  /// or null when none is configured. Wired in main.dart to the same
  /// URL the sensor data service uses, so changing it in Settings
  /// immediately applies to auth as well.
  final String Function()? databaseUrlProvider;

  AuthService({this.databaseUrlProvider});

  /// Registers a new account. Returns an error message, or null on success.
  Future<String?> register({
    required String email,
    required String password,
  }) async {
    final normalizedEmail = email.trim().toLowerCase();
    final prefs = await SharedPreferences.getInstance();
    final users = _readUsers(prefs);

    if (users.containsKey(normalizedEmail)) {
      return 'An account with this email already exists. Please log in instead.';
    }

    final salt = _generateSalt();
    final hash = _hashPassword(password: password, salt: salt);

    // When a Firebase database is configured, also check there: an
    // account registered on another device must count as "already
    // exists" here too, instead of silently creating a second,
    // conflicting local account for the same email.
    final firebaseUser = await _fetchUserFromFirebase(normalizedEmail);
    if (firebaseUser != null) {
      users[normalizedEmail] = firebaseUser;
      await prefs.setString(_usersKey, jsonEncode(users));
      return 'An account with this email already exists. Please log in instead.';
    }

    users[normalizedEmail] = {
      'salt': salt,
      'hash': hash,
    };
    await prefs.setString(_usersKey, jsonEncode(users));
    await prefs.setString(_currentUserKey, normalizedEmail);

    // Best-effort sync of the same hashed credentials to Firebase.
    // Failures are swallowed on purpose: the local account is already
    // saved, and a missing/offline database must not break registration.
    await _syncUserToFirebase(
      email: normalizedEmail,
      salt: salt,
      hash: hash,
    );
    return null;
  }

  /// Logs in with an existing account. Returns an error message, or null
  /// on success.
  Future<String?> login({
    required String email,
    required String password,
  }) async {
    final normalizedEmail = email.trim().toLowerCase();
    final prefs = await SharedPreferences.getInstance();
    final users = _readUsers(prefs);

    var stored = users[normalizedEmail];
    if (stored == null) {
      // No local account: try Firebase, so an account registered on
      // another device (or after a reinstall) can still log in. A
      // verified Firebase record is cached locally afterwards.
      stored = await _fetchUserFromFirebase(normalizedEmail);
      if (stored != null) {
        users[normalizedEmail] = stored;
        await prefs.setString(_usersKey, jsonEncode(users));
      }
    }
    if (stored == null) {
      return 'No account found for this email. Please register first.';
    }
    final salt = stored['salt'] ?? '';
    final storedHash = stored['hash'] ?? '';
    if (salt.isEmpty ||
        storedHash.isEmpty ||
        storedHash != _hashPassword(password: password, salt: salt)) {
      return 'Incorrect password. Please try again.';
    }

    await prefs.setString(_currentUserKey, normalizedEmail);
    return null;
  }

  /// Logs the current user out.
  Future<void> logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_currentUserKey);
  }

  /// Email of the currently logged-in user, or null when logged out.
  Future<String?> get currentUserEmail async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_currentUserKey);
  }

  Future<bool> get isLoggedIn async {
    final email = await currentUserEmail;
    return email != null && email.isNotEmpty;
  }

  /// The configured Firebase Realtime Database URL, or null when none
  /// is set (empty, or still the placeholder from the sensor service).
  String? get _firebaseUrl {
    final raw = databaseUrlProvider?.call()?.trim() ?? '';
    if (raw.isEmpty || raw.contains('your-fyp-project')) return null;
    return raw.replaceAll(RegExp(r'/+$'), '');
  }

  /// Firebase Realtime Database keys may not contain `.`, `#`, `$`,
  /// `[`, `]` or `/`, so users are keyed by the base64url encoding
  /// (without padding) of their lower-cased email, e.g.
  /// `users/<base64url(email)>.json`.
  String _firebaseUserKey(String email) {
    return base64Url.encode(utf8.encode(email)).replaceAll('=', '');
  }

  /// Writes one user's email, salt and password hash to
  /// `users/<key>` in Firebase. Only the hash is ever sent — the plain
  /// password is never included. Returns silently on any failure.
  Future<void> _syncUserToFirebase({
    required String email,
    required String salt,
    required String hash,
  }) async {
    final baseUrl = _firebaseUrl;
    if (baseUrl == null) return;
    try {
      final uri = Uri.parse('$baseUrl/users/${_firebaseUserKey(email)}.json');
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
      final request = await client.putUrl(uri);
      request.headers.set('Content-Type', 'application/json');
      request.write(jsonEncode({
        'email': email,
        'salt': salt,
        'hash': hash,
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      }));
      final response = await request.close().timeout(const Duration(seconds: 3));
      await response.drain<void>();
    } catch (_) {
      // Firebase unavailable or misconfigured: local auth already
      // succeeded, so there is nothing to report to the user here.
    }
  }

  /// Reads one user's stored salt + hash from Firebase, or null when
  /// there is no database configured, no such user, or the read fails.
  Future<Map<String, String>?> _fetchUserFromFirebase(String email) async {
    final baseUrl = _firebaseUrl;
    if (baseUrl == null) return null;
    try {
      final uri = Uri.parse('$baseUrl/users/${_firebaseUserKey(email)}.json');
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
      final request = await client.getUrl(uri);
      final response = await request.close().timeout(const Duration(seconds: 3));
      if (response.statusCode != 200) return null;
      final body = await response.transform(utf8.decoder).join();
      if (body.isEmpty || body == 'null') return null;
      final data = jsonDecode(body);
      if (data is! Map) return null;
      final salt = data['salt']?.toString() ?? '';
      final hash = data['hash']?.toString() ?? '';
      if (salt.isEmpty || hash.isEmpty) return null;
      return {'salt': salt, 'hash': hash};
    } catch (_) {
      return null;
    }
  }

  Map<String, Map<String, String>> _readUsers(SharedPreferences prefs) {
    final raw = prefs.getString(_usersKey);
    if (raw == null || raw.isEmpty) return <String, Map<String, String>>{};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map(
        (key, value) => MapEntry(
          key,
          (value as Map<String, dynamic>).map(
            (k, v) => MapEntry(k, v.toString()),
          ),
        ),
      );
    } catch (_) {
      return <String, Map<String, String>>{};
    }
  }

  /// Generates a fresh 16-byte random salt, hex-encoded. A new salt is
  /// created for every registered account.
  String _generateSalt() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// SHA-256 hash of the salted password. Only this hash (and the salt)
  /// is stored — the plain password never leaves this function.
  String _hashPassword({required String password, required String salt}) {
    final bytes = utf8.encode('$salt::$password');
    return sha256.convert(bytes).toString();
  }
}
