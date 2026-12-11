/// AES-GCM encryption, quickly.
///
///
/// Copyright (C) 2026, Software Innovation Institute, ANU.
///
/// Licensed under the MIT License (the "License").
///
/// License: https://choosealicense.com/licenses/mit/.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
///
/// Authors: Graham Williams

library;

import 'dart:typed_data' show Uint8List;

import 'package:cryptography_plus/cryptography_plus.dart'
    show SecretBox, SecretKeyData, Mac;
import 'package:cryptography_plus/dart.dart' show DartAesGcm;

// 20261212 gjw AES-GCM through encrypter_plus, which is pointycastle's pure
// Dart GCM, takes about 4.7 seconds to encrypt 2.5 MB, even compiled for
// release, so a photo of a couple of megabytes took five seconds or more to
// write to a POD and as long again to read back. cryptography_plus's pure
// Dart GCM does the same in about a quarter of a second, and its output is
// byte for byte the same: the ciphertext followed by the 16-byte tag, as
// encrypter_plus lays it out. So everything already in a POD reads as it
// did, and everything written now reads with the older code too.

/// The length of the authentication tag GCM appends to the ciphertext.

const int gcmTagLength = 16;

DartAesGcm _gcm(int keyLength, int nonceLength) =>
    DartAesGcm(secretKeyLength: keyLength, nonceLength: nonceLength);

/// Encrypt [clearText] with AES-GCM under [key] and [iv], authenticating
/// [aad] along with it, and return the ciphertext followed by the 16-byte
/// tag, exactly as encrypter_plus's GCM does.

Uint8List gcmEncrypt(
  List<int> clearText, {
  required List<int> key,
  required List<int> iv,
  List<int> aad = const <int>[],
}) {
  final box = _gcm(key.length, iv.length).encryptSync(
    clearText,
    secretKeyData: SecretKeyData(key),
    nonce: iv,
    aad: aad,
  );
  final out = Uint8List(box.cipherText.length + gcmTagLength)
    ..setAll(0, box.cipherText)
    ..setAll(box.cipherText.length, box.mac.bytes);
  return out;
}

/// Decrypt [encrypted], the ciphertext followed by its 16-byte tag as
/// [gcmEncrypt] and encrypter_plus's GCM produce it, with AES-GCM under
/// [key] and [iv], checking the tag over it and [aad].
///
/// Throws when the tag does not match, as it will when the ciphertext has
/// been tampered with, cut short or put in the wrong place, or the key is
/// not the one it was encrypted with.

Uint8List gcmDecrypt(
  List<int> encrypted, {
  required List<int> key,
  required List<int> iv,
  List<int> aad = const <int>[],
}) {
  if (encrypted.length < gcmTagLength) {
    throw ArgumentError(
      'AES-GCM ciphertext of ${encrypted.length} bytes is too short to hold '
      'its $gcmTagLength-byte tag',
    );
  }
  final split = encrypted.length - gcmTagLength;
  final clear = _gcm(key.length, iv.length).decryptSync(
    SecretBox(
      encrypted.sublist(0, split),
      nonce: iv,
      mac: Mac(encrypted.sublist(split)),
    ),
    secretKeyData: SecretKeyData(key),
    aad: aad,
  );
  return clear is Uint8List ? clear : Uint8List.fromList(clear);
}
