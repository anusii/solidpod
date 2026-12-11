// Two devices changing the same key file must not lose each other's keys.

import 'package:flutter_test/flutter_test.dart';

import 'package:solidpod/src/solid/utils/conditional_change.dart';

/// A file on a server that refuses a write made over a version it no longer
/// holds, as a Solid server does with If-Match, or with [tags] false, one
/// that gives no entity tags and so cannot.

class FakeServer {
  FakeServer({this.tags = true, this.tagOnWrite = true});

  final bool tags;
  final bool tagOnWrite;
  Map<String, String> stored = {};
  int version = 0;
  int reads = 0;
  int writes = 0;

  /// Run once before the next write lands, as another device would.

  void Function()? beforeNextWrite;

  String get etag => '"$version"';

  Future<TaggedState<Map<String, String>>> read() async {
    reads++;
    return (state: Map.of(stored), etag: tags ? etag : null);
  }

  Future<ConditionalWrite> write(
    Map<String, String> state,
    String? ifMatch,
  ) async {
    final interfere = beforeNextWrite;
    beforeNextWrite = null;
    interfere?.call();
    if (ifMatch != null && ifMatch != etag) {
      return (conflict: true, etag: null);
    }
    writes++;
    stored = Map.of(state);
    version++;
    return (conflict: false, etag: tags && tagOnWrite ? etag : null);
  }
}

/// One device's view of the file, kept between changes as solidpod does.

class Device {
  Device(this.server);

  final FakeServer server;
  TaggedState<Map<String, String>>? copy;

  Future<void> change(bool Function(Map<String, String>) apply) async {
    copy = await changeIfUnchanged<Map<String, String>>(
      current: copy,
      read: server.read,
      apply: apply,
      write: server.write,
    );
  }

  Future<void> add(String key) => change((m) {
    m[key] = 'key of $key';
    return true;
  });

  Future<void> remove(String key) => change((m) => m.remove(key) != null);
}

void main() {
  test('keeps both devices\' keys when they add in turn', () async {
    final server = FakeServer();
    final a = Device(server);
    final b = Device(server);

    await a.add('a1'); // A reads, then writes.
    await b.add('b1'); // B reads after A wrote, then writes.
    await a.add('a2'); // A's copy is stale: refused, reread, written.
    await b.add('b2');

    expect(server.stored.keys, unorderedEquals(['a1', 'b1', 'a2', 'b2']));
  });

  test('keeps a key written between reading and writing', () async {
    final server = FakeServer();
    final a = Device(server);
    final b = Device(server);
    await a.add('a1');
    await b.add('b1');
    await a.add('a2');

    // B writes b2 in the moment between A applying a3 and writing it.

    server.beforeNextWrite = () {
      server.stored['b2'] = 'key of b2';
      server.version++;
    };
    await a.add('a3');

    expect(server.stored.keys, unorderedEquals(['a1', 'b1', 'a2', 'b2', 'a3']));
  });

  test('a removal on one device does not bring back or drop others', () async {
    final server = FakeServer();
    final a = Device(server);
    final b = Device(server);
    await a.add('a1');
    await a.add('a2');
    await b.add('b1');

    await a.remove('a1');

    expect(server.stored.keys, unorderedEquals(['a2', 'b1']));
  });

  test('a single device reads the file only once', () async {
    final server = FakeServer();
    final a = Device(server);
    for (var i = 0; i < 10; i++) {
      await a.add('k$i');
    }
    expect(server.reads, 1);
    expect(server.writes, 10);
  });

  test('nothing is written when nothing changes', () async {
    final server = FakeServer();
    final a = Device(server);
    await a.add('a1');
    await a.remove('missing');
    expect(server.writes, 1);
  });

  test('reads before each change when writes return no tag', () async {
    final server = FakeServer(tagOnWrite: false);
    final a = Device(server);
    final b = Device(server);
    await a.add('a1');
    await b.add('b1');
    await a.add('a2');
    expect(server.stored.keys, unorderedEquals(['a1', 'b1', 'a2']));
    expect(server.reads, 3);
  });

  test('reads before each change on a server without tags', () async {
    final server = FakeServer(tags: false);
    final a = Device(server);
    final b = Device(server);
    await a.add('a1');
    await b.add('b1');
    await a.add('a2');
    expect(server.stored.keys, unorderedEquals(['a1', 'b1', 'a2']));
  });

  test('gives up when the file keeps changing', () async {
    final server = FakeServer();
    final a = Device(server);
    await a.add('a1');

    var interfering = 0;
    void interfere() {
      interfering++;
      server.version++;
      server.beforeNextWrite = interfere;
    }

    server.beforeNextWrite = interfere;
    await expectLater(a.add('a2'), throwsException);
    expect(interfering, 5);
    expect(server.stored.keys, ['a1']);
  });
}
