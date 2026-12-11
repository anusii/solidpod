// The TTL wrapper of an encrypted file must come out exactly as the rdf
// serialiser would write it, however the ciphertext is put into it.

import 'dart:convert' show base64;
import 'dart:math' show Random;
import 'dart:typed_data' show Uint8List;

import 'package:encrypter_plus/encrypter_plus.dart' show IV;
import 'package:flutter_test/flutter_test.dart';
import 'package:rdf/rdf.dart';

import 'package:solidpod/src/solid/constants/common.dart';
import 'package:solidpod/src/solid/constants/schema.dart';
import 'package:solidpod/src/solid/utils/enc_in_place.dart';
import 'package:solidpod/src/solid/utils/key_helper.dart' show getPredicateUrl;
import 'package:solidpod/src/solid/utils/rdf.dart';

final _random = Random(20261212);

String _base64(int n) => base64.encode(
  Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256))),
);

String _slow({
  required String fileUrl,
  required String filePath,
  required String encData,
  required IV iv,
  String? inheritKeyFrom,
}) => tripleMapToTurtle(
  {
    URIRef(fileUrl): {
      solidTermsNS.ns.withAttr(pathPred): filePath,
      solidTermsNS.ns.withAttr(ivPred): iv.base64,
      solidTermsNS.ns.withAttr(inheritKeyPred): ?inheritKeyFrom,
      solidTermsNS.ns.withAttr(encDataPred): encData,
      solidTermsNS.ns.withAttr(encVersionPred): encVersion2,
    },
  },
  bindNamespaces: {solidTermsNS.prefix: solidTermsNS.ns},
);

void main() {
  const fileUrl = 'https://pod.example.org/me/app/data/photo.jpg.ttl';
  const filePath = 'app/data/photo.jpg.ttl';
  final iv = IV(Uint8List.fromList(List.generate(16, (i) => i)));

  for (final size in [0, 1, 2, 3, 100, 1000000]) {
    for (final inherit in [null, 'app/data/.thumbnails/']) {
      test('matches the serialiser for $size bytes, '
          '${inherit == null ? 'own key' : 'inherited key'}', () {
        final encData = _base64(size);
        expect(
          encTTLStr(
            fileUrl: fileUrl,
            filePath: filePath,
            encData: encData,
            iv: iv,
            inheritKeyFrom: inherit,
          ),
          _slow(
            fileUrl: fileUrl,
            filePath: filePath,
            encData: encData,
            iv: iv,
            inheritKeyFrom: inherit,
          ),
        );
      });
    }
  }

  test('reads back to the same ciphertext', () {
    final encData = _base64(5000);
    final ttl = encTTLStr(
      fileUrl: fileUrl,
      filePath: filePath,
      encData: encData,
      iv: iv,
    );
    final triples = turtleToTripleMap(ttl)[fileUrl]!;
    expect(triples[getPredicateUrl(encDataPred)], encData);
    expect(triples[getPredicateUrl(ivPred)], iv.base64);
  });

  test('falls back to the serialiser for anything but base64', () {
    const odd = 'not "base64" at all\n';
    expect(
      encTTLStr(fileUrl: fileUrl, filePath: filePath, encData: odd, iv: iv),
      _slow(fileUrl: fileUrl, filePath: filePath, encData: odd, iv: iv),
    );
  });
}
