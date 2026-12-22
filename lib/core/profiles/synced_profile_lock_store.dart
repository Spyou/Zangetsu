import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'profile_lock_remote.dart';
import 'profile_lock_store.dart';
import 'offline_profile_pin.dart';

/// The VPS authorizes cloud access. A device-only verifier permits local
/// access with the last PIN accepted here. Legacy PINs are migrated online.
class SyncedProfileLockStore extends ProfileLockStore {
  SyncedProfileLockStore({
    required ProfileLockRemote remote,
    required String? Function() currentUserId,
    super.storage,
    super.biometrics,
    this.onGrantsChanged,
    this.isolateGuestData,
    this.isOffline,
    this.hasLocalData,
  }) : _remote = remote,
       _currentUserId = currentUserId,
       _secure = storage ?? const FlutterSecureStorage();

  final ProfileLockRemote _remote;
  final String? Function() _currentUserId;
  final FlutterSecureStorage _secure;
  final void Function(Map<String, String>)? onGrantsChanged;
  final Future<void> Function()? isolateGuestData;
  final bool Function()? isOffline;

  /// Whether this phone still holds a profile's data. Lets a backup ignore an
  /// old account's lock note once nothing of that profile is left. Without it
  /// every other-account note blocks the backup, as before.
  final Future<bool> Function(String profileId)? hasLocalData;
  final _grants = <String, ({String token, int version, DateTime expires})>{};
  final _versions = <String, int>{};
  final _recoveryCodes = <String, String>{};
  final _offlineUnlocked = <String, int>{};
  late final _offlinePins = OfflineProfilePin(_secure);
  String? _owner;
  int _lockRevision = 0;

  Future<Map<String, dynamic>> _request(
    String action, {
    String? profileId,
    String? pin,
    String? newPin,
    String? secret,
  }) async {
    final owner = _checkOwner();
    if (owner == null) throw const ProfileLockException('sign_in_required');
    try {
      final result = await _remote.request(
        action,
        profileId: profileId,
        pin: pin,
        newPin: newPin,
        secret: secret,
      );
      if (_checkOwner() != owner) {
        throw const ProfileLockException('session_changed');
      }
      return result;
    } on ProfileLockException {
      rethrow;
    } catch (_) {
      throw const ProfileLockException('online_required');
    }
  }

  String? _checkOwner() {
    final owner = _currentUserId();
    if (owner != _owner) {
      _owner = owner;
      _lockRevision++;
      _grants.clear();
      _versions.clear();
      _recoveryCodes.clear();
      _offlineUnlocked.clear();
      super.clearSwitchApprovals();
      onGrantsChanged?.call(const {});
    }
    return owner;
  }

  String _key(String kind, String profileId) {
    final owner = _checkOwner();
    if (owner == null) throw const ProfileLockException('sign_in_required');
    return 'synced_profile_${kind}_${Uri.encodeComponent(owner)}_${Uri.encodeComponent(profileId)}';
  }

  Map<String, String> get grantHeaders {
    _checkOwner();
    final now = DateTime.now().toUtc();
    return {
      for (final entry in _grants.entries)
        if (entry.value.expires.isAfter(now) &&
            entry.value.version == _versions[entry.key])
          entry.key: entry.value.token,
    };
  }

  Future<Map<String, dynamic>?> _read(String key) async {
    final raw = await _secure.read(key: key);
    if (raw == null) return null;
    final value = jsonDecode(raw);
    if (value is! Map) {
      throw const FormatException('Invalid profile lock status');
    }
    return Map<String, dynamic>.from(value);
  }

  Future<void> _cacheStatus(String id, Map<String, dynamic> status) async {
    final owner = _checkOwner();
    _lockRevision++;
    final statusKey = _key('status', id);
    final deviceKey = _key('device', id);
    final offlineKey = _key('offline_pin', id);
    if (status['locked'] is! bool) {
      throw const ProfileLockException('invalid_response');
    }
    final version = (status['version'] as num?)?.toInt();
    if (status['locked'] == true && version == null) {
      throw const ProfileLockException('invalid_response');
    }
    _offlineUnlocked.remove(id);
    if (status['locked'] == false ||
        !await _offlinePins.hasVersion(offlineKey, version!)) {
      await _offlinePins.delete(offlineKey);
      if (_checkOwner() != owner) {
        throw const ProfileLockException('session_changed');
      }
    }
    if (status['locked'] == false) {
      _versions.remove(id);
      await _secure.delete(key: deviceKey);
      if (_checkOwner() != owner) {
        throw const ProfileLockException('session_changed');
      }
    }
    if (version != null) _versions[id] = version;
    if (status['locked'] == false || _grants[id]?.version != version) {
      _grants.remove(id);
      onGrantsChanged?.call(grantHeaders);
    }
    try {
      await _secure.write(
        key: statusKey,
        value: jsonEncode({'locked': status['locked'], 'version': version}),
      );
    } catch (_) {
      // A failed refresh must not leave an older unlocked status trusted.
      await _secure.delete(key: statusKey);
      rethrow;
    }
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
  }

  Future<Map<String, dynamic>> _status(String id) async {
    final owner = _checkOwner();
    if (owner == null) {
      throw const ProfileLockException('sign_in_required');
    }
    final result = await _request('status', profileId: id);
    await _cacheStatus(id, result);
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    return result;
  }

  Future<Map<String, dynamic>> _entryStatus(String id) async {
    final owner = _checkOwner();
    if (owner == null) throw const ProfileLockException('sign_in_required');
    final statusKey = _key('status', id);
    // Boot already probed the network dead: the status RPC below would hang
    // ~15s before landing on this same cache fallback. Go straight there.
    if (isOffline?.call() == true) return _cachedStatus(id, owner, statusKey);
    try {
      return await _status(id);
    } on ProfileLockException catch (error) {
      if (error.code != 'online_required') rethrow;
      return _cachedStatus(id, owner, statusKey);
    }
  }

  Future<Map<String, dynamic>> _cachedStatus(
    String id,
    String owner,
    String statusKey,
  ) async {
    final saved = await _read(statusKey);
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    if (saved == null) {
      throw const ProfileLockException('offline_pin_unavailable');
    }
    if (saved['locked'] is! bool ||
        (saved['locked'] == true && saved['version'] is! int)) {
      throw const ProfileLockException('invalid_response');
    }
    if (saved['version'] is int) _versions[id] = saved['version'] as int;
    return saved;
  }

  @override
  Future<int?> pinLength(String profileId) async {
    final owner = _checkOwner();
    final version = _versions[profileId];
    if (owner == null || version == null) return null;
    final length = await _offlinePins.pinLength(
      _key('offline_pin', profileId),
      version,
    );
    return _checkOwner() == owner && _versions[profileId] == version
        ? length
        : null;
  }

  Future<void> _rememberPin(String id, String pin) async {
    final owner = _checkOwner();
    final key = _key('offline_pin', id);
    final version = _versions[id]!;
    try {
      await _offlinePins.save(key, pin, version);
    } catch (_) {
      lockEntry(id);
      rethrow;
    }
    if (_checkOwner() != owner || _versions[id] != version) {
      await _offlinePins.delete(key);
      throw const ProfileLockException('session_changed');
    }
  }

  Future<bool> _verifyOffline(String id, String pin) async {
    final owner = _checkOwner();
    final revision = _lockRevision;
    final statusKey = _key('status', id);
    final pinKey = _key('offline_pin', id);
    final status = await _read(statusKey);
    if (_checkOwner() != owner || _lockRevision != revision) {
      throw const ProfileLockException('session_changed');
    }
    if (status?['locked'] != true || status?['version'] is! int) {
      throw const ProfileLockException('offline_pin_unavailable');
    }
    final version = status!['version'] as int;
    final valid = await _offlinePins.verify(pinKey, pin, version);
    if (_checkOwner() != owner || _lockRevision != revision) {
      throw const ProfileLockException('session_changed');
    }
    if (valid) {
      _versions[id] = version;
      _offlineUnlocked[id] = version;
    }
    return valid;
  }

  @override
  Future<bool> isLocked(String profileId) async {
    if (_checkOwner() == null) {
      final saved = await _secure.readAll();
      if (_checkOwner() != null) {
        throw const ProfileLockException('session_changed');
      }
      var protectedData = saved.containsKey('profile_lock_$profileId');
      for (final entry in saved.entries) {
        if (entry.key.startsWith('synced_profile_status_') &&
            entry.key.endsWith('_${Uri.encodeComponent(profileId)}')) {
          try {
            final status = jsonDecode(entry.value);
            if (status is! Map || status['locked'] != false) {
              protectedData = true;
            }
          } on FormatException {
            protectedData = true;
          }
        }
      }
      if (protectedData) {
        final isolate = isolateGuestData;
        if (isolate == null) {
          throw const ProfileLockException('sign_in_required');
        }
        await isolate();
        if (_checkOwner() != null) {
          throw const ProfileLockException('session_changed');
        }
      }
      return false;
    }
    final status = await _entryStatus(profileId);
    return status['locked'] == true || await super.isLocked(profileId);
  }

  @override
  Future<Set<String>> lockedProfileIds(Iterable<String> ids) async {
    final owner = _checkOwner();
    if (owner == null) return {};
    final requested = ids.toSet();
    if (requested.isEmpty) return {};
    final saved = await _secure.readAll();
    if (_checkOwner() != owner) return {};
    final legacy = {
      for (final id in requested)
        if (saved.containsKey('profile_lock_$id')) id,
    };
    if (isOffline?.call() != true) {
      try {
        final result = await _request('status');
        final profiles = result['profiles'];
        if (profiles is List) {
          return {
            ...legacy,
            for (final profile in profiles)
              if (profile is Map &&
                  profile['locked'] == true &&
                  requested.contains(profile['profile_id']))
                profile['profile_id'] as String,
          };
        }
      } on ProfileLockException catch (error) {
        if (error.code != 'online_required') rethrow;
      }
    }
    if (_checkOwner() != owner) return {};
    return {
      ...legacy,
      for (final id in requested)
        if (_hasCachedLockBadge(saved[_key('status', id)])) id,
    };
  }

  bool _hasCachedLockBadge(String? raw) {
    if (raw == null) return false;
    try {
      final status = jsonDecode(raw);
      return status is Map && status['locked'] == true;
    } on FormatException {
      return false;
    }
  }

  @override
  bool isUnlocked(String profileId) {
    final online = grantHeaders.containsKey(profileId);
    return online ||
        (_offlineUnlocked.containsKey(profileId) &&
            _offlineUnlocked[profileId] == _versions[profileId]);
  }

  @override
  void lockEntry(String profileId) {
    _checkOwner();
    _lockRevision++;
    _grants.remove(profileId);
    _offlineUnlocked.remove(profileId);
    super.lockEntry(profileId);
    onGrantsChanged?.call(grantHeaders);
  }

  @override
  Future<bool> needsLegacyPin(String profileId) async =>
      await super.isLocked(profileId) &&
      (await _entryStatus(profileId))['locked'] == true;

  Future<void> _accept(String id, Map<String, dynamic> result) async {
    final owner = _checkOwner();
    await _cacheStatus(id, result);
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    final token = result['grant_token'] as String?;
    final expires = DateTime.tryParse(result['expires_at'] as String? ?? '');
    final version = (result['version'] as num?)?.toInt();
    if (token == null ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(token) ||
        expires == null ||
        version == null ||
        !expires.isAfter(DateTime.now())) {
      throw const ProfileLockException('invalid_response');
    }
    _grants[id] = (token: token, version: version, expires: expires);
    final recovery = result['recovery_code'] as String?;
    if (recovery != null) _recoveryCodes[id] = recovery;
    onGrantsChanged?.call(grantHeaders);
  }

  @override
  Future<bool> verify(String profileId, String pin, {String? localPin}) async {
    try {
      final owner = _checkOwner();
      final hasLegacy = await super.isLocked(profileId);
      final originalPin = localPin == null || localPin.trim().isEmpty
          ? pin
          : localPin.trim();
      if (hasLegacy && !await super.verify(profileId, originalPin)) {
        return false;
      }
      if (_checkOwner() != owner) {
        throw const ProfileLockException('session_changed');
      }
      final result = hasLegacy && (await _status(profileId))['locked'] == false
          ? await _request('set', profileId: profileId, newPin: pin)
          : await _request('unlock', profileId: profileId, pin: pin);
      if (result['locked'] == false) {
        await _cacheStatus(profileId, result);
        throw const ProfileLockException('not_locked');
      }
      await _accept(profileId, result);
      await _rememberPin(profileId, pin);
      if (hasLegacy) await super.clear(profileId);
      return true;
    } on ProfileLockException catch (error) {
      if (error.code == 'verification_failed') return false;
      if (error.code == 'online_required') {
        return _verifyOffline(profileId, pin);
      }
      rethrow;
    } catch (_) {
      throw const ProfileLockException('online_required');
    }
  }

  @override
  Future<bool> setPin(
    String profileId,
    String pin, {
    String? currentPin,
  }) async {
    if (!ProfileLockStore.isValidNewPin(pin)) return false;
    if (_checkOwner() == null) {
      throw const ProfileLockException('sign_in_required');
    }
    if (await super.isLocked(profileId) &&
        !await super.verify(profileId, currentPin ?? '')) {
      throw const ProfileLockException('verification_failed');
    }
    final result = await _request(
      'set',
      profileId: profileId,
      pin: currentPin,
      newPin: pin,
    );
    await _accept(profileId, result);
    await _rememberPin(profileId, pin);
    await super.clear(profileId);
    await _secure.delete(key: _key('device', profileId));
    return true;
  }

  @override
  Future<void> clear(String profileId, {String? pin}) async {
    if (_checkOwner() == null) {
      throw const ProfileLockException('sign_in_required');
    }
    await _request('remove', profileId: profileId, pin: pin);
    _grants.remove(profileId);
    _versions.remove(profileId);
    _recoveryCodes.remove(profileId);
    await _cacheStatus(profileId, {'locked': false});
    await _secure.delete(key: _key('device', profileId));
    await super.clear(profileId);
  }

  @override
  String? takeRecoveryCode(String profileId) =>
      _recoveryCodes.remove(profileId);

  @override
  Future<bool> recover(
    String profileId,
    String code,
    String newPin, {
    String? localPin,
  }) async {
    if (!ProfileLockStore.isValidNewPin(newPin)) {
      throw const ProfileLockException('invalid_pin');
    }
    if (await super.isLocked(profileId) &&
        !await super.verify(profileId, localPin ?? '')) {
      throw const ProfileLockException('verification_failed');
    }
    if (_checkOwner() == null) {
      throw const ProfileLockException('sign_in_required');
    }
    final result = await _request(
      'recover',
      profileId: profileId,
      newPin: newPin,
      secret: code.trim().toLowerCase(),
    );
    await _accept(profileId, result);
    await _rememberPin(profileId, newPin);
    await super.clear(profileId);
    await _secure.delete(key: _key('device', profileId));
    return true;
  }

  @override
  Future<bool> biometricEnabled(String profileId) async {
    if (_checkOwner() == null) return false;
    final device = await _read(_key('device', profileId));
    return device?['token'] is String &&
        (!_versions.containsKey(profileId) ||
            device?['version'] == _versions[profileId]);
  }

  @override
  Future<bool> canUnlockWithBiometrics(String profileId) async =>
      !await super.isLocked(profileId) &&
      await biometricEnabled(profileId) &&
      await canUseBiometrics;

  @override
  Future<void> setBiometricEnabled(
    String profileId,
    bool enabled, {
    String? pin,
  }) async {
    final owner = _checkOwner();
    if (owner == null) {
      throw const ProfileLockException('sign_in_required');
    }
    final deviceKey = _key('device', profileId);
    if (!enabled) {
      final device = await _read(deviceKey);
      if (_checkOwner() != owner) {
        throw const ProfileLockException('session_changed');
      }
      await _secure.delete(key: deviceKey);
      if (_checkOwner() != owner) {
        throw const ProfileLockException('session_changed');
      }
      if (device?['token'] is String) {
        try {
          await _request(
            'device_remove',
            profileId: profileId,
            secret: device!['token'] as String,
          );
        } catch (_) {
          /* Local removal already disables this device. */
        }
      }
      return;
    }
    if (!await verify(profileId, pin ?? '')) {
      throw const ProfileLockException('verification_failed');
    }
    if (!await super.authenticateBiometric(
      'Confirm fingerprint access for this profile',
      profileId: profileId,
    )) {
      throw const ProfileLockException('biometric_cancelled');
    }
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    final result = await _request(
      'device_enroll',
      profileId: profileId,
      pin: pin,
    );
    final token = result['device_token'] as String?;
    if (token == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(token)) {
      throw const ProfileLockException('invalid_response');
    }
    await _accept(profileId, result);
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    await _secure.write(
      key: deviceKey,
      value: jsonEncode({'token': token, 'version': result['version']}),
      iOptions: const IOSOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
      mOptions: const MacOsOptions(
        accessibility: KeychainAccessibility.first_unlock_this_device,
      ),
    );
  }

  @override
  Future<bool> authenticateBiometric(String reason, {String? profileId}) async {
    final owner = _checkOwner();
    if (owner == null || profileId == null) return false;
    final deviceKey = _key('device', profileId);
    if (!await canUnlockWithBiometrics(profileId)) return false;
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    await _entryStatus(profileId);
    final revision = _lockRevision;
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    if (!await canUnlockWithBiometrics(profileId)) return false;
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    if (!await super.authenticateBiometric(reason, profileId: profileId)) {
      return false;
    }
    if (_checkOwner() != owner || _lockRevision != revision) {
      throw const ProfileLockException('session_changed');
    }
    final device = await _read(deviceKey);
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    final Map<String, dynamic> result;
    try {
      result = await _request(
        'device_unlock',
        profileId: profileId,
        secret: device?['token'] as String?,
      );
    } on ProfileLockException catch (error) {
      if (error.code != 'online_required') rethrow;
      final pinKey = _key('offline_pin', profileId);
      final version = _versions[profileId];
      final available =
          version != null &&
          device?['version'] == version &&
          await _offlinePins.hasVersion(pinKey, version);
      if (_checkOwner() != owner || _lockRevision != revision) {
        throw const ProfileLockException('session_changed');
      }
      if (!available) {
        throw const ProfileLockException('offline_pin_unavailable');
      }
      _offlineUnlocked[profileId] = version;
      return true;
    }
    if (_checkOwner() != owner) {
      throw const ProfileLockException('session_changed');
    }
    await _accept(profileId, result);
    return true;
  }

  @override
  Future<void> forgetDeletedProfile(String owner, String profileId) async {
    final suffix =
        '${Uri.encodeComponent(owner)}_${Uri.encodeComponent(profileId)}';
    await _secure.delete(key: 'synced_profile_status_$suffix');
    await _secure.delete(key: 'synced_profile_device_$suffix');
    await _secure.delete(key: 'synced_profile_offline_pin_$suffix');
    if (_checkOwner() == owner) {
      _versions.remove(profileId);
      _recoveryCodes.remove(profileId);
      lockEntry(profileId);
      await super.clear(profileId);
    }
  }

  /// `synced_profile_status_<owner>_<profile>`: true when the profile it names
  /// has no data left on this phone.
  ///
  /// Owner and profile are joined by `_`, which an id may also contain, so
  /// every split point is tried and the note only counts as empty when none of
  /// them has data. Anything unreadable counts as not empty.
  Future<bool> _isEmptyForeignStatus(String key) async {
    final check = hasLocalData;
    if (check == null) return false;
    final rest = key.substring('synced_profile_status_'.length);
    var splits = 0;
    for (var i = rest.indexOf('_'); i >= 0; i = rest.indexOf('_', i + 1)) {
      splits++;
      final String profileId;
      try {
        profileId = Uri.decodeComponent(rest.substring(i + 1));
      } on ArgumentError {
        return false;
      }
      if (await check(profileId)) return false;
    }
    return splits > 0;
  }

  Future<void> requireBackupAccess() async {
    final owner = _checkOwner();
    final saved = await _secure.readAll();
    final prefix = owner == null ? null : _key('status', '');
    for (final entry in saved.entries) {
      if (entry.key.startsWith('profile_lock_')) {
        throw const ProfileLockException('profile_locked');
      }
      if (!entry.key.startsWith('synced_profile_status_')) continue;
      final value = jsonDecode(entry.value);
      if (value is! Map || value['locked'] is! bool) {
        throw const ProfileLockException('invalid_response');
      }
      if (prefix == null || !entry.key.startsWith(prefix)) {
        // Another account's note. It had no PIN when this phone last checked,
        // so there is no lock to respect; blocking here left anyone who ever
        // switched accounts unable to back up. A PIN added later on another
        // device can't be seen from here. Signed out stays blocked.
        if (owner != null && value['locked'] == false) continue;
        // It had a PIN. With none of that profile's data on the
        // phone there is nothing to protect right now, so this check skips it.
        // The note itself stays: an older backup can bring the profile's data
        // back, and the next export needs the note to protect it.
        if (await _isEmptyForeignStatus(entry.key)) continue;
        throw const ProfileLockException('backup_other_account');
      }
    }
    if (owner == null) return;
    final status = await _request('status');
    final profiles = status['profiles'];
    if (profiles is! List) {
      throw const ProfileLockException('invalid_response');
    }
    for (final value in profiles) {
      if (value is! Map || value['profile_id'] is! String) {
        throw const ProfileLockException('invalid_response');
      }
      await _cacheStatus(
        value['profile_id'] as String,
        Map<String, dynamic>.from(value),
      );
    }
    await _request('backup_access');
  }
}
