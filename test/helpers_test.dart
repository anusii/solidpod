// Unit tests for solidpod's pure helpers.
//
// Runs without a live Pod: name validation, path helpers and the AES
// round trip, none of which touch the network.

import 'package:encrypter_plus/encrypter_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:solidpod/src/solid/utils/data_encryption.dart';
import 'package:solidpod/src/solid/utils/misc.dart';

void main() {
  group('validateContainerName', () {
    test('accepts a plain name', () {
      expect(() => validateContainerName('notes_2026'), returnsNormally);
    });

    test('rejects an empty or blank name', () {
      expect(() => validateContainerName('  '), throwsArgumentError);
    });

    test('rejects a leading dot', () {
      expect(() => validateContainerName('.hidden'), throwsArgumentError);
    });

    test('rejects spaces and special characters', () {
      expect(() => validateContainerName('my notes'), throwsArgumentError);
      expect(() => validateContainerName('a#b'), throwsArgumentError);
    });
  });

  group('getResAclFile', () {
    const url = 'https://pod.example/app/data/file.ttl';

    test('appends .acl to a file', () {
      expect(getResAclFile(url), '$url.acl');
    });

    test('appends /.acl to a directory', () {
      expect(
        getResAclFile('https://pod.example/app', false),
        'https://pod.example/app/.acl',
      );
    });

    test('leaves an acl url unchanged', () {
      expect(getResAclFile('$url.acl'), '$url.acl');
    });
  });

  group('isDir', () {
    test('treats a trailing slash or no extension as a directory', () {
      expect(isDir('app/data/'), isTrue);
      expect(isDir('app/data'), isTrue);
    });

    test('treats a name with an extension as a file', () {
      expect(isDir('app/data/file.ttl'), isFalse);
    });
  });

  group('encryptData / decryptData', () {
    final key = Key.fromUtf8('0123456789abcdef0123456789abcdef');
    final iv = IV.fromLength(16);

    test('round trips the plaintext with the default GCM mode', () {
      const plain = 'Private data for the Pod.';
      final enc = encryptData(plain, key, iv);
      expect(enc, isNot(plain));
      expect(decryptData(enc, key, iv, mode: AESMode.gcm), plain);
    });
  });
}
