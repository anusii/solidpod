/// Functions with restful APIs.
///
// Time-stamp: <Friday 2024-03-29 11:19:30 +1100 Graham Williams>
///
/// Copyright (C) 2024, Software Innovation Institute, ANU.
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
/// Authors: Zheyuan Xu, Anushka Vidanage, Dawei Chen

// ignore_for_file: comment_references

library;

import 'dart:convert' show utf8;
import 'dart:typed_data' show Uint8List;

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:intl/intl.dart';
import 'package:mime/mime.dart' as mime;
import 'package:rdf/rdf.dart';

import 'package:solidpod/src/solid/api/http_client.dart';
import 'package:solidpod/src/solid/constants/common.dart';
import 'package:solidpod/src/solid/utils/authdata_manager.dart';
import 'package:solidpod/src/solid/utils/exceptions.dart';
import 'package:solidpod/src/solid/utils/get_url_helper.dart';
import 'package:solidpod/src/solid/utils/key_manager.dart';
import 'package:solidpod/src/solid/utils/misc.dart';
import 'package:solidpod/src/solid/utils/res_metadata.dart';

/// Parse encrypted file content and extract into a map.
///
/// This function returns a map of encrypted file content
/// where keys are subject values and values are
/// predicate and object values.

Map<dynamic, dynamic> getEncFileContent(String fileInfo) {
  final g = Graph();
  g.parseTurtle(fileInfo);
  final fileContentMap = {};
  for (final t in g.triples) {
    /**
     * Use
     *  - t.sub -> Subject
     *  - t.pre -> Predicate
     *  - t.obj -> Object
     */
    final predicate = t.pre.value as String;
    if (predicate.contains('#')) {
      final subject = t.sub.value;
      final fileName = subject.split('#')[1];
      final attributeName = predicate.split('#')[1];
      final attrVal = t.obj.value;
      if (attributeName != 'type') {
        if (fileContentMap.containsKey(fileName)) {
          fileContentMap[fileName][attributeName] = attrVal;
        } else {
          fileContentMap[fileName] = {attributeName: attrVal};
        }
      }
    }
  }

  return fileContentMap;
}

/// The fetchPrvFile function is an asynchronous function designed to fetch
/// profile data from a specified URL [profCardUrl].
/// It takes three parameters: [profCardUrl] (the URL to fetch data from),
/// [accessToken] (used for authorization), and [dPopToken] (another form
/// of token used in headers for enhanced security).

// dc 20260106: Use `readPod()` instead of the low-level function
// `fetchPrvFile()`. If it has to be used, please consider the code below.
// ```
// final fileContent = utf8.decode(
//   await getResource(fileUrl),
// );
// ```

// Future<String> fetchPrvFile(String prvFileUrl) async {
//   final (:accessToken, :dPopToken) =
//       await getTokensForResource(prvFileUrl, 'GET');
//   final profResponse = await http.get(
//     Uri.parse(prvFileUrl),
//     headers: <String, String>{
//       'Accept': '*/*',
//       'Authorization': 'DPoP $accessToken',
//       'Connection': 'keep-alive',
//       'DPoP': dPopToken,
//     },
//   );

//   if (profResponse.statusCode == 200) {
//     // If the server did return a 200 OK response,
//     // then parse the JSON.
//     // return profResponse.bodyBytes;
//     return profResponse.body;
//   } else {
//     // If the server did not return a 200 OK response,
//     // then throw an exception.
//     throw Exception('Failed to load profile data! Try again in a while.');
//   }
// }

/// Tests the initial structure of a user's resources in a Solid Pod by checking the existence of specified folders and files.
///
/// This function is an asynchronous operation that takes in [authData], which includes authentication and encryption data,
/// and returns a [Future] that resolves to a [List<dynamic>].

Future<List<dynamic>> initialStructureTest(
  List<String> folders,
  Map<dynamic, dynamic> files,
) async {
  var allExists = true;
  final resNotExist = <dynamic, dynamic>{
    'folders': [],
    'files': [],
    'folderNames': [],
    'fileNames': [],
  };

  // Resolve URLs and check existence of all folders in parallel.

  final folderResults = await Future.wait(
    folders.map((containerName) async {
      final resourceUrl = await getDirUrl(containerName);
      final status = await checkResourceStatus(resourceUrl, isFile: false);
      return (name: containerName, url: resourceUrl, status: status);
    }),
  );

  for (final result in folderResults) {
    if (result.status == ResourceStatus.notExist) {
      allExists = false;
      resNotExist['folders'].add(result.url);
      resNotExist['folderNames'].add(result.name);
    }
  }

  // Resolve URLs and check existence of all files in parallel.

  final fileFutures =
      <Future<({String fileName, String url, ResourceStatus status})>>[];
  for (final containerName in files.keys) {
    final fileNameList = files[containerName] as List<String>;
    for (final fileName in fileNameList) {
      fileFutures.add(() async {
        final resourceUrl = await getFileUrl(
          [containerName as String, fileName].join('/'),
        );
        final status = await checkResourceStatus(resourceUrl, isFile: true);
        return (fileName: fileName, url: resourceUrl, status: status);
      }());
    }
  }

  final fileResults = await Future.wait(fileFutures);

  for (final result in fileResults) {
    if (result.status == ResourceStatus.notExist) {
      allExists = false;
      resNotExist['files'].add(result.url);
      resNotExist['fileNames'].add(result.fileName);
    }
  }

  return [allExists, resNotExist];
}

/// Asynchronously creates a resource (a file or directory / container)
/// on a server using HTTP requests:
/// - PUT request: create or replace a resource if exists (e.g. an ACL file)
/// - POST request: create a resource (e.g. a TTL file or a directory)

Future<void> createResource(
  String resourceUrl, {
  dynamic content = '',
  bool isFile = true,
  bool replaceIfExist = true,
  ResourceContentType contentType = ResourceContentType.turtleText,
}) async {
  // Sanity check
  if (isFile) {
    assert(!resourceUrl.endsWith('/'));
  } else {
    assert(resourceUrl.endsWith('/'));
    assert(contentType == ResourceContentType.directory);
  }

  // Use PUT request for creating and replacing a file if it already exists

  final put = (isFile && replaceIfExist) ? true : false;
  final httpMethod = put ? podHttpClient.put : podHttpClient.post;

  // Get the name and parent container URL of the resource to be created for
  // POST request

  late String name;
  late String parentUrl;

  if (!put) {
    final items = resourceUrl.split('/');
    final index = isFile ? items.length - 1 : items.length - 2;

    name = items[index];
    parentUrl = '${items.getRange(0, index).join('/')}/';
  }

  final (:accessToken, :dPopToken) = await getTokensForResource(
    put ? resourceUrl : parentUrl,
    put ? 'PUT' : 'POST',
  );

  var contentTypeStr = contentType.value;
  if (contentType == ResourceContentType.auto) {
    contentTypeStr =
        mime.lookupMimeType(resourceUrl) ?? ResourceContentType.any.value;
  }

  final response = await httpMethod(
    Uri.parse(put ? resourceUrl : parentUrl),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'Content-Type': contentTypeStr,
      if (put)
        'Content-Length': content is String
            ? utf8.encode(content).length.toString()
            : (content as List<int>).length.toString(),
      if (!put) 'Link': isFile ? fileTypeLink : dirTypeLink,
      if (!put) 'Slug': name,
      'DPoP': dPopToken,
    },
    body: content is String ? utf8.encode(content) : content,
  );

  if ([200, 201, 205].contains(response.statusCode)) {
    return;
  } else if (response.statusCode == 403) {
    // No write permission at this location. Surface a typed, actionable error
    // so callers (e.g. writing to another user's POD) can distinguish a
    // permission problem from a generic failure.

    throw AccessForbiddenException(
      'Permission denied (HTTP 403) creating resource "$resourceUrl". '
      'You do not have write access to this location on the POD.'
      '\nERROR: ${response.body}',
    );
  } else {
    throw Exception(
      'Failed to create resource!'
      '\nURL: $resourceUrl'
      '\nERROR: ${response.body}',
    );
  }
}

/// Delete a file or a directory
Future<void> deleteResource(
  String resourceUrl,
  ResourceContentType contentType,
) async {
  final (:accessToken, :dPopToken) = await getTokensForResource(
    resourceUrl,
    'DELETE',
  );

  final response = await podHttpClient.delete(
    Uri.parse(resourceUrl),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'Content-Type': contentType.value,
      'DPoP': dPopToken,
    },
  );

  if (response.statusCode == 403) {
    // No delete permission for this resource. Surface a typed, actionable
    // error (e.g. when deleting from another user's POD without access).

    throw AccessForbiddenException(
      'Permission denied (HTTP 403) deleting resource "$resourceUrl". '
      'You do not have delete access to this resource on the POD.'
      '\nERROR: ${response.body}',
    );
  } else if (response.statusCode != 200 && response.statusCode != 205) {
    throw Exception(
      'Failed to delete resource!'
      '\nURL: $resourceUrl'
      '\nERROR: ${response.body}',
    );
  }
}

/// Asynchronously checks whether a given resource exists on the server.
///
/// This function makes an HTTP request to the specified resource URL to determine if the resource exists.
/// It handles both files and directories (containers) by setting appropriate headers based on the [isFile].
///
/// Set [useHead] when only the existence of the resource matters. A GET
/// downloads the whole resource just to look at its status code, which is
/// wasteful on the write path where the body is discarded. HEAD returns the
/// same status with no body. Servers that do not implement HEAD for a
/// resource (405/501, or anything else unexpected) fall back to the GET, so
/// enabling it never changes the answer — only how much is transferred.

Future<ResourceStatus> checkResourceStatus(
  String resUrl, {
  bool isFile = true,
  bool useHead = false,
}) async {
  if (!isFile) {
    assert(resUrl.endsWith('/'));
  } else {
    assert(!resUrl.endsWith('/'));
  }

  final headers = <String, String>{
    'Content-Type': isFile
        ? ResourceContentType.any.value
        : ResourceContentType.directory.value,
    'Link': isFile ? fileTypeLink : dirTypeLink,
    ...noHttpCacheHeaders,
  };

  if (useHead) {
    final (:accessToken, :dPopToken) = await getTokensForResource(
      resUrl,
      'HEAD',
    );
    final headResponse = await podHttpClient.head(
      Uri.parse(resUrl),
      headers: <String, String>{
        ...headers,
        'Authorization': 'DPoP $accessToken',
        'DPoP': dPopToken,
      },
    );

    final status = _statusFromCode(headResponse.statusCode);
    if (status != null) {
      return status;
    }

    // Unexpected code (e.g. a server without HEAD support): fall through to
    // the GET below rather than reporting ResourceStatus.unknown.

    debugPrint(
      'HEAD $resUrl returned ${headResponse.statusCode}, retrying with GET.',
    );
  }

  final (:accessToken, :dPopToken) = await getTokensForResource(resUrl, 'GET');
  final response = await podHttpClient.get(
    Uri.parse(resUrl),
    headers: <String, String>{
      ...headers,
      'Authorization': 'DPoP $accessToken',
      'DPoP': dPopToken,
    },
  );

  final status = _statusFromCode(response.statusCode);
  if (status != null) {
    return status;
  }

  debugPrint(
    'Failed to check resource status.\n'
    'URL: $resUrl\n'
    'ERR: ${response.body}',
  );
  return ResourceStatus.unknown;
}

/// Map an HTTP status code onto a [ResourceStatus], or null when the code
/// says nothing about whether the resource exists.

ResourceStatus? _statusFromCode(int code) => switch (code) {
  200 || 204 => ResourceStatus.exist,
  403 => ResourceStatus.forbidden,
  404 => ResourceStatus.notExist,
  _ => null,
};

/// Asynchronously checks whether a given webId exists.
///
/// This function makes an HTTP GET request to a public resource URL to determine if the webId exists.

Future<ResourceStatus> checkWebIdExists(String webIdUrl) async {
  try {
    final response = await podHttpClient.get(
      Uri.parse(webIdUrl),
      headers: <String, String>{
        'Content-Type': ResourceContentType.any.value,
        'Link': fileTypeLink,
        ...noHttpCacheHeaders,
      },
    );

    if (response.statusCode == 200 || response.statusCode == 204) {
      return ResourceStatus.exist;
    } else if (response.statusCode == 404) {
      return ResourceStatus.notExist;
    } else {
      debugPrint(
        'Failed to check resource status.\n'
        'URL: $webIdUrl\n'
        'ERR: ${response.body}',
      );
      return ResourceStatus.unknown;
    }
  } on Object catch (e) {
    debugPrint('checkWebIdExists() failed: $e');
    return ResourceStatus.notExist;
  }
}

/// MIME types accepted as evidence that a 200 response is an RDF document and
/// therefore plausibly a Solid WebID profile. Anything else (most notably
/// `text/html`) is rejected so that arbitrary websites cannot masquerade as
/// WebIDs simply by responding 200 for an unknown path.
const Set<String> _rdfProfileMimeTypes = {
  'text/turtle',
  'application/ld+json',
  'application/n-triples',
  'application/n-quads',
  'application/rdf+xml',
  'application/trig',
  'text/n3',
};

bool _isRdfProfileContentType(String contentType) {
  final ct = contentType.toLowerCase().trim();
  if (ct.isEmpty) return false;
  for (final mimeType in _rdfProfileMimeTypes) {
    if (ct == mimeType || ct.startsWith('$mimeType;')) return true;
  }
  return false;
}

/// Validate that [webIdUrl] points to a real Solid WebID *profile document*,
/// not just any HTTP resource that happens to return 200.
///
/// A plain existence check (status code only) is unsafe because many ordinary
/// websites return a 200 HTML page for arbitrary paths — for example a
/// WordPress site's catch-all "soft 404" — which would otherwise be
/// indistinguishable from a real WebID. To guard against this we
/// content-negotiate for the usual RDF serialisations and accept the URL only
/// when the response carries an RDF `Content-Type`.
///
/// This function does not catch network exceptions; callers should wrap it in
/// a try/catch when a host-resolution or connectivity error needs to be
/// surfaced separately from a "not a profile" outcome.
Future<WebIdStatus> checkWebIdProfile(String webIdUrl) async {
  // HTTP requests never carry the URL fragment, but stripping it explicitly
  // keeps the request URL and any debug logs honest.
  final uri = Uri.parse(webIdUrl).removeFragment();

  final response = await podHttpClient.get(
    uri,
    headers: const <String, String>{
      // Solid servers content-negotiate on `Accept`. List the common RDF
      // serialisations in preference order; the trailing `*/*;q=0.1` allows
      // us to still inspect the response if the server ignores `Accept`.
      'Accept':
          'text/turtle, '
          'application/ld+json;q=0.95, '
          'application/n-triples;q=0.9, '
          'application/rdf+xml;q=0.85, '
          'application/n-quads;q=0.8, '
          'application/trig;q=0.75, '
          'text/n3;q=0.7, '
          '*/*;q=0.1',
      ...noHttpCacheHeaders,
    },
  );

  if (response.statusCode == 404) {
    return WebIdStatus.notExist;
  }

  if (response.statusCode != 200 && response.statusCode != 204) {
    debugPrint(
      'checkWebIdProfile: unexpected status\n'
      'URL: $uri\n'
      'Status: ${response.statusCode}\n'
      'Body: ${response.body}',
    );
    return WebIdStatus.unknown;
  }

  final contentType = response.headers['content-type'] ?? '';
  if (_isRdfProfileContentType(contentType)) {
    return WebIdStatus.valid;
  }

  debugPrint(
    'checkWebIdProfile: 200 but non-RDF content type "$contentType" for $uri',
  );
  return WebIdStatus.notProfile;
}

/// Given a WebID check if their POD is initialised using the Solidpod
/// directory structure
Future<bool> checkPodInitialised(String webIdUrl) async {
  try {
    final sharedDirPath = await getSharedDirPath();
    final sharedDirUrl = webIdUrl.replaceAll(profCard, '$sharedDirPath/');

    // Check if directory exists
    final dirStatus = await checkResourceStatus(sharedDirUrl, isFile: false);

    if (dirStatus == ResourceStatus.exist) {
      return true;
    } else {
      return false;
    }
  } on Object catch (e) {
    debugPrint('checkPodInitialised() failed: $e');
    return false;
  }
}

/// Updates a file on the server with the provided SPARQL query.
///
/// This asynchronous function sends a PATCH request to the server, targeting
/// the file specified by [fileUrl]. It uses SPARQL (a query language for RDF data)
/// to perform the update operation. This function is typically used in scenarios
/// where RDF data stored on a Solid POD (Personal Online Datastore) needs to be
/// modified.

Future<void> updateFileByQuery(String fileUrl, String query) async {
  final (:accessToken, :dPopToken) = await getTokensForResource(
    fileUrl,
    'PATCH',
  );
  final editResponse = await podHttpClient.patch(
    Uri.parse(fileUrl),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'Content-Type': 'application/sparql-update',
      'Content-Length': utf8.encode(query).length.toString(),
      'DPoP': dPopToken,
    },
    body: utf8.encode(query),
  );

  if (editResponse.statusCode != 200 && editResponse.statusCode != 205) {
    throw Exception('Failed to write profile data! Try again in a while.');
  }
}

// Updates the initial profile data on the server.
///
/// This function sends a PUT request to update the user's profile information.
/// It constructs the profile URL from the `webId`, generates a DPoP token using
/// the RSA key pair and public key in JWK format, and then sends the request
/// with the `profBody` as the payload.
///
/// Throws an Exception if the server does not return a 200 OK or 205 Reset
/// Content response, indicating a failure in updating the profile.

Future<void> initialProfileUpdate(String profBody) async {
  final webId = await AuthDataManager.getWebId();

  if (webId == null || webId.isEmpty) {
    throw Exception('User not logged in: cannot update profile');
  }

  final profUrl = webId.replaceAll('#me', '');

  final (:accessToken, :dPopToken) = await getTokensForResource(profUrl, 'PUT');

  // The PUT request will create the acl item in the server
  final updateResponse = await podHttpClient.put(
    Uri.parse(profUrl),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'Content-Type': 'text/turtle',
      'Content-Length': utf8.encode(profBody).length.toString(),
      'DPoP': dPopToken,
    },
    body: utf8.encode(profBody),
  );

  if (![200, 205].contains(updateResponse.statusCode)) {
    throw Exception('Failed to update resource! Try again in a while.');
  }
}

/// Get the resource with URL [resourceUrl] from server.
/// The resource could be a text, turtle, binary file.
/// If [resourceUrl] ends with '/', i.e., a container / directory,
/// This function returns the bytes of a turtle string representing
/// the list of resources in the container / directory.
///
/// Throws [ResourceNotExistException] on 404 and [AccessForbiddenException]
/// on 403 so that callers can tell the two apart without first issuing a
/// separate existence check (which would download the resource twice).
Future<Uint8List> getResource(String resourceUrl) async {
  final (:accessToken, :dPopToken) = await getTokensForResource(
    resourceUrl,
    'GET',
  );

  final response = await podHttpClient.get(
    Uri.parse(resourceUrl),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'DPoP': dPopToken,
      ...noHttpCacheHeaders,
    },
  );

  if (response.statusCode == 200) {
    return response.bodyBytes;
  } else if (response.statusCode == 404) {
    throw ResourceNotExistException('$resourceUrl does not exist');
  } else if (response.statusCode == 403) {
    throw AccessForbiddenException('Access to $resourceUrl is not allowed');
  } else {
    throw Exception(
      'Failed to get resource $resourceUrl (HTTP ${response.statusCode})',
    );
  }
}

/// A resource as read by [getResourceTagged]: its [body], and the [etag]
/// the server gave this version of it, or [notModified] when it is still
/// the version asked about, in which case there is no body.

typedef TaggedResource = ({Uint8List? body, String? etag, bool notModified});

/// The strong entity tag in [etag], or null when there is none, or it is
/// weak and so cannot be used with If-Match.

String? strongETag(String? etag) =>
    etag == null || etag.isEmpty || etag.startsWith('W/') ? null : etag;

/// Read the resource at [resourceUrl] along with its entity tag, so that a
/// later change to it can be made conditional on nobody else having changed
/// it since; see [putResourceIfMatch].
///
/// With [ifNoneMatch], a resource still at that version is not sent again:
/// the result says it is [TaggedResource.notModified] instead.
///
/// Throws [ResourceNotExistException] on 404 and [AccessForbiddenException]
/// on 403, as [getResource] does.

Future<TaggedResource> getResourceTagged(
  String resourceUrl, {
  String? ifNoneMatch,
}) async {
  final (:accessToken, :dPopToken) = await getTokensForResource(
    resourceUrl,
    'GET',
  );

  final response = await podHttpClient.get(
    Uri.parse(resourceUrl),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'DPoP': dPopToken,
      ...noHttpCacheHeaders,
      'If-None-Match': ?ifNoneMatch,
    },
  );

  switch (response.statusCode) {
    case 200:
      return (
        body: response.bodyBytes,
        etag: strongETag(response.headers['etag']),
        notModified: false,
      );
    case 304:
      return (body: null, etag: ifNoneMatch, notModified: true);
    case 404:
      throw ResourceNotExistException('$resourceUrl does not exist');
    case 403:
      throw AccessForbiddenException('Access to $resourceUrl is not allowed');
    default:
      throw Exception(
        'Failed to get resource $resourceUrl (HTTP ${response.statusCode})',
      );
  }
}

/// Replace the resource at [resourceUrl] with [content], but with [ifMatch]
/// only if it is still at that version, as [getResourceTagged] reported it.
///
/// Returns whether the write was refused because somebody else changed the
/// resource first, in which case nothing was written, and otherwise the
/// entity tag of the version written, where the server gives one.

Future<({bool conflict, String? etag})> putResourceIfMatch(
  String resourceUrl,
  String content, {
  String? ifMatch,
  ResourceContentType contentType = ResourceContentType.turtleText,
}) async {
  final (:accessToken, :dPopToken) = await getTokensForResource(
    resourceUrl,
    'PUT',
  );
  final body = utf8.encode(content);

  final response = await podHttpClient.put(
    Uri.parse(resourceUrl),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'Content-Type': contentType.value,
      'Content-Length': body.length.toString(),
      'DPoP': dPopToken,
      'If-Match': ?ifMatch,
    },
    body: body,
  );

  if ([200, 201, 204, 205].contains(response.statusCode)) {
    return (conflict: false, etag: strongETag(response.headers['etag']));
  }
  if (response.statusCode == 412) return (conflict: true, etag: null);
  if (response.statusCode == 403) {
    throw AccessForbiddenException(
      'Permission denied (HTTP 403) writing "$resourceUrl".',
    );
  }
  throw Exception(
    'Failed to write resource!'
    '\nURL: $resourceUrl'
    '\nERROR: ${response.body}',
  );
}

/// Get the list of sub-containers and files in a container
/// Adapted from getContainerList() in
/// gurriny/indi/lib/models/common/rest_api.dart
Future<({List<String> subDirs, List<String> files})> getResourcesInContainer(
  String containerUrl,
) async {
  // The trailing "/" is essential for a directory
  final url = containerUrl.endsWith('/') ? containerUrl : '$containerUrl/';

  final (:accessToken, :dPopToken) = await getTokensForResource(url, 'GET');

  final profResponse = await podHttpClient.get(
    Uri.parse(url),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'DPoP': dPopToken,
      ...noHttpCacheHeaders,
    },
  );

  if (profResponse.statusCode == 200) {
    //debugPrint(profResponse.body.runtimeType as String); // String
    // NB: rdflib-0.2.8 (dart, now the `rdf` package) is not able to parse this
    //     but rdflib-7.0.0 (python) can parse it
    //
    // final g = Graph();
    // g.parseTurtle(profResponse.body);

    final (:subDirs, :files) = _parseGetContainerResponse(profResponse.body);

    // debugPrint('SubDirs: |${subDirs.join(", ")}|');
    // debugPrint('Files  : |${files.join(", ")}|');

    return (subDirs: subDirs, files: files);
  } else if (profResponse.statusCode == 403) {
    // If the server returned a 403 response,
    // then throw a forbidden exception.
    throw AccessForbiddenException('Access to resource denied!');
  } else {
    // If the server did not return a 200 or 403 response,
    // then trow a fail exception.
    throw AccessFailedException('Access to resource failed!');
  }
}

/// A heuristic to parse the response body of a request getting the list of
/// resources in a container.
/// This heuristic is a temporary solution before `rdf` (dart) is capable
/// of parsing the response body.
({List<String> subDirs, List<String> files}) _parseGetContainerResponse(
  String responseBody,
) {
  final containers = <String>[];
  final files = <String>[];
  final re = RegExp('^<[^>]+>'); // starts with <, ends with >, no > in between

  final lines = responseBody.split('\n');
  for (final l in lines) {
    if (l.startsWith('<') && !l.startsWith('<>')) {
      if (l.contains('ldp:Resource')) {
        final name = re.firstMatch(l)?.group(0);
        assert(name != null);
        if (l.contains('ldp:Container')) {
          containers.add(name!.substring(1, name.length - 2)); // <NAME/>
        } else {
          files.add(name!.substring(1, name.length - 1)); // <NAME>
        }
      }
    }
  }
  return (subDirs: containers, files: files);
}

/// Get the metadata of a resource with URL [resourceUrl]
/// from server. The resource could be a text, turtle,
/// binary file, or a directory. If [resourceUrl] ends
/// with '/', it is considered as a container / directory.

Future<ResourceMetadata> getResourceMetadata(String resourceUrl) async {
  final (:accessToken, :dPopToken) = await getTokensForResource(
    resourceUrl,
    'HEAD',
  );

  final response = await podHttpClient.head(
    Uri.parse(resourceUrl),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'DPoP': dPopToken,
    },
  );

  if (response.statusCode == 200) {
    final dateFormatter = DateFormat('EEE, dd MMM yyyy HH:mm:ss z', 'en_US');

    ResourceMetadata metadata = ResourceMetadata(
      contentLength: int.parse(response.headers[contentLength]!),
      contentType: response.headers[contentType]!,
      lastModified: dateFormatter.parseUtc(response.headers[lastModified]!),
      eTag: response.headers[eTag]!,
      lastAccessed: response.headers.containsKey(lastAccessed)
          ? dateFormatter.parseUtc(response.headers[lastAccessed]!)
          : null,
      acceptPatch: response.headers[acceptPatch]!,
      wacAllow: response.headers[wacAllow]!
          .replaceAll('user=', '')
          .replaceAll('"', ''),
    );

    return metadata;
  } else {
    throw Exception('Failed to get resource $resourceUrl metadata');
  }
}

/// Check if a file is encrypted
Future<bool> checkFileEnc(String fileUrl, {bool isExternalRes = false}) async =>
    isExternalRes
    ? await KeyManager.getSharedIndividualKey(fileUrl) != null
    : await KeyManager.getIndividualKey(fileUrl) != null;

/// Update ACL file of a resource by http put request
///
/// The request will replace the content in ACL file
/// Returns a string 'ok' upon successful content update
Future<String> updateAclFileContent(
  String resourceUrl,
  String aclFileContent,
) async {
  // Get acl file url
  final resourceAclUrl = getResAclFile(resourceUrl);

  final (:accessToken, :dPopToken) = await getTokensForResource(
    resourceAclUrl,
    'PUT',
  );

  // http request to update the acl file on the server
  final editResponse = await podHttpClient.put(
    Uri.parse(resourceAclUrl),
    headers: <String, String>{
      'Accept': '*/*',
      'Authorization': 'DPoP $accessToken',
      'Connection': 'keep-alive',
      'Content-Type': 'text/turtle',
      'Content-Length': utf8.encode(aclFileContent).length.toString(),
      'DPoP': dPopToken,
    },
    body: utf8.encode(aclFileContent),
  );

  if (editResponse.statusCode == 201 || editResponse.statusCode == 205) {
    // If the server did return a 200 OK response,
    // then parse the JSON.
    return 'ok';
  } else {
    // If the server did not return a 200 OK response,
    // then throw an exception.
    throw Exception('Failed to write profile data! Try again in a while.');
  }
}
