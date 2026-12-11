// The quicker AES-GCM must be a drop-in for encrypter_plus's: the same
// output for the same input, so that what is already in a POD still reads,
// and what is written now still reads with older versions of solidpod.

import 'dart:convert' show base64, utf8;
import 'dart:math' show Random;
import 'dart:typed_data' show Uint8List;

import 'package:encrypter_plus/encrypter_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:solidpod/src/solid/utils/aes_gcm.dart';
import 'package:solidpod/src/solid/utils/data_encryption.dart';
import 'package:solidpod/src/solid/utils/large_file_helper.dart';

final _random = Random(20261212);

Uint8List _bytes(int n) =>
    Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));

Encrypter _old(Key key) => Encrypter(AES(key, mode: AESMode.gcm));

void main() {
  final key = Key(_bytes(32));
  final iv = IV(_bytes(16));

  group('gcmEncrypt', () {
    for (final size in [0, 1, 15, 16, 17, 1000, 65537]) {
      test('matches encrypter_plus for $size bytes', () {
        final clear = _bytes(size);
        final aad = _bytes(9);
        final ours = gcmEncrypt(clear, key: key.bytes, iv: iv.bytes, aad: aad);
        final theirs = _old(key)
            .encryptBytes(clear, iv: iv, associatedData: aad);
        expect(ours, theirs.bytes);
        expect(gcmDecrypt(ours, key: key.bytes, iv: iv.bytes, aad: aad), clear);
      });
    }

    test('refuses a tampered ciphertext', () {
      final ours = gcmEncrypt(_bytes(100), key: key.bytes, iv: iv.bytes);
      ours[10] ^= 1;
      expect(
        () => gcmDecrypt(ours, key: key.bytes, iv: iv.bytes),
        throwsA(anything),
      );
    });

    test('refuses the wrong associated data', () {
      final ours = gcmEncrypt(
        _bytes(100),
        key: key.bytes,
        iv: iv.bytes,
        aad: [1],
      );
      expect(
        () => gcmDecrypt(ours, key: key.bytes, iv: iv.bytes, aad: [2]),
        throwsA(anything),
      );
    });

    test('refuses a ciphertext too short to hold its tag', () {
      expect(
        () => gcmDecrypt(_bytes(5), key: key.bytes, iv: iv.bytes),
        throwsArgumentError,
      );
    });
  });

  group('encryptData and decryptData in GCM', () {
    final text = 'Photos 📷 of Canberra, été, 東京 — and a long line. ' * 50;

    test('encrypt as encrypter_plus did', () {
      expect(
        encryptData(text, key, iv),
        _old(key).encrypt(text, iv: iv).base64,
      );
    });

    test('decrypt what encrypter_plus encrypted', () {
      final theirs = _old(key).encrypt(text, iv: iv).base64;
      expect(decryptData(theirs, key, iv, mode: AESMode.gcm), text);
    });

    test('encrypter_plus decrypts what is encrypted now', () {
      final ours = encryptData(text, key, iv);
      expect(_old(key).decrypt(Encrypted.from64(ours), iv: iv), text);
    });

    test('leave the other modes to encrypter_plus', () {
      for (final mode in [AESMode.sic, AESMode.cbc]) {
        final ours = encryptData(text, key, iv, mode: mode);
        expect(
          ours,
          Encrypter(AES(key, mode: mode)).encrypt(text, iv: iv).base64,
        );
        expect(decryptData(ours, key, iv, mode: mode), text);
      }
    });

    test('round trip an empty string', () {
      expect(
        decryptData(encryptData('', key, iv), key, iv, mode: AESMode.gcm),
        '',
      );
    });
  });

  group('encryptChunk and decryptChunk', () {
    test('read chunks written by the earlier encrypter_plus code', () {
      // As write_large_file did before: the chunk IV is the base IV with the
      // chunk index XORed into its last eight bytes, and the AAD is the
      // index and whether it is the last.

      final chunk = _bytes(70000);
      final ours = encryptChunk(
        key: key,
        baseIv: iv,
        chunkIndex: 3,
        isLast: true,
        bytes: chunk,
      );
      expect(
        decryptChunk(
          key: key,
          baseIv: iv,
          chunkIndex: 3,
          isLast: true,
          bytes: ours,
        ),
        chunk,
      );

      final ivBytes = Uint8List.fromList(iv.bytes);
      ivBytes[15] ^= 3;
      final aad = Uint8List(9)
        ..[7] = 3
        ..[8] = 1;
      final theirs = _old(key)
          .encryptBytes(chunk, iv: IV(ivBytes), associatedData: aad);
      expect(ours, theirs.bytes);
    });

    test('refuse a chunk read as if it were another', () {
      final ours = encryptChunk(
        key: key,
        baseIv: iv,
        chunkIndex: 0,
        isLast: false,
        bytes: _bytes(100),
      );
      expect(
        () => decryptChunk(
          key: key,
          baseIv: iv,
          chunkIndex: 0,
          isLast: true,
          bytes: ours,
        ),
        throwsA(anything),
      );
    });
  });

  test('base64 of a GCM payload is plain base64', () {
    final ours = encryptData('x', key, iv);
    expect(base64.decode(ours).length, utf8.encode('x').length + gcmTagLength);
  });
}
