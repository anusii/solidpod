// Time AES-GCM through encrypter_plus, as solidpod used before, against
// solidpod's own gcmEncrypt and gcmDecrypt, on data the size of a phone
// photo, and check the two agree.
//
// Run with:  dart run tool/gcm_benchmark.dart [megabytes]
// or, compiled as a release build would be:
//   dart compile exe tool/gcm_benchmark.dart -o /tmp/gcm && /tmp/gcm

// ignore_for_file: avoid_print

import 'dart:math' show Random;
import 'dart:typed_data' show Uint8List;

import 'package:encrypter_plus/encrypter_plus.dart';

import 'package:solidpod/src/solid/utils/aes_gcm.dart';

void main(List<String> args) {
  final megabytes = args.isEmpty ? 2.5 : double.parse(args.first);
  final random = Random(1);
  Uint8List bytes(int n) =>
      Uint8List.fromList(List.generate(n, (_) => random.nextInt(256)));

  final data = bytes((megabytes * 1024 * 1024).round());
  final key = Key(bytes(32));
  final iv = IV(bytes(16));
  final encrypter = Encrypter(AES(key, mode: AESMode.gcm));

  int time(void Function() run) {
    final clock = Stopwatch()..start();
    run();
    return clock.elapsedMilliseconds;
  }

  late Uint8List before;
  late Uint8List after;
  final oldEncrypt = time(
    () => before = encrypter.encryptBytes(data, iv: iv).bytes,
  );
  final newEncrypt = time(
    () => after = gcmEncrypt(data, key: key.bytes, iv: iv.bytes),
  );
  final oldDecrypt = time(
    () => encrypter.decryptBytes(Encrypted(before), iv: iv),
  );
  final newDecrypt = time(
    () => gcmDecrypt(after, key: key.bytes, iv: iv.bytes),
  );

  var same = before.length == after.length;
  for (var i = 0; same && i < before.length; i++) {
    same = before[i] == after[i];
  }

  print('AES-GCM on $megabytes MB');
  print(
    '  encrypt: encrypter_plus $oldEncrypt ms, solidpod $newEncrypt ms '
    '(${(oldEncrypt / newEncrypt).toStringAsFixed(0)}x)',
  );
  print(
    '  decrypt: encrypter_plus $oldDecrypt ms, solidpod $newDecrypt ms '
    '(${(oldDecrypt / newDecrypt).toStringAsFixed(0)}x)',
  );
  print('  identical output: $same');
}
