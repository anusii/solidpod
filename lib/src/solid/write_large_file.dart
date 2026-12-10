/// Write a large file to POD.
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

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:encrypter_plus/encrypter_plus.dart';
import 'package:rdf/rdf.dart' show Namespace, URIRef, Literal;
import 'package:universal_io/io.dart' show File;

import 'package:solidpod/src/solid/api/rest_api.dart'
    show createResource, checkResourceStatus;
import 'package:solidpod/src/solid/constants/common.dart'
    show encVersion2, ResourceContentType, ResourceStatus;
import 'package:solidpod/src/solid/constants/path_type.dart';
import 'package:solidpod/src/solid/constants/schema.dart'
    show siiNS, SIIPredicate;
import 'package:solidpod/src/solid/utils/exceptions.dart'
    show NotLoggedInException;
import 'package:solidpod/src/solid/utils/get_url_helper.dart';
import 'package:solidpod/src/solid/utils/key_helper.dart'
    show genRandIndividualKey, genRandIV;
import 'package:solidpod/src/solid/utils/large_file_helper.dart'
    show encryptChunk, getChunkDirInitFileName, getChunkDirPath;
import 'package:solidpod/src/solid/utils/misc.dart' show getDataDirPath;
import 'package:solidpod/src/solid/utils/permission.dart' show genAclTurtle;
import 'package:solidpod/src/solid/utils/rdf.dart' show tripleMapToTurtle;
import 'package:solidpod/src/solid/utils/session.dart'
    show isUserLoggedIn, resolveExternalOwner;
import 'package:solidpod/src/solid/write_external_pod.dart'
    show writeExternalPod;
import 'package:solidpod/src/solid/write_pod.dart' show writePod;

/// Send a large local file with path [localFilePath] to a remote POD server
/// using name [remoteFilePath] (relative to appname/data directory),
/// encrypt the file content if [encrypted] is true.
/// File content is stored in chunks of size [chunkSize] (bytes) on the server.
///
/// By default the file is written to the current user's own POD. To write to
/// the POD of another owner (e.g. a note or community POD shared with the
/// user), provide that owner's WebID via [ownerWebId]. This mirrors the
/// [ownerWebId] parameter of [readLargeFile] and the [fileOwnerWebId]
/// parameter of [writeExternalPod]. When writing to an external POD with
/// encryption, [inheritKeyFrom] must point to a directory whose encryption
/// key is shared with the user (the same contract as [writeExternalPod]),
/// otherwise the per-file encryption key would be stored unencrypted.
///
/// Set [isPodRelativePath] to true when [remoteFilePath] is relative to the
/// POD root (e.g. `demopod/data/file.pdf`) rather than the current app's data
/// directory. This is required to write a large file to a POD whose
/// application directory differs from the current app (for instance when the
/// destination URL supplied by the user names a different app).
Future<void> writeLargeFile({
  required String localFilePath,
  required String remoteFilePath,
  String? ownerWebId,
  String? inheritKeyFrom,
  bool createAcl = true,
  bool isPodRelativePath = false,
  void Function(int, int)? onProgress,
  bool encrypted = true,
  int chunkSize = 2 * 1024 * 1024,
}) async {
  final file = File(localFilePath);
  final totalBytes = file.lengthSync();
  await _send(
    dataStream: file.openRead(),
    remoteFilePath: remoteFilePath,
    chunkSize: chunkSize,
    totalBytes: totalBytes,
    ownerWebId: ownerWebId,
    inheritKeyFrom: inheritKeyFrom,
    createAcl: createAcl,
    isPodRelativePath: isPodRelativePath,
    onProgress: (sent, total) {
      if (onProgress != null) {
        onProgress(sent, total!);
      }
    },
    shouldEncrypt: encrypted,
  );
}

/// Send [bytes] in memory to a remote POD server
/// using name [remoteFilePath] (relative to appname/data directory),
/// encrypt the file content if [encrypted] is true.
/// Data is stored in chunks of size [chunkSize] (bytes) on the server.
///
/// By default the file is written to the current user's own POD. To write to
/// the POD of another owner (e.g. a note or community POD shared with the
/// user), provide that owner's WebID via [ownerWebId]. This mirrors the
/// [ownerWebId] parameter of [readLargeFile] and the [fileOwnerWebId]
/// parameter of [writeExternalPod]. When writing to an external POD with
/// encryption, [inheritKeyFrom] must point to a directorwith path [localFilePath]y whose encryption
/// key is shared with the user (the same contract as [writeExternalPod]),
/// otherwise the per-file encryption key would be stored unencrypted.
///
/// Set [isPodRelativePath] to true when [remoteFilePath] is relative to the
/// POD root (e.g. `demopod/data/file.pdf`) rather than the current app's data
/// directory. This is required to write a large file to a POD whose
/// application directory differs from the current app (for instance when the
/// destination URL supplied by the user names a different app).
Future<void> writeLargeFileFromBytes({
  required List<int> bytes,
  required String remoteFilePath,
  String? ownerWebId,
  String? inheritKeyFrom,
  bool createAcl = true,
  bool isPodRelativePath = false,
  void Function(int, int)? onProgress,
  bool encrypted = true,
  int chunkSize = 2 * 1024 * 1024,
}) async {
  final totalBytes = bytes.length;
  await _send(
    dataStream: Stream<List<int>>.value(bytes),
    remoteFilePath: remoteFilePath,
    chunkSize: chunkSize,
    totalBytes: totalBytes,
    ownerWebId: ownerWebId,
    inheritKeyFrom: inheritKeyFrom,
    createAcl: createAcl,
    isPodRelativePath: isPodRelativePath,
    onProgress: (sent, total) {
      if (onProgress != null) {
        onProgress(sent, total!);
      }
    },
    shouldEncrypt: encrypted,
  );
}

/// Send a stream of data [dataStream] to a remote server
/// using name [remoteFilePath],
/// encrypt the file content if [shouldEncrypt] is true.
///
/// If [ownerWebId] is provided and differs from the current user's WebID, the
/// data (chunks and metadata) is written to that owner's external POD instead
/// of the user's own POD. See [writeLargeFile] for the encryption contract
/// when writing to an external POD.
Future<void> _send({
  required Stream<List<int>> dataStream,
  required String remoteFilePath,
  required int chunkSize,
  int? totalBytes,
  String? ownerWebId,
  String? inheritKeyFrom,
  bool createAcl = true,
  bool isPodRelativePath = false,
  void Function(int, int?)? onProgress,
  bool shouldEncrypt = true,
}) async {
  assert(
    chunkSize >= 64 * 1024,
    'Chunk size should be greater than or equal to 64KB (64 * 1024 bytes)',
  );

  if (onProgress != null) {
    assert(
      totalBytes != null,
      'totalBytes is required in order to use the onProgress() callback',
    );
  }

  // A valid session is required to obtain the DPoP/access tokens used for
  // every write below (mirrors writeExternalPod()).

  if (!await isUserLoggedIn()) {
    throw NotLoggedInException('User must be logged in to write to a POD.');
  }

  // Determine whether we are writing to an external owner's POD.
  final externWebId = await resolveExternalOwner(ownerWebId);

  // When writing to an external POD we must NOT create explicit ACL files.
  // Writing an `.acl` resource requires acl:Control on the target, which the
  // sender does not hold — they were only granted Read/Write/Append on the
  // shared parent directory (whose acl:default the chunk directory, chunks and
  // metadata file then inherit). Attempting to PUT an `.acl` here would be
  // rejected by the server with a 403 ForbiddenHttpError ("Failed to create
  // resource"). ACL creation therefore only applies to writes into the user's
  // own POD.

  final effectiveCreateAcl = externWebId == null && createAcl;

  // When isPodRelativePath is true, remoteFilePath already includes the
  // application directory (e.g. demopod/data/file.pdf), so it must NOT be
  // prefixed with the current app's data directory.

  final filePath = isPodRelativePath
      ? remoteFilePath
      : [await getDataDirPath(), remoteFilePath].join('/');
  final chunkDirUrl = await getDirUrl(
    getChunkDirPath(filePath),
    webId: externWebId,
  );
  final fileUrl = await getFileUrl('$filePath.ttl', webId: externWebId);

  if (await checkResourceStatus(fileUrl, isFile: true) ==
          ResourceStatus.exist ||
      await checkResourceStatus(chunkDirUrl, isFile: false) ==
          ResourceStatus.exist) {
    throw Exception('ERROR: $remoteFilePath already exists.');
  }

  // Create the directory that holds the chunked data.

  await createResource(
    chunkDirUrl,
    isFile: false,
    replaceIfExist: false,
    contentType: ResourceContentType.directory,
  );

  // Create an empty TTL file in chunkDir/.init.ttl so the (chunked) large
  // file always has a representative resource inside its chunk directory
  // (deleteLargeFile() relies on this file being present).

  await createResource('$chunkDirUrl${getChunkDirInitFileName()}');

  // Create ACL of the directory if ACL is not inherited (own POD only;
  // external writes inherit the shared parent directory's ACL).
  if (effectiveCreateAcl) {
    await createResource(
      '$chunkDirUrl.acl',
      content: await genAclTurtle(
        chunkDirUrl,
        isFile: false,
        externalWebId: externWebId ?? '',
      ),
    );
  }

  // Encryption key and IV for data chunks
  Key? encKey;
  Encrypter? encrypter;
  final baseIv = genRandIV();
  if (shouldEncrypt || inheritKeyFrom != null) {
    encKey = genRandIndividualKey();
    encrypter = Encrypter(AES(encKey, mode: AESMode.gcm));
  }

  var chunkId = 0;
  final chunkUrls = <String>[];
  var sentBytes = 0;
  final chunks = _getChunkStream(dataStream, chunkSize: chunkSize);
  Uint8List? lastChunk;

  await for (final chunk in chunks) {
    final chunkUrl = '$chunkDirUrl${_getChunkName(chunkId)}';
    chunkUrls.add(chunkUrl);

    lastChunk = chunk;

    // Create the chunk file
    await createResource(
      chunkUrl,
      content: encrypter == null
          ? chunk
          : encryptChunk(
              encrypter: encrypter,
              baseIv: baseIv,
              chunkIndex: chunkId,
              isLast: false,
              bytes: chunk,
            ),
      contentType: ResourceContentType.binary,
    );

    // Create ACL of the chunk file if ACL is not inherited (own POD only;
    // external writes inherit the shared parent directory's ACL).
    if (effectiveCreateAcl) {
      await createResource(
        '$chunkUrl.acl',
        content: await genAclTurtle(chunkUrl, externalWebId: externWebId ?? ''),
      );
    }

    sentBytes += chunk.lengthInBytes;
    if (onProgress != null) {
      onProgress(sentBytes, totalBytes);
    }

    chunkId++;
  }

  // Rewrite the last chunk with correct auth tag

  if (encrypter != null && lastChunk != null) {
    debugPrint('Rewrite the final chunk with correct auth tag');
    // Replace the final chunk file
    await createResource(
      chunkUrls.last,
      content: encryptChunk(
        encrypter: encrypter,
        baseIv: baseIv,
        chunkIndex: chunkId - 1,
        isLast: true,
        bytes: lastChunk,
      ),
      contentType: ResourceContentType.binary,
    );
  }

  // Create turtle file with metadata of the (chunked) large file on server

  final triples = {
    URIRef(fileUrl): {
      SIIPredicate.dataSize.uriRef: Literal(sentBytes.toString()),
      SIIPredicate.dataChunk.uriRef: {for (final url in chunkUrls) URIRef(url)},
      if (encrypter != null) ...{
        SIIPredicate.encryptionKey.uriRef: encKey!.base64,
        SIIPredicate.ivB64.uriRef: baseIv.base64,
        SIIPredicate.encryptionVersion.uriRef: encVersion2,
      },
    },
  };

  final bindNS = {siiNS.prefix: siiNS.ns, 'c': Namespace(ns: chunkDirUrl)};
  final metadataTurtle = tripleMapToTurtle(triples, bindNamespaces: bindNS);

  if (externWebId == null) {
    // For a POD-relative path the metadata file lives outside the current
    // app's data directory, so address it relative to the POD root rather
    // than letting writePod() prepend the app's data directory.
    await writePod(
      isPodRelativePath ? '$filePath.ttl' : '$remoteFilePath.ttl',
      metadataTurtle,
      encrypted: shouldEncrypt,
      inheritKeyFrom: inheritKeyFrom,
      createAcl: effectiveCreateAcl,
      pathType: isPodRelativePath
          ? PathType.relativeToPod
          : PathType.relativeToData,
    );
  } else {
    // Write the metadata file to the external owner's POD. The ACL of the
    // metadata file is handled by writeExternalPod (inherited from the shared
    // parent directory when inheritKeyFrom is provided).
    await writeExternalPod(
      fileUrl,
      metadataTurtle,
      externWebId,
      encrypted: shouldEncrypt,
      inheritKeyFrom: inheritKeyFrom,
    );
  }
}

// Return the name of a data chunk
String _getChunkName(int chunkId) => '$chunkId.bin';
// String _getChunkName(int chunkId, int chunkCount) {
//   assert(chunkId >= 0);
//   assert(chunkId < chunkCount);
//   final prefix = chunkId.toString().padLeft(chunkCount.toString().length, '0');
//   return '$prefix.bin';
// }

// Transform the stream of file content into a stream of (larger) chunks.
// [contentStream] is typically set to [file.openRead()]
Stream<Uint8List> _getChunkStream(
  Stream<List<int>> contentStream, {
  int chunkSize = 2 * 1024 * 1024,
}) async* {
  // Dart reads file in blocks of size 64k, see
  // https:// github.com/dart-lang/sdk/blob/main/sdk/lib/io/file_impl.dart
  assert(chunkSize >= 64 * 1024);

  final bytesBuilder = BytesBuilder();

  await for (final block in contentStream) {
    if (bytesBuilder.length < chunkSize) {
      bytesBuilder.add(block);
    } else {
      final chunk = bytesBuilder.takeBytes();
      bytesBuilder.add(block);
      yield chunk;
    }
  }

  // Add final chunks to output stream
  if (bytesBuilder.isNotEmpty) {
    yield bytesBuilder.takeBytes();
  }
}
