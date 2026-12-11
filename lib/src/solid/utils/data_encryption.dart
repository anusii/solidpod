/// Data encryption utility functions used across the package.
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
/// Authors: Anushka Vidanage, Dawei Chen

library;

import 'dart:convert' show base64, utf8;

import 'package:encrypter_plus/encrypter_plus.dart';

import 'package:solidpod/src/solid/utils/aes_gcm.dart';

// 20261201 dc: the previous default mode SIC/CTR is vulnerable to bit-flipping
// attacks etc., change it to GCM mode instead.
// See https://en.wikipedia.org/wiki/Block_cipher_mode_of_operation#Counter_(CTR)
// AND #Galois/counter_(GCM)

/// Encrypt data using AES with the specified key
///
/// GCM goes through [gcmEncrypt], which is many times quicker than
/// encrypter_plus's and gives the same result; see aes_gcm.dart.

String encryptData(String data, Key key, IV iv, {AESMode mode = AESMode.gcm}) =>
    mode == AESMode.gcm
    ? base64.encode(gcmEncrypt(utf8.encode(data), key: key.bytes, iv: iv.bytes))
    : Encrypter(AES(key, mode: mode)).encrypt(data, iv: iv).base64;

/// Decrypt a ciphertext value
///
/// GCM goes through [gcmDecrypt], as [encryptData] does.

String decryptData(String encData, Key key, IV iv, {required AESMode mode}) =>
    mode == AESMode.gcm
    ? utf8.decode(
        gcmDecrypt(base64.decode(encData), key: key.bytes, iv: iv.bytes),
      )
    : Encrypter(AES(key, mode: mode))
          .decrypt(Encrypted.from64(encData), iv: iv);
