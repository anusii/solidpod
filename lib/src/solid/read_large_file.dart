/// Read a large file from POD.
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

import 'dart:async';
import 'dart:typed_data' show BytesBuilder, Uint8List;

import 'package:encrypter_plus/encrypter_plus.dart';
import 'package:universal_io/io.dart' show File;

import 'package:solidpod/src/solid/api/rest_api.dart'
    show checkResourceStatus, getResource;
import 'package:solidpod/src/solid/constants/common.dart' show ResourceStatus;
import 'package:solidpod/src/solid/constants/path_type.dart';
import 'package:solidpod/src/solid/constants/schema.dart' show SIIPredicate;
import 'package:solidpod/src/solid/read_external_pod.dart' show readExternalPod;
import 'package:solidpod/src/solid/read_pod.dart' show readPod;
import 'package:solidpod/src/solid/utils/get_url_helper.dart';
import 'package:solidpod/src/solid/utils/large_file_helper.dart'
    show decryptChunk, getChunkDirPath;
import 'package:solidpod/src/solid/utils/misc.dart' show getDataDirPath;
import 'package:solidpod/src/solid/utils/rdf.dart' show turtleToTripleMap;
import 'package:solidpod/src/solid/utils/session.dart'
    show resolveExternalOwner;

/// Get a large file previously sent using [writeLargeFile] with name
/// [remoteFilePath] (relative to appname/data directory) and save it
/// to a local file with path [localFilePath].
///
/// Set [isPodRelativePath] to true when [remoteFilePath] is relative to the
/// POD root (e.g. `demopod/data/file.pdf`) rather than the current app's data
/// directory. This is required to read a large file from a POD whose
/// application directory differs from the current app (see [writeLargeFile]).
Future<void> readLargeFile({
  required String remoteFilePath,
  required String localFilePath,
  String? ownerWebId,
  bool isPodRelativePath = false,
  void Function(int, int)? onProgress,
}) async {
  final chunks = _fetch(
    remoteFilePath: remoteFilePath,
    ownerWebId: ownerWebId,
    isPodRelativePath: isPodRelativePath,
    onProgress: onProgress,
  );
  final sink = File(localFilePath).openWrite();
  await for (final chunk in chunks) {
    sink.add(chunk);
  }
  await sink.flush();
  await sink.close();
}

/// Get a large file previously sent using [writeLargeFile] with name
/// [remoteFilePath] (relative to appname/data directory) and return
/// it as bytes.
Future<Uint8List> readLargeFileAsBytes({
  required String remoteFilePath,
  String? ownerWebId,
  bool isPodRelativePath = false,
  void Function(int, int)? onProgress,
}) async {
  final chunks = _fetch(
    remoteFilePath: remoteFilePath,
    ownerWebId: ownerWebId,
    isPodRelativePath: isPodRelativePath,
    onProgress: onProgress,
  );
  final builder = BytesBuilder();

  await for (final chunk in chunks) {
    builder.add(chunk);
  }

  return builder.toBytes();
}

/// Get a large file previously sent using [writeLargeFile] with name
/// [remoteFilePath] and return a stream of bytes.
Stream<List<int>> _fetch({
  required String remoteFilePath,
  String? ownerWebId,
  bool isPodRelativePath = false,
  void Function(int, int)? onProgress,
}) async* {
  // Check if the corresponding Turtle file and directory of chunks exist

  final externWebId = await resolveExternalOwner(ownerWebId);

  final filePath = isPodRelativePath
      ? remoteFilePath
      : [await getDataDirPath(), remoteFilePath].join('/');
  final chunkDirUrl = await getDirUrl(
    getChunkDirPath(filePath),
    webId: externWebId,
  );

  final fileUrl = await getFileUrl('$filePath.ttl', webId: externWebId);

  if (await checkResourceStatus(fileUrl, isFile: true) !=
          ResourceStatus.exist ||
      await checkResourceStatus(chunkDirUrl, isFile: false) !=
          ResourceStatus.exist) {
    throw Exception('Failed to get the requested file "$remoteFilePath');
  }

  // Parse the Turtle file with metadata of the (chunked) large file
  // on server to get the URLs of individual chunks

  String content;
  if (externWebId == null) {
    content = await readPod(fileUrl, pathType: PathType.absoluteUrl);
  } else {
    content = await readExternalPod(fileUrl);
  }

  final triples = turtleToTripleMap(content);
  assert(triples.length == 1);
  assert(triples.containsKey(fileUrl));

  final map = triples[fileUrl];
  final chunkPred = SIIPredicate.dataChunk.uriRef.value;
  final sizePred = SIIPredicate.dataSize.uriRef.value;
  assert(map!.containsKey(chunkPred));
  assert(map!.containsKey(sizePred));

  // Get the encryption key and IV

  Encrypter? encrypter;
  Key? encKey;
  IV? baseIv;
  bool isLegacyEncryption = false;
  final keyPred = SIIPredicate.encryptionKey.uriRef.value;
  final ivPred = SIIPredicate.ivB64.uriRef.value;
  final encVersionPred = SIIPredicate.encryptionVersion.uriRef.value;

  if (map!.containsKey(keyPred)) {
    assert(map.containsKey(ivPred));
    encKey = Key.fromBase64(map[keyPred] as String);
    baseIv = IV.fromBase64(map[ivPred] as String);
    isLegacyEncryption = !map.containsKey(encVersionPred);
    encrypter = Encrypter(
      AES(encKey, mode: isLegacyEncryption ? AESMode.sic : AESMode.gcm),
    );
  }

  // Get the individual chunks, combine them, and save combined to file

  final totalBytes = int.parse(map[sizePred] as String);
  var receivedBytes = 0;
  final chunkUrls = map[chunkPred];
  assert(chunkUrls != null);
  final urls = chunkUrls is Iterable
      ? (chunkUrls as List).map((e) => e as String).toList()
      : [chunkUrls as String];

  for (int ind = 0; ind < urls.length; ind++) {
    final c = await getResource(urls[ind]);
    final chunk = encrypter == null
        ? c
        : isLegacyEncryption
        ? _decryptBytesLegacy(encrypter, baseIv!, c)
        : decryptChunk(
            key: encKey!,
            baseIv: baseIv!,
            chunkIndex: ind,
            isLast: ind == urls.length - 1,
            bytes: c,
          );
    receivedBytes += chunk.lengthInBytes;
    if (onProgress != null) {
      onProgress(receivedBytes, totalBytes);
    }
    yield chunk;
  }
}

// Decrypt an encrypted binary data
Uint8List _decryptBytesLegacy(Encrypter encrypter, IV iv, Uint8List encData) =>
    Uint8List.fromList(encrypter.decryptBytes(Encrypted(encData), iv: iv));
