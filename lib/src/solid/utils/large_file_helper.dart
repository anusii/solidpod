/// Helper functions to upload, download, and delete large files in PODs.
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
/// Authors: Dawei Chen, Anushka Vidanage

library;

import 'dart:typed_data' show Uint8List, ByteData, Endian;

import 'package:encrypter_plus/encrypter_plus.dart';

// Return the URL of directory storing the chunked data
// A hidden directory (starts with .) to hide the clutter
String getChunkDirPath(String remoteFilePath) {
  final items = remoteFilePath.split('/');
  final parentUrl = items.getRange(0, items.length - 1).join('/');
  return '$parentUrl/.${items.last}.chunks/';
}

// Chunk directory initialisation file name
String getChunkDirInitFileName() => '.init.ttl';

// Derives a unique 16-byte IV for [chunkIndex] by XORing with [baseIv]
IV _deriveChunkIv(IV baseIv, int chunkIndex) {
  if (baseIv.bytes.length != 16) {
    throw ArgumentError(
      'Expected a 16-byte base IV, got ${baseIv.bytes.length}',
    );
  }

  const bytesCount = 8;
  final indexBytes = ByteData(bytesCount)..setUint64(0, chunkIndex, Endian.big);
  final nonce = Uint8List.fromList(baseIv.bytes);
  // XOR the 8-byte big-endian chunk index into bytes 8..15 of the 16-byte IV
  for (int i = 0; i < bytesCount; i++) {
    nonce[8 + i] ^= indexBytes.getUint8(i);
  }
  return IV(nonce);
}

// Builds additional authenticated data (AAD) containing the 8-byte chunk index and 1-byte isLast flag
Uint8List _buildAad(int chunkIndex, bool isLast) {
  final aad = ByteData(9);
  aad.setUint64(0, chunkIndex, Endian.big);
  aad.setUint8(8, isLast ? 1 : 0);
  return aad.buffer.asUint8List();
}

// Encrypts a single chunk; returns Bytes (ciphertext + 16-byte GCM tag)
// `encrypter.encryptBytes` appends the 16-byte GCM tag automatically
Uint8List encryptChunk({
  required Encrypter encrypter,
  required IV baseIv,
  required int chunkIndex,
  required bool isLast,
  required List<int> bytes,
}) => encrypter
    .encryptBytes(
      bytes,
      iv: _deriveChunkIv(baseIv, chunkIndex),
      associatedData: _buildAad(chunkIndex, isLast),
    )
    .bytes;

// Decrypts a chunk and verifies its 16-byte GCM tag & AAD
// `encrypter.decryptBytes` throws `InvalidCipherTextException`
// if the ciphertext is tampered, truncated, or reordered.
Uint8List decryptChunk({
  required Encrypter encrypter,
  required IV baseIv,
  required int chunkIndex,
  required bool isLast,
  required Uint8List bytes,
}) => Uint8List.fromList(
  encrypter.decryptBytes(
    Encrypted(bytes),
    iv: _deriveChunkIv(baseIv, chunkIndex),
    associatedData: _buildAad(chunkIndex, isLast),
  ),
);
