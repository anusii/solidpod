/// Delete a large file from POD.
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

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:solidpod/src/solid/api/rest_api.dart'
    show checkResourceStatus, deleteResource;
import 'package:solidpod/src/solid/constants/common.dart'
    show ResourceContentType, ResourceStatus;
import 'package:solidpod/src/solid/constants/path_type.dart';
import 'package:solidpod/src/solid/constants/schema.dart' show SIIPredicate;
import 'package:solidpod/src/solid/read_external_pod.dart' show readExternalPod;
import 'package:solidpod/src/solid/read_pod.dart' show readPod;
import 'package:solidpod/src/solid/revoke_permission_to_recipients.dart'
    show revokePermissionToRecipients;
import 'package:solidpod/src/solid/utils/delete_helper.dart'
    show deleteAclForResource;
import 'package:solidpod/src/solid/utils/get_url_helper.dart';
import 'package:solidpod/src/solid/utils/large_file_helper.dart'
    show getChunkDirPath, getChunkDirInitFileName;
import 'package:solidpod/src/solid/utils/misc.dart' show getDataDirPath;
import 'package:solidpod/src/solid/utils/rdf.dart' show turtleToTripleMap;
import 'package:solidpod/src/solid/utils/session.dart'
    show resolveExternalOwner;

/// Delete a large file previously sent using [writeLargeFile] with URL
/// [remoteFilePath] (relative to appname/data directory) in POD.
///
/// By default the file is deleted from the current user's own POD. To delete
/// a large file owned by another user, provide that owner's WebID via
/// [ownerWebId] (consistent with [writeLargeFile] and [readLargeFile]).
Future<void> deleteLargeFile({
  required String remoteFilePath,
  String? ownerWebId,
  bool isPodRelativePath = false,
  void Function(int, int)? onProgress,
}) async {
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
          ResourceStatus.exist &&
      await checkResourceStatus(chunkDirUrl, isFile: false) !=
          ResourceStatus.exist) {
    debugPrint('The requested file does not exist.');
    return;
  }

  // For a large file on the user's OWN POD, revoke any recipients' access to
  // the file's shareable resources (the metadata file and the chunk directory)
  // before deleting them, so the recipients' permission logs no longer show
  // access to a file that no longer exists. This mirrors deleteFile() for
  // regular files. Revocation rewrites ACLs and is therefore only possible on
  // the user's own POD, so it is skipped for external deletions.

  if (externWebId == null) {
    await _revokeLargeFileRecipients(fileUrl, isFile: true);
    await _revokeLargeFileRecipients(chunkDirUrl, isFile: false);
  }

  // Parse the Turtle file with metadata of the (chunked) large file
  // on server to get the URLs of individual chunks

  final triples = turtleToTripleMap(
    externWebId == null
        ? await readPod(fileUrl, pathType: PathType.absoluteUrl)
        : await readExternalPod(fileUrl),
  );
  assert(triples.length == 1);
  assert(triples.containsKey(fileUrl));

  final map = triples[fileUrl];
  final chunkPred = SIIPredicate.dataChunk.uriRef.value;
  assert(map!.containsKey(chunkPred));

  // Delete the individual chunks.
  //
  // turtleToTripleMap() yields a bare String when a predicate has a single
  // object and an Iterable when it has several, so a file small enough to fit
  // in one chunk arrives here as a String. Normalise as the read path does
  // (see getChunkStream below); iterating the String directly threw
  // "type 'String' is not a subtype of type 'Iterable<dynamic>'".

  final chunkObj = map![chunkPred];
  assert(chunkObj != null);
  final chunkUrls = chunkObj is Iterable
      ? chunkObj.map((e) => e as String).toList()
      : [chunkObj as String];
  final chunkCount = chunkUrls.length;
  var deleted = 0;

  for (final chunkUrl in chunkUrls) {
    await deleteResource(chunkUrl, ResourceContentType.binary);
    // await deleteAclForResource(chunkUrl);  // this may not be necessary

    deleted += 1;

    if (onProgress != null) {
      onProgress(deleted, chunkCount);
    }
  }

  // Delete the directory with individual chunks
  await deleteResource(
    '$chunkDirUrl${getChunkDirInitFileName()}',
    ResourceContentType.turtleText,
  );
  await deleteAclForResource(chunkDirUrl);
  await deleteResource(chunkDirUrl, ResourceContentType.directory);

  // Delete the representing turtle file

  await deleteResource(fileUrl, ResourceContentType.turtleText);

  // A successful delete is not announced, matching deleteFile() for ordinary
  // files, which logs only warnings. Callers that replace a large file delete
  // then write, so announcing it printed a "Deleted" line per file for what
  // was really an overwrite.
}

// Revoke any recipients' access to a large file's resource identified by its
// full [resourceUrl] (the metadata file when [isFile] is true, or the chunk
// directory when false). A resource that was never shared has no recipients to
// revoke (and may have no ACL), so any error is logged and swallowed rather
// than aborting the surrounding deletion.

Future<void> _revokeLargeFileRecipients(
  String resourceUrl, {
  required bool isFile,
}) async {
  try {
    await revokePermissionToRecipients(
      fileName: resourceUrl,
      isFile: isFile,
      isFileUrl: true,
    );
  } catch (e) {
    debugPrint(
      'Warning: could not revoke permissions for "$resourceUrl" '
      '(ACL may not exist or it was never shared): $e',
    );
  }
}
