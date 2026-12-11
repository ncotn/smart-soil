import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Local-only authentication service with encrypted credential storage.
///
/// Accounts are registered and stored on the device itself
/// (SharedPreferences). Passwords are NEVER stored in plain text:
/// each account gets a per-user random salt, and only the salt and the
/// SHA-256 hash of (salt + password) are stored. Login re-hashes the
/// entered password with the stored salt and compares hashes.
///
/// This is a lightweight solution for the FYP demo app — it is NOT a
/// replacement for a real backend auth system such as Firebase Auth:
/// accounts do not sync across devices. The Firebase Realtime Database
/// service used for the sensor data is untouched by this class.
class AuthService {
  static const String _usersKey = 'smart_soil_users';
  static const String _currentUserKey = 'smart_soil_current_user';

  /// Registers a new account. Returns an error message, or null on success.
  Future<String?> register({
    required String email,
    required String password,
  }) async {
    final normalizedEmail = email.trim().toLowerCase();
    final prefs = await SharedPreferences.getInstance();
    final users = _readUsers(prefs);

    if (users.containsKey(normalizedEmail)) {
      return 'An account with this email already exists.';
    }

    final salt = _generateSalt();
    users[normalizedEmail] = {
      'salt': salt,
      'hash': _hashPassword(password: password, salt: salt),
    };
    await prefs.setString(_usersKey, jsonEncode(users));
    await prefs.setString(_currentUserKey, normalizedEmail);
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

    final stored = users[normalizedEmail];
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
