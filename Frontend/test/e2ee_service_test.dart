import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voidchat/core/crypto/e2ee_service.dart';
import 'package:voidchat/features/chats/chat_models.dart';

void main() {
  test('E2EE 1:1 prekey verification and encrypt/decrypt roundtrip', () async {
    final alice = E2eeService(vault: InMemoryKeyVault());
    final bob = E2eeService(vault: InMemoryKeyVault());

    final aliceBundle = await alice.ensureLocalBundle(oneTimePrekeyCount: 5);
    final bobBundle = await bob.ensureLocalBundle(oneTimePrekeyCount: 5);

    expect(
      await alice.verifyPrekeyBundle(
        identityPubKeyB64: bobBundle.identityPubKey,
        signedPrekeyPubB64: bobBundle.signedPrekeyPub,
        signedPrekeySigB64: bobBundle.signedPrekeySig,
      ),
      isTrue,
    );

    expect(
      await alice.verifyPrekeyBundle(
        identityPubKeyB64: aliceBundle.identityPubKey,
        signedPrekeyPubB64: bobBundle.signedPrekeyPub,
        signedPrekeySigB64: bobBundle.signedPrekeySig,
      ),
      isFalse,
    );

    const secretText = 'Meet at 00:00 — zero metadata.';
    final env = await alice.encryptForRecipient(
      plaintext: secretText,
      recipientSignedPrekeyPubB64: bobBundle.signedPrekeyPub,
      recipientIdentityPubKeyB64: bobBundle.identityPubKey,
      recipientSignedPrekeySigB64: bobBundle.signedPrekeySig,
    );

    expect(env.ciphertext, isNot(contains(secretText)));

    final decrypted = await bob.decryptFromSender(
      ciphertextB64: env.ciphertext,
      nonceB64: env.nonce,
      ephemeralPubKeyB64: env.ephemeralPubKey,
    );
    expect(decrypted, equals(secretText));

    // Tampered ciphertext must fail authentication.
    final tampered = Uint8List.fromList(base64Decode(env.ciphertext));
    tampered[0] ^= 0xFF;
    expect(
      () => bob.decryptFromSender(
        ciphertextB64: base64Encode(tampered),
        nonceB64: env.nonce,
        ephemeralPubKeyB64: env.ephemeralPubKey,
      ),
      throwsA(anything),
    );
  });

  test('E2EE media blob encrypt/decrypt roundtrip', () async {
    final service = E2eeService(vault: InMemoryKeyVault());
    final raw = Uint8List.fromList(List<int>.generate(2048, (i) => i % 256));

    final encrypted = await service.encryptMediaBlob(raw);
    expect(encrypted.ciphertextBytes.length, equals(raw.length + 16));
    expect(encrypted.ciphertextBytes, isNot(equals(raw)));

    final decrypted = await service.decryptMediaBlob(
      ciphertextBytes: encrypted.ciphertextBytes,
      keyBase64: encrypted.keyBase64,
      nonceBase64: encrypted.nonceBase64,
    );
    expect(decrypted, equals(raw));
  });

  test('GroupE2eeEnvelope allows every member (including sender) to decrypt',
      () async {
    final alice = E2eeService(vault: InMemoryKeyVault());
    final bob = E2eeService(vault: InMemoryKeyVault());
    final carol = E2eeService(vault: InMemoryKeyVault());

    final aliceBundle = await alice.ensureLocalBundle(oneTimePrekeyCount: 2);
    final bobBundle = await bob.ensureLocalBundle(oneTimePrekeyCount: 2);
    final carolBundle = await carol.ensureLocalBundle(oneTimePrekeyCount: 2);

    const payload = 'Group encrypted payload';
    final ciphertext = await GroupE2eeEnvelope.encrypt(
      e2ee: alice,
      plaintext: payload,
      recipientBundles: [
        PeerKeyBundle(
          userId: 'alice',
          deviceId: 'd1',
          identityPubKey: aliceBundle.identityPubKey,
          signedPrekeyPub: aliceBundle.signedPrekeyPub,
          signedPrekeySig: aliceBundle.signedPrekeySig,
        ),
        PeerKeyBundle(
          userId: 'bob',
          deviceId: 'd2',
          identityPubKey: bobBundle.identityPubKey,
          signedPrekeyPub: bobBundle.signedPrekeyPub,
          signedPrekeySig: bobBundle.signedPrekeySig,
        ),
        PeerKeyBundle(
          userId: 'carol',
          deviceId: 'd3',
          identityPubKey: carolBundle.identityPubKey,
          signedPrekeyPub: carolBundle.signedPrekeyPub,
          signedPrekeySig: carolBundle.signedPrekeySig,
        ),
      ],
    );

    expect(
      GroupE2eeEnvelope.isGroupCiphertext(
        ciphertext,
        GroupE2eeEnvelope.markerNonce,
      ),
      isTrue,
    );
    expect(ciphertext, isNot(contains(payload)));

    expect(
      await GroupE2eeEnvelope.decrypt(
        e2ee: alice,
        selfUserId: 'alice',
        ciphertext: ciphertext,
      ),
      equals(payload),
    );
    expect(
      await GroupE2eeEnvelope.decrypt(
        e2ee: bob,
        selfUserId: 'bob',
        ciphertext: ciphertext,
      ),
      equals(payload),
    );
    expect(
      await GroupE2eeEnvelope.decrypt(
        e2ee: carol,
        selfUserId: 'carol',
        ciphertext: ciphertext,
      ),
      equals(payload),
    );
  });

  test('Safety fingerprint is symmetric across peers', () async {
    final alice = E2eeService(vault: InMemoryKeyVault());
    final bob = E2eeService(vault: InMemoryKeyVault());
    final pubA = await alice.getIdentityPublicKey();
    final pubB = await bob.getIdentityPublicKey();

    final fpAB = await alice.computeSafetyFingerprint(pubA, pubB);
    final fpBA = await bob.computeSafetyFingerprint(pubB, pubA);
    expect(fpAB, equals(fpBA));
  });

  test('Password-encrypted key backup restores identical E2EE identity after wipe',
      () async {
    final vault = InMemoryKeyVault();
    final alice = E2eeService(vault: vault);
    final original = await alice.ensureLocalBundle(oneTimePrekeyCount: 4);

    // Encrypt a message addressed to Alice before wiping her vault.
    final sender = E2eeService(vault: InMemoryKeyVault());
    final env = await sender.encryptForRecipient(
      plaintext: 'Old message survives reinstall',
      recipientSignedPrekeyPubB64: original.signedPrekeyPub,
      recipientIdentityPubKeyB64: original.identityPubKey,
      recipientSignedPrekeySigB64: original.signedPrekeySig,
    );

    final backupJson = await alice.exportEncryptedKeyBackup('StrongPass!2026');
    await alice.wipeKeys();

    // Wrong password must fail authentication without restoring keys.
    expect(
      () => alice.importEncryptedKeyBackup(backupJson, 'WrongPassword!'),
      throwsA(anything),
    );

    // Correct password restores identical identity + signed prekey and decrypts old message.
    final restored = await alice.importEncryptedKeyBackup(
      backupJson,
      'StrongPass!2026',
    );
    expect(restored.identityPubKey, equals(original.identityPubKey));
    expect(restored.signedPrekeyPub, equals(original.signedPrekeyPub));

    final decrypted = await alice.decryptFromSender(
      ciphertextB64: env.ciphertext,
      nonceB64: env.nonce,
      ephemeralPubKeyB64: env.ephemeralPubKey,
    );
    expect(decrypted, equals('Old message survives reinstall'));
  });

  test('Dual-recipient 1:1 encryptForMultiple lets both sender and recipient decrypt',
      () async {
    final alice = E2eeService(vault: InMemoryKeyVault());
    final bob = E2eeService(vault: InMemoryKeyVault());
    final eve = E2eeService(vault: InMemoryKeyVault());

    final aliceBundle = await alice.ensureLocalBundle(oneTimePrekeyCount: 2);
    final bobBundle = await bob.ensureLocalBundle(oneTimePrekeyCount: 2);
    await eve.ensureLocalBundle(oneTimePrekeyCount: 2);

    const secret = 'Both sides can always decrypt this DM.';
    final payload = await alice.encryptForMultiple(
      plaintext: secret,
      recipientPubKeys: <String, String>{
        'alice': aliceBundle.signedPrekeyPub,
        'bob': bobBundle.signedPrekeyPub,
      },
    );

    expect(payload, isNot(contains(secret)));
    expect(
      await alice.decryptForSelf(payloadJson: payload, selfUserId: 'alice'),
      equals(secret),
    );
    expect(
      await bob.decryptForSelf(payloadJson: payload, selfUserId: 'bob'),
      equals(secret),
    );
    expect(
      () => eve.decryptForSelf(payloadJson: payload, selfUserId: 'eve'),
      throwsA(anything),
    );
  });
}
