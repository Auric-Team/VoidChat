import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Abstraction over secret persistence so unit tests can inject
/// [InMemoryKeyVault] without platform channels.
abstract interface class KeyVault {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> deleteAll();
}

/// Platform keystore/keychain-backed secret storage.
class SecureKeyVault implements KeyVault {
  SecureKeyVault([FlutterSecureStorage? storage])
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(),
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

/// In-memory vault strictly for unit tests and ephemeral environments.
class InMemoryKeyVault implements KeyVault {
  final Map<String, String> _store = <String, String>{};

  @override
  Future<String?> read(String key) async => _store[key];

  @override
  Future<void> write(String key, String value) async {
    _store[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _store.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    _store.clear();
  }
}

/// Public prekey bundle uploaded to the server during register/login/rotation.
class PublicKeyBundle {
  const PublicKeyBundle({
    required this.identityPubKey,
    required this.signedPrekeyPub,
    required this.signedPrekeySig,
    required this.oneTimePrekeys,
  });

  final String identityPubKey;
  final String signedPrekeyPub;
  final String signedPrekeySig;
  final List<String> oneTimePrekeys;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'identityPubKey': identityPubKey,
        'signedPrekeyPub': signedPrekeyPub,
        'signedPrekeySig': signedPrekeySig,
        'oneTimePrekeys': oneTimePrekeys,
      };
}

/// Encrypted message envelope compatible with VoidChat's server wire format.
class EncryptedEnvelope {
  const EncryptedEnvelope({
    required this.ciphertext,
    required this.nonce,
    required this.ephemeralPubKey,
  });

  final String ciphertext;
  final String nonce;
  final String ephemeralPubKey;
}

/// Encrypted binary media blob with a random 256-bit symmetric key.
class EncryptedMediaBlob {
  const EncryptedMediaBlob({
    required this.ciphertextBytes,
    required this.keyBase64,
    required this.nonceBase64,
  });

  final Uint8List ciphertextBytes;
  final String keyBase64;
  final String nonceBase64;
}

/// Real X25519 + Ed25519 + HKDF-SHA256 + AES-256-GCM end-to-end encryption.
///
/// Private key material never leaves [KeyVault] (Android Keystore / iOS Keychain).
class E2eeService {
  E2eeService({KeyVault? vault}) : _vault = vault ?? SecureKeyVault();

  static const String _identitySeedKey = 'voidchat.e2ee.identity_seed';
  static const String _signedPrekeySeedKey = 'voidchat.e2ee.signed_prekey_seed';
  static const String _oneTimePrekeysKey = 'voidchat.e2ee.otp_seeds';

  static final List<int> _hkdfSalt = utf8.encode('voidchat-e2ee-v1');
  static final List<int> _hkdfMsgInfo = utf8.encode('voidchat-msg-aes256gcm');
  static const int _backupPbkdf2Iterations = 100000;
  static const int _backupSaltLength = 16;

  final KeyVault _vault;
  final Ed25519 _ed25519 = Ed25519();
  final X25519 _x25519 = X25519();
  final AesGcm _aesGcm = AesGcm.with256bits();
  final Hkdf _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  final Pbkdf2 _pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: _backupPbkdf2Iterations,
    bits: 256,
  );
  final Sha256 _sha256 = Sha256();
  final math.Random _csprng = math.Random.secure();

  static const int _gcmMacLength = 16;

  /// Ensures identity + signed prekey + initial one-time prekeys exist and
  /// returns the public bundle to register with the backend.
  Future<PublicKeyBundle> ensureLocalBundle({int oneTimePrekeyCount = 20}) async {
    final identityPair = await _getOrCreateIdentityKeyPair();
    final signedPrekeyPair = await _getOrCreateSignedPrekeyPair();

    final identityPub = await identityPair.extractPublicKey();
    final signedPub = await signedPrekeyPair.extractPublicKey();

    final signature = await _ed25519.sign(
      signedPub.bytes,
      keyPair: identityPair,
    );

    final otpPubs = await _ensureOneTimePrekeys(targetCount: oneTimePrekeyCount);

    return PublicKeyBundle(
      identityPubKey: base64Encode(identityPub.bytes),
      signedPrekeyPub: base64Encode(signedPub.bytes),
      signedPrekeySig: base64Encode(signature.bytes),
      oneTimePrekeys: otpPubs,
    );
  }

  /// Returns this device's Ed25519 identity public key (base64), creating one
  /// if not yet initialized.
  Future<String> getIdentityPublicKey() async {
    final pair = await _getOrCreateIdentityKeyPair();
    final pub = await pair.extractPublicKey();
    return base64Encode(pub.bytes);
  }

  /// Returns this device's X25519 signed prekey public key (base64).
  Future<String> getSignedPrekeyPublicKey() async {
    final pair = await _getOrCreateSignedPrekeyPair();
    final pub = await pair.extractPublicKey();
    return base64Encode(pub.bytes);
  }

  /// Generates a fresh batch of X25519 one-time prekeys, stores their private
  /// seeds securely, and returns their base64 public keys.
  Future<List<String>> generateOneTimePrekeys({int count = 20}) async {
    final existing = await _readOtpSeedMap();
    final createdPubs = <String>[];

    for (var i = 0; i < count; i++) {
      final pair = await _x25519.newKeyPair();
      final pub = await pair.extractPublicKey();
      final seed = await pair.extractPrivateKeyBytes();
      final pubB64 = base64Encode(pub.bytes);
      existing[pubB64] = base64Encode(seed);
      createdPubs.add(pubB64);
    }

    await _vault.write(_oneTimePrekeysKey, jsonEncode(existing));
    return createdPubs;
  }

  /// Verifies that a peer's [signedPrekeyPubB64] was genuinely signed by
  /// their Ed25519 [identityPubKeyB64].
  Future<bool> verifyPrekeyBundle({
    required String identityPubKeyB64,
    required String signedPrekeyPubB64,
    required String signedPrekeySigB64,
  }) async {
    try {
      final identityPub = SimplePublicKey(
        base64Decode(identityPubKeyB64),
        type: KeyPairType.ed25519,
      );
      final signedPubBytes = base64Decode(signedPrekeyPubB64);
      final sigBytes = base64Decode(signedPrekeySigB64);

      return await _ed25519.verify(
        signedPubBytes,
        signature: Signature(sigBytes, publicKey: identityPub),
      );
    } catch (_) {
      return false;
    }
  }

  /// Encrypts UTF-8 [plaintext] for a recipient using a fresh ephemeral X25519
  /// keypair -> HKDF-SHA256 -> AES-256-GCM.
  ///
  /// When [recipientIdentityPubKeyB64] and [recipientSignedPrekeySigB64] are
  /// provided, the prekey signature is verified before encrypting.
  Future<EncryptedEnvelope> encryptForRecipient({
    required String plaintext,
    required String recipientSignedPrekeyPubB64,
    String? recipientIdentityPubKeyB64,
    String? recipientSignedPrekeySigB64,
  }) async {
    if (recipientIdentityPubKeyB64 != null &&
        recipientSignedPrekeySigB64 != null) {
      final valid = await verifyPrekeyBundle(
        identityPubKeyB64: recipientIdentityPubKeyB64,
        signedPrekeyPubB64: recipientSignedPrekeyPubB64,
        signedPrekeySigB64: recipientSignedPrekeySigB64,
      );
      if (!valid) {
        throw StateError('Recipient signed prekey signature verification failed.');
      }
    }

    final recipientPub = SimplePublicKey(
      base64Decode(recipientSignedPrekeyPubB64),
      type: KeyPairType.x25519,
    );

    final ephemeralPair = await _x25519.newKeyPair();
    final ephemeralPub = await ephemeralPair.extractPublicKey();
    final secretKey = await _deriveSharedAesKey(
      localPair: ephemeralPair,
      remotePub: recipientPub,
    );

    final nonce = _aesGcm.newNonce();
    final secretBox = await _aesGcm.encrypt(
      utf8.encode(plaintext),
      secretKey: secretKey,
      nonce: nonce,
    );

    final combined = Uint8List(secretBox.cipherText.length + secretBox.mac.bytes.length)
      ..setAll(0, secretBox.cipherText)
      ..setAll(secretBox.cipherText.length, secretBox.mac.bytes);

    return EncryptedEnvelope(
      ciphertext: base64Encode(combined),
      nonce: base64Encode(secretBox.nonce),
      ephemeralPubKey: base64Encode(ephemeralPub.bytes),
    );
  }

  /// Decrypts an incoming [EncryptedEnvelope] addressed to this device.
  ///
  /// Attempts the active signed prekey first, then any stored one-time prekeys.
  Future<String> decryptFromSender({
    required String ciphertextB64,
    required String nonceB64,
    required String ephemeralPubKeyB64,
  }) async {
    final combined = base64Decode(ciphertextB64);
    if (combined.length < _gcmMacLength) {
      throw const FormatException('Ciphertext shorter than GCM authentication tag.');
    }

    final cipherBytes = combined.sublist(0, combined.length - _gcmMacLength);
    final macBytes = combined.sublist(combined.length - _gcmMacLength);
    final nonce = base64Decode(nonceB64);
    final remotePub = SimplePublicKey(
      base64Decode(ephemeralPubKeyB64),
      type: KeyPairType.x25519,
    );

    final box = SecretBox(
      cipherBytes,
      nonce: nonce,
      mac: Mac(macBytes),
    );

    final signedPair = await _getOrCreateSignedPrekeyPair();
    try {
      final key = await _deriveSharedAesKey(
        localPair: signedPair,
        remotePub: remotePub,
      );
      final clear = await _aesGcm.decrypt(box, secretKey: key);
      return utf8.decode(clear);
    } on SecretBoxAuthenticationError {
      // Fallback: check retained one-time prekeys if sender used one.
      final otpMap = await _readOtpSeedMap();
      for (final entry in otpMap.entries) {
        try {
          final otpPair = await _x25519.newKeyPairFromSeed(base64Decode(entry.value));
          final key = await _deriveSharedAesKey(
            localPair: otpPair,
            remotePub: remotePub,
          );
          final clear = await _aesGcm.decrypt(box, secretKey: key);
          return utf8.decode(clear);
        } on SecretBoxAuthenticationError {
          continue;
        }
      }
      rethrow;
    }
  }

  /// Encrypts raw media bytes with a random 256-bit AES-GCM key.
  /// Send [EncryptedMediaBlob.keyBase64] and [EncryptedMediaBlob.nonceBase64]
  /// inside the E2EE message envelope so the server never sees plaintext media.
  Future<EncryptedMediaBlob> encryptMediaBlob(Uint8List plaintextBytes) async {
    final secretKey = await _aesGcm.newSecretKey();
    final keyBytes = await secretKey.extractBytes();
    final nonce = _aesGcm.newNonce();
    final secretBox = await _aesGcm.encrypt(
      plaintextBytes,
      secretKey: secretKey,
      nonce: nonce,
    );

    final combined = Uint8List(secretBox.cipherText.length + secretBox.mac.bytes.length)
      ..setAll(0, secretBox.cipherText)
      ..setAll(secretBox.cipherText.length, secretBox.mac.bytes);

    return EncryptedMediaBlob(
      ciphertextBytes: combined,
      keyBase64: base64Encode(keyBytes),
      nonceBase64: base64Encode(secretBox.nonce),
    );
  }

  /// Decrypts raw media bytes using the symmetric key and nonce delivered in
  /// the E2EE message envelope.
  Future<Uint8List> decryptMediaBlob({
    required Uint8List ciphertextBytes,
    required String keyBase64,
    required String nonceBase64,
  }) async {
    if (ciphertextBytes.length < _gcmMacLength) {
      throw const FormatException('Encrypted media blob shorter than GCM tag.');
    }

    final cipherBytes = ciphertextBytes.sublist(0, ciphertextBytes.length - _gcmMacLength);
    final macBytes = ciphertextBytes.sublist(ciphertextBytes.length - _gcmMacLength);
    final secretKey = SecretKey(base64Decode(keyBase64));
    final box = SecretBox(
      cipherBytes,
      nonce: base64Decode(nonceBase64),
      mac: Mac(macBytes),
    );

    final clear = await _aesGcm.decrypt(box, secretKey: secretKey);
    return Uint8List.fromList(clear);
  }

  /// Deterministic hex/grouped safety fingerprint for verifying identity keys.
  Future<String> computeSafetyFingerprint(
    String identityPubA,
    String identityPubB,
  ) async {
    final ordered = <String>[identityPubA, identityPubB]..sort();
    final digest = await _sha256.hash(utf8.encode(ordered.join(':')));
    final hex = digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join();
    final groups = <String>[];
    for (var i = 0; i < 40 && i + 4 <= hex.length; i += 4) {
      groups.add(hex.substring(i, i + 4));
    }
    return groups.join(' ');
  }

  /// Formats a single identity public key into a readable verification fingerprint.
  Future<String> formatIdentityFingerprint(String identityPubB64) async {
    final digest = await _sha256.hash(base64Decode(identityPubB64));
    final hex = digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
        .join();
    final groups = <String>[];
    for (var i = 0; i < 32 && i + 4 <= hex.length; i += 4) {
      groups.add(hex.substring(i, i + 4));
    }
    return groups.join(' ');
  }

  /// Encrypts a message once with a random AES-256-GCM key and wraps that key
  /// for every participant's X25519 signed prekey (`userId -> signedPrekeyPubB64`).
  ///
  /// Include both `self` and `peer` for 1:1 DMs so either side can decrypt
  /// historical messages after reinstall or on a second device.
  /// Returns a JSON envelope string compatible with [decryptForSelf] and
  /// `GroupE2eeEnvelope.decrypt`.
  Future<String> encryptForMultiple({
    required String plaintext,
    required Map<String, String> recipientPubKeys,
  }) async {
    if (recipientPubKeys.isEmpty) {
      throw ArgumentError.value(
        recipientPubKeys,
        'recipientPubKeys',
        'At least one recipient public key is required.',
      );
    }

    final blob = await encryptMediaBlob(
      Uint8List.fromList(utf8.encode(plaintext)),
    );
    final keyPayload = jsonEncode(<String, String>{
      'k': blob.keyBase64,
      'n': blob.nonceBase64,
    });

    final wrapped = <String, Map<String, String>>{};
    for (final entry in recipientPubKeys.entries) {
      final env = await encryptForRecipient(
        plaintext: keyPayload,
        recipientSignedPrekeyPubB64: entry.value,
      );
      wrapped[entry.key] = <String, String>{
        'ct': env.ciphertext,
        'n': env.nonce,
        'epk': env.ephemeralPubKey,
      };
    }

    return jsonEncode(<String, dynamic>{
      'v': 1,
      'grp': true,
      'ct': base64Encode(blob.ciphertextBytes),
      'n': blob.nonceBase64,
      'keys': wrapped,
    });
  }

  /// Decrypts a multi-recipient envelope produced by [encryptForMultiple] (or
  /// `GroupE2eeEnvelope.encrypt`) addressed to [selfUserId].
  Future<String> decryptForSelf({
    required String payloadJson,
    required String selfUserId,
  }) async {
    final decoded = jsonDecode(payloadJson);
    if (decoded is! Map<String, dynamic> || decoded['grp'] != true) {
      throw const FormatException('Invalid multi-recipient E2EE envelope.');
    }
    final keys = decoded['keys'];
    if (keys is! Map<String, dynamic>) {
      throw const FormatException('Missing wrapped keys map.');
    }
    final mine = keys[selfUserId];
    if (mine is! Map<String, dynamic>) {
      throw StateError('No wrapped message key found for user $selfUserId.');
    }

    final unwrappedJson = await decryptFromSender(
      ciphertextB64: mine['ct'] as String,
      nonceB64: mine['n'] as String,
      ephemeralPubKeyB64: mine['epk'] as String,
    );
    final keyMap = jsonDecode(unwrappedJson) as Map<String, dynamic>;
    final clearBytes = await decryptMediaBlob(
      ciphertextBytes: base64Decode(decoded['ct'] as String),
      keyBase64: keyMap['k'] as String,
      nonceBase64: keyMap['n'] as String,
    );
    return utf8.decode(clearBytes);
  }

  /// Exports this device's Ed25519 identity seed and X25519 signed prekey seed
  /// encrypted with a password-derived key (PBKDF2-HMAC-SHA256 100k + AES-256-GCM).
  Future<String> exportEncryptedKeyBackup(String password) async {
    final identityPair = await _getOrCreateIdentityKeyPair();
    final signedPrekeyPair = await _getOrCreateSignedPrekeyPair();
    final identitySeed = await identityPair.extractPrivateKeyBytes();
    final signedPrekeySeed = await signedPrekeyPair.extractPrivateKeyBytes();

    final salt = List<int>.generate(
      _backupSaltLength,
      (_) => _csprng.nextInt(256),
      growable: false,
    );
    final derivedKey = await _pbkdf2.deriveKeyFromPassword(
      password: password,
      nonce: salt,
    );

    final payload = jsonEncode(<String, String>{
      'identitySeed': base64Encode(identitySeed),
      'signedPrekeySeed': base64Encode(signedPrekeySeed),
    });

    final nonce = _aesGcm.newNonce();
    final box = await _aesGcm.encrypt(
      utf8.encode(payload),
      secretKey: derivedKey,
      nonce: nonce,
    );
    final combined = Uint8List(box.cipherText.length + box.mac.bytes.length)
      ..setAll(0, box.cipherText)
      ..setAll(box.cipherText.length, box.mac.bytes);

    return jsonEncode(<String, dynamic>{
      'v': 1,
      'salt': base64Encode(salt),
      'nonce': base64Encode(box.nonce),
      'ct': base64Encode(combined),
    });
  }

  /// Decrypts a backup created by [exportEncryptedKeyBackup], persists the
  /// restored private seeds into [KeyVault], and returns the matching
  /// [PublicKeyBundle]. Throws [SecretBoxAuthenticationError] on wrong password.
  Future<PublicKeyBundle> importEncryptedKeyBackup(
    String backupJson,
    String password,
  ) async {
    final decoded = jsonDecode(backupJson);
    if (decoded is! Map<String, dynamic> || decoded['v'] != 1) {
      throw const FormatException('Unsupported key backup format.');
    }

    final salt = base64Decode(decoded['salt'] as String);
    final nonce = base64Decode(decoded['nonce'] as String);
    final combined = base64Decode(decoded['ct'] as String);
    if (combined.length < _gcmMacLength) {
      throw const FormatException('Key backup ciphertext is truncated.');
    }

    final derivedKey = await _pbkdf2.deriveKeyFromPassword(
      password: password,
      nonce: salt,
    );

    final cipherBytes = combined.sublist(0, combined.length - _gcmMacLength);
    final macBytes = combined.sublist(combined.length - _gcmMacLength);
    final clearBytes = await _aesGcm.decrypt(
      SecretBox(cipherBytes, nonce: nonce, mac: Mac(macBytes)),
      secretKey: derivedKey,
    );

    final seedMap = jsonDecode(utf8.decode(clearBytes));
    if (seedMap is! Map<String, dynamic>) {
      throw const FormatException('Corrupt key backup payload.');
    }
    final identitySeedB64 = seedMap['identitySeed'];
    final signedPrekeySeedB64 = seedMap['signedPrekeySeed'];
    if (identitySeedB64 is! String || signedPrekeySeedB64 is! String) {
      throw const FormatException('Missing key seeds in backup payload.');
    }

    // Validate seeds parse cleanly before overwriting the local vault.
    await _ed25519.newKeyPairFromSeed(base64Decode(identitySeedB64));
    await _x25519.newKeyPairFromSeed(base64Decode(signedPrekeySeedB64));

    await _vault.write(_identitySeedKey, identitySeedB64);
    await _vault.write(_signedPrekeySeedKey, signedPrekeySeedB64);

    return ensureLocalBundle();
  }

  /// Wipes all stored private key material on sign-out.
  Future<void> wipeKeys() async {
    await _vault.delete(_identitySeedKey);
    await _vault.delete(_signedPrekeySeedKey);
    await _vault.delete(_oneTimePrekeysKey);
  }

  Future<SecretKey> _deriveSharedAesKey({
    required SimpleKeyPair localPair,
    required SimplePublicKey remotePub,
  }) async {
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: localPair,
      remotePublicKey: remotePub,
    );
    return _hkdf.deriveKey(
      secretKey: sharedSecret,
      nonce: _hkdfSalt,
      info: _hkdfMsgInfo,
    );
  }

  Future<SimpleKeyPair> _getOrCreateIdentityKeyPair() async {
    final existing = await _vault.read(_identitySeedKey);
    if (existing != null && existing.isNotEmpty) {
      return _ed25519.newKeyPairFromSeed(base64Decode(existing));
    }
    final pair = await _ed25519.newKeyPair();
    final seed = await pair.extractPrivateKeyBytes();
    await _vault.write(_identitySeedKey, base64Encode(seed));
    return pair;
  }

  Future<SimpleKeyPair> _getOrCreateSignedPrekeyPair() async {
    final existing = await _vault.read(_signedPrekeySeedKey);
    if (existing != null && existing.isNotEmpty) {
      return _x25519.newKeyPairFromSeed(base64Decode(existing));
    }
    final pair = await _x25519.newKeyPair();
    final seed = await pair.extractPrivateKeyBytes();
    await _vault.write(_signedPrekeySeedKey, base64Encode(seed));
    return pair;
  }

  Future<List<String>> _ensureOneTimePrekeys({required int targetCount}) async {
    final map = await _readOtpSeedMap();
    if (map.length < targetCount) {
      await generateOneTimePrekeys(count: targetCount - map.length);
      final refreshed = await _readOtpSeedMap();
      return refreshed.keys.toList(growable: false);
    }
    return map.keys.toList(growable: false);
  }

  Future<Map<String, String>> _readOtpSeedMap() async {
    final raw = await _vault.read(_oneTimePrekeysKey);
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, String>{};
      return decoded.map(
        (key, value) => MapEntry(key.toString(), value.toString()),
      );
    } catch (_) {
      return <String, String>{};
    }
  }
}
