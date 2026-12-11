/// Individual key management for encrypted resources.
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
/// Authors: Dawei Chen, Anushka Vidanage

library;

import 'dart:async' show Completer;
import 'dart:convert' show utf8;

import 'package:flutter/foundation.dart' show debugPrint;

import 'package:encrypter_plus/encrypter_plus.dart';

import 'package:solidpod/src/solid/api/rest_api.dart';
import 'package:solidpod/src/solid/utils/conditional_change.dart';
import 'package:solidpod/src/solid/utils/data_encryption.dart';
import 'package:solidpod/src/solid/utils/get_url_helper.dart';
import 'package:solidpod/src/solid/utils/key_helper.dart';
import 'package:solidpod/src/solid/utils/misc.dart';
import 'package:solidpod/src/solid/utils/pod_paths.dart' show getIndKeyPath;

/// Manages individual encryption keys for resources.
///
/// 20261212 gjw Every individual key lives in one file on the POD, which each
/// device reads once and keeps in memory. Each change used to write that
/// whole copy back, so when two devices added photos in the same session the
/// one that wrote last dropped the keys the other had added, leaving its
/// files unreadable for good. A change is now written only over the version
/// of the file this device last read (If-Match on its entity tag). When the
/// server refuses because another device has changed it since, the file is
/// read afresh, the change made again on that copy, and written once more.
/// A key missing from the copy in memory is looked for on the server again,
/// no more than once every few seconds, so that files another device has
/// added can be read too.

class IndividualKeyManager {
  // URL of the file with encrypted individual keys.

  static String? _indKeyUrl;

  // The encrypted (and decrypted) individual keys.
  // Dictionary key: URL of resource.

  static Map<String, IndKeyRecord>? _indKeyMap;

  // The entity tag of the key file as this device last read or wrote it, or
  // null when that is not known, in which case the file is read again before
  // it is next changed.

  static String? _indKeyETag;

  // When the key file was last read, and how long to wait before reading it
  // again to look for a key that is missing from it.

  static DateTime? _readAt;

  static const Duration _rereadAfter = Duration(seconds: 5);

  // How many times a change is tried before giving up, should other devices
  // keep changing the key file in between.

  static const int _maxAttempts = 5;

  // Serialises changes to the key file. Every change rewrites the file in
  // full, so two overlapping changes would race: the later PUT could land
  // first and be overwritten by an earlier, smaller snapshot of the map,
  // losing a key and with it the ability to decrypt the file it belongs to.
  // Holding this chain across both the in-memory update and the upload keeps
  // each upload a superset of the one before. Changes made by other devices
  // are dealt with through the entity tag; see [_change].

  static Future<void> _keyFileLock = Future<void>.value();

  // The load in progress, if any, so that concurrent readers share one
  // request for the key file rather than each fetching their own copy.

  static Future<void>? _loadInProgress;

  /// Clear all cached individual keys.

  static void clear() {
    _indKeyUrl = null;
    _indKeyMap = null;
    _indKeyETag = null;
    _readAt = null;
    _loadInProgress = null;
  }

  /// Load encrypted individual keys.

  static Future<void> loadIndividualKeys({bool forceReload = false}) async {
    if (_indKeyMap != null && !forceReload) {
      return;
    }

    final pending = _loadInProgress;
    if (pending != null && !forceReload) {
      return pending;
    }

    final load = _read();

    _loadInProgress = load;

    try {
      await load;
    } finally {
      if (identical(_loadInProgress, load)) {
        _loadInProgress = null;
      }
    }
  }

  // Read the key file from the server, with its entity tag. With [ifChanged]
  // it is read only if it has changed since it was last read, and the result
  // says whether it had.

  static Future<bool> _read({bool ifChanged = false}) async {
    _indKeyUrl ??= await getFileUrl(await getIndKeyPath());
    final read = await getResourceTagged(
      _indKeyUrl!,
      ifNoneMatch: ifChanged ? _indKeyETag : null,
    );
    _readAt = DateTime.now();
    if (read.notModified) return false;
    _indKeyMap = await parseIndKeyFile(utf8.decode(read.body!));
    _indKeyETag = read.etag;
    return true;
  }

  // Read the key file again if it has changed on the server and has not been
  // read in the last few seconds, as when a key is not found in it. Returns
  // whether anything new was read.

  static Future<bool> _rereadIfStale() async {
    var changed = false;
    await _withKeyFileLock(() async {
      final readAt = _readAt;
      if (readAt != null && DateTime.now().difference(readAt) < _rereadAfter) {
        return;
      }
      try {
        changed = await _read(ifChanged: _indKeyMap != null);
      } on Object catch (e) {
        debugPrint('IndividualKeyManager: could not reread the key file: $e');
      }
    });
    return changed;
  }

  /// Run [action] with exclusive access to the key file.

  static Future<void> _withKeyFileLock(Future<void> Function() action) {
    final done = Completer<void>();
    final previous = _keyFileLock;
    _keyFileLock = done.future;

    return previous.then((_) => action()).whenComplete(done.complete);
  }

  // Make a change to the key file: [apply] it to the copy in memory, and
  // write that back only if nobody has changed the file since this device
  // last read or wrote it. If somebody has, read it afresh, [apply] the
  // change to that, and try again. [apply] says whether it changed anything;
  // when it did not, nothing is written.

  static Future<void> _change(
    bool Function(Map<String, IndKeyRecord> map) apply,
  ) => _withKeyFileLock(() async {
    try {
      await _tryChange(apply);
    } on Object {
      // The copy in memory may now hold a change the server never got, so
      // it is read afresh before it is relied on again.

      _indKeyMap = null;
      _indKeyETag = null;
      rethrow;
    }
  });

  // Whether the server has been seen not to give the entity tag of what it
  // stores, which is said once.

  static bool _reportedNoETag = false;

  static Future<void> _tryChange(
    bool Function(Map<String, IndKeyRecord> map) apply,
  ) async {
    final map = _indKeyMap;
    final now = await changeIfUnchanged<Map<String, IndKeyRecord>>(
      current: map == null ? null : (state: map, etag: _indKeyETag),
      read: () async {
        await _read();
        return (state: _indKeyMap!, etag: _indKeyETag);
      },
      apply: apply,

      // Use full PUT overwrite instead of SPARQL PATCH — CSS servers may
      // accept the PATCH request (HTTP 200) without actually persisting the
      // triples.
      write: (state, ifMatch) async => putResourceIfMatch(
        _indKeyUrl ??= await getFileUrl(await getIndKeyPath()),
        await genIndKeyTTLStr(_indKeyUrl!, state),
        ifMatch: ifMatch,
      ),
      maxAttempts: _maxAttempts,
      onConflict: (attempt) => debugPrint(
        'IndividualKeyManager: the key file was changed elsewhere; making '
        'the change again on the latest copy (attempt $attempt)',
      ),
    );
    _indKeyMap = now.state;

    // Where the server does not say which version it now holds, the file is
    // read again before the next change.

    _indKeyETag = now.etag;
    if (now.etag == null && !_reportedNoETag) {
      _reportedNoETag = true;
      debugPrint(
        'IndividualKeyManager: the server gave no entity tag for the key '
        'file it stored, so it is read again before each change',
      );
    }
  }

  /// Generate the content of indKeyFile and save it (on server).
  ///
  /// This replaces the file whatever is in it, as setting it up does. Use
  /// [_change] for a change to the keys already there.

  static Future<void> saveIndividualKeys(
    Map<String, IndKeyRecord>? indKeyMap,
  ) async {
    _indKeyUrl ??= await getFileUrl(await getIndKeyPath());

    final result = await putResourceIfMatch(
      _indKeyUrl!,
      await genIndKeyTTLStr(_indKeyUrl!, indKeyMap),
    );
    _indKeyETag = result.etag;
  }

  /// Retrieve the (decrypted) individual key for an existing resource.
  ///
  /// Return null if the corresponding key does not exist. A key not in the
  /// copy of the key file in memory is looked for on the server, in case
  /// another device has added it since.

  static Future<Key?> getIndividualKey(
    String resourceUrl,
    Key masterKey,
  ) async {
    if (_indKeyMap == null) {
      await loadIndividualKeys();
    }

    assert(_indKeyMap != null);

    if (!_indKeyMap!.containsKey(resourceUrl) &&
        !(await _rereadIfStale() && _indKeyMap!.containsKey(resourceUrl))) {
      // Key not in own key map — allow caller to fall back to shared key map.
      return null;
    }

    final record = _indKeyMap![resourceUrl];
    assert(record != null);

    record!.key ??= _decrypt(record, masterKey);
    return record.key!;
  }

  // The individual key in [record], decrypted with [masterKey].

  static Key _decrypt(IndKeyRecord record, Key masterKey) => Key.fromBase64(
    decryptData(
      record.encKeyBase64,
      masterKey,
      IV.fromBase64(record.ivBase64),
      mode: AESMode.sic,
    ),
  );

  /// Add the (encrypted) individual key for file.

  static Future<void> addIndividualKey({
    required String resourcePath,
    required Key indKey,
    required Key masterKey,
    bool isFile = true,
  }) async {
    await addIndividualKeys(
      indKeys: {resourcePath: indKey},
      masterKey: masterKey,
      isFile: isFile,
    );
  }

  /// Add the (encrypted) individual keys for several resources at once,
  /// persisting the key file a single time.
  ///
  /// Every individual key lives in one file, `encryption/ind-keys.ttl`, which
  /// is rewritten in full on each change (a SPARQL PATCH is not usable here:
  /// CSS servers may answer 200 without persisting the triples). Registering
  /// keys one at a time therefore re-uploads the whole file per resource, and
  /// the file grows by one entry per encrypted file in the POD — so writing N
  /// new files costs O(N^2) bytes and N round trips of pure overhead. Adding
  /// the whole batch in one go reduces that to a single upload.

  static Future<void> addIndividualKeys({
    required Map<String, Key> indKeys,
    required Key masterKey,
    bool isFile = true,
  }) async {
    if (indKeys.isEmpty) {
      return;
    }

    final records = <String, IndKeyRecord>{};
    for (final entry in indKeys.entries) {
      final resourcePath = entry.key;
      final resourceUrl = await (isFile ? getFileUrl : getDirUrl)(resourcePath);

      final iv = genRandIV();
      final encIndKey = encryptData(
        entry.value.base64,
        masterKey,
        iv,
        mode: AESMode.sic,
      );

      records[resourceUrl] = IndKeyRecord(
        resourcePath: resourcePath,
        encKeyBase64: encIndKey,
        ivBase64: iv.base64,
      )..key = entry.value;
    }

    await _change((map) {
      map.addAll(records);
      return true;
    });
  }

  /// Whether an individual key is already registered for [resourceUrl].
  ///
  /// Loads the key file if it has not been read yet, but never writes.

  static Future<bool> hasIndividualKey(String resourceUrl) async {
    if (_indKeyMap == null) {
      await loadIndividualKeys();
    }
    return _indKeyMap!.containsKey(resourceUrl);
  }

  /// Remove the (encrypted) individual key for file.

  static Future<void> removeIndividualKey({
    required String resourcePath,
    bool isFile = true,
  }) async {
    final resourceUrl = await (isFile ? getFileUrl : getDirUrl)(resourcePath);

    var removed = false;
    await _change((map) => removed = map.remove(resourceUrl) != null);

    debugPrint(
      removed
          ? 'Deleted individual key for $resourcePath'
          : 'Individual key for "$resourcePath" does not exist, do nothing.',
    );
  }

  /// Re-encrypt all individual keys with a new master key.

  static Future<void> reEncryptIndividualKeys(
    Key oldMasterKey,
    Key newMasterKey,
  ) async {
    await _change((map) {
      for (final record in map.values) {
        // Decrypt with old key

        final indKey = record.key ??= _decrypt(record, oldMasterKey);

        // Encrypt with new key

        final iv = genRandIV();
        record.ivBase64 = iv.base64;
        record.encKeyBase64 = encryptData(
          indKey.base64,
          newMasterKey,
          iv,
          mode: AESMode.sic,
        );
      }

      // Save the re-encrypted keys, even when there are none.

      return true;
    });
  }

  /// Clear decrypted keys from memory.

  static void clearDecryptedKeys() {
    if (_indKeyMap != null && _indKeyMap!.isNotEmpty) {
      for (final record in _indKeyMap!.values) {
        record.key = null;
      }
    }
  }

  /// Get the current individual key map.

  static Map<String, IndKeyRecord>? getIndKeyMap() => _indKeyMap;
}
