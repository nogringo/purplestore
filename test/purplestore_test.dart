import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:purplestore/purplestore.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:test/test.dart';

void main() {
  late MockRelay relay;
  late NostrSigner signer;

  setUp(() async {
    relay = MockRelay();
    await relay.start();
    addTearDown(() => relay.stop());
    signer = Bip340Signer(Bip340.generateKeyPair().privateKey);
  });

  /// A device of the user, with its own local database
  Future<PurpleStore> openStore({Set<RelayUrl>? relays}) async {
    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
    );
    final db = await newDatabaseFactoryMemory().openDatabase('test.db');
    addTearDown(() async {
      await relayManager.dispose();
      await db.close();
    });
    return PurpleStore(
      relayReqs: RelayReqs(
        relayManager: relayManager,
        eventVerifier: Bip340EventVerifier(),
      ),
      relayPublishes: RelayPublishes(relayManager: relayManager),
      signer: signer,
      relays: relays ?? {relay.url},
      db: db,
    );
  }

  Future<void> waitFor(bool Function() condition) async {
    final clock = Stopwatch()..start();
    while (!condition()) {
      if (clock.elapsed > const Duration(seconds: 5)) {
        fail('condition not met in time');
      }
      await Future.delayed(const Duration(milliseconds: 10));
    }
  }

  Map<String, Map<String, dynamic>?> dataById(QuerySnapshot snapshot) => {
    for (final doc in snapshot.docs) doc.id: doc.data(),
  };

  test('publishes a private document signed and encrypted', () async {
    final store = await openStore();
    final doc = await store.collection('words').add({'word': 'hello'});
    await waitFor(() => relay.events.isNotEmpty);

    final event = relay.events.single;
    expect(event.kind, PurpleStore.documentKind);
    expect(event.pubkey, signer.publicKey);
    expect(event.dTag, 'words/${doc.id}');
    expect(event.getFirstTag('collection'), 'words');
    expect(event.content, isNot(contains('hello')));
    expect(await Bip340EventVerifier().verify(event), isTrue);
  });

  test('publishes a public document in clear', () async {
    final store = await openStore();
    await store.collection('words').doc('a').set({
      'word': 'hello',
    }, private: false);
    await waitFor(() => relay.events.isNotEmpty);

    expect(relay.events.single.content, '{"word":"hello"}');
    expect((await store.collection('words').doc('a').get()).isEncrypted, false);
  });

  test('reads a document written on another device', () async {
    final phone = await openStore();
    final laptop = await openStore();
    await phone.collection('fruits').doc('apple').set({'color': 'red'});
    await waitFor(() => relay.events.isNotEmpty);

    final snapshot = await laptop.collection('fruits').doc('apple').get();
    expect(snapshot.exists, isTrue);
    expect(snapshot.isEncrypted, isTrue);
    expect(snapshot.data(), {'color': 'red'});
  });

  test('reads a collection written on another device', () async {
    final phone = await openStore();
    final laptop = await openStore();
    await phone.collection('fruits').doc('apple').set({'color': 'red'});
    await phone.collection('fruits').doc('banana').set({'color': 'yellow'});
    await phone.collection('words').doc('hello').set({'word': 'world'});
    await waitFor(() => relay.events.length == 3);

    expect(dataById(await laptop.collection('fruits').get()), {
      'apple': {'color': 'red'},
      'banana': {'color': 'yellow'},
    });
  });

  test('a collection ignores the documents of other authors', () async {
    final stranger = Bip340Signer(Bip340.generateKeyPair().privateKey);
    relay.publish(
      await stranger.sign(
        Nip01Event(
          pubkey: stranger.publicKey,
          kind: PurpleStore.documentKind,
          tags: [
            ['d', 'fruits/apple'],
            ['collection', 'fruits'],
          ],
          content: '{"color":"blue"}',
        ),
      ),
    );

    final store = await openStore();
    expect((await store.collection('fruits').get()).isEmpty, isTrue);
  });

  test('limits the documents of the collection, not those around it', () async {
    final phone = await openStore();
    for (final path in ['fruits', 'words']) {
      for (var i = 0; i < 3; i++) {
        await phone.collection(path).doc('$i').set({'number': i});
      }
    }
    await waitFor(() => relay.events.length == 6);

    for (final path in ['fruits', 'words']) {
      final laptop = await openStore();
      expect((await laptop.collection(path).get(limit: 2)).size, 2);
    }
  });

  test('only sends tag filters that relays index', () async {
    final store = await openStore();
    final collection = store.collection('fruits');
    await collection.get();
    await collection.doc('apple').get();
    await collection.doc('apple').delete();
    final listeners = [
      collection.onSnapshot().listen((_) {}),
      collection.doc('apple').onSnapshot().listen((_) {}),
    ];
    await waitFor(() => relay.received('REQ').length == 7);

    const fields = {'ids', 'authors', 'kinds', 'since', 'until', 'limit'};
    for (final req in relay.received('REQ')) {
      for (final key in (req[2] as Map).keys) {
        expect(key, anyOf(isIn(fields), matches(r'^#[a-zA-Z]$')));
      }
    }
    for (final listener in listeners) {
      await listener.cancel();
    }
  });

  test('update merges the fields', () async {
    final store = await openStore();
    final doc = store.collection('fruits').doc('apple');
    await doc.set({'color': 'red', 'size': 1});
    await doc.update({'size': 2});

    expect((await doc.get()).data(), {'color': 'red', 'size': 2});
  });

  test('delete requests the deletion of the event', () async {
    final store = await openStore();
    final doc = store.collection('fruits').doc('apple');
    await doc.set({'color': 'red'});
    await waitFor(() => relay.events.isNotEmpty);
    final published = relay.events.single;

    await doc.delete();
    await waitFor(() => relay.events.single.kind == 5);

    expect(relay.events.single.getTags('e'), [published.id]);
    expect((await doc.get()).exists, isFalse);
  });

  test('a document listener follows another device until cancelled', () async {
    final phone = await openStore();
    final laptop = await openStore();
    final snapshots = <DocumentSnapshot>[];
    final listener = laptop
        .collection('fruits')
        .doc('apple')
        .onSnapshot()
        .listen(snapshots.add);
    await waitFor(() => snapshots.isNotEmpty);
    expect(snapshots.single.exists, isFalse);

    await phone.collection('fruits').doc('apple').set({'color': 'red'});
    await waitFor(() => snapshots.length == 2);
    expect(snapshots.last.data(), {'color': 'red'});

    await listener.cancel();
    await waitFor(() => relay.activeSubscriptionCount == 0);
  });

  test('a collection listener reads each event once from two relays', () async {
    final other = MockRelay();
    await other.start();
    addTearDown(() => other.stop());
    final relays = {relay.url, other.url};
    final phone = await openStore(relays: relays);
    final laptop = await openStore(relays: relays);
    // longer than the 64 characters NIP-01 allows a subscription id
    final path = 'users/${signer.publicKey}/fruits';

    final snapshots = <QuerySnapshot>[];
    final listener = laptop.collection(path).onSnapshot().listen(snapshots.add);
    await waitFor(() => snapshots.isNotEmpty);

    await phone.collection(path).doc('apple').set({'color': 'red'});
    await waitFor(() => relay.events.isNotEmpty && other.events.isNotEmpty);
    await waitFor(() => snapshots.length > 1);
    await Future.delayed(const Duration(milliseconds: 100));

    expect(snapshots, hasLength(2));
    expect(dataById(snapshots.last), {
      'apple': {'color': 'red'},
    });
    await listener.cancel();
  });

  test('a collection listener does not query again for each event', () async {
    final phone = await openStore();
    for (var i = 0; i < 30; i++) {
      await phone.collection('fruits').doc('$i').set({'number': i});
    }
    await waitFor(() => relay.events.length == 30);

    final laptop = await openStore();
    final snapshots = <QuerySnapshot>[];
    final listener = laptop
        .collection('fruits')
        .onSnapshot()
        .listen(snapshots.add);
    // the initial one, then one for each event
    await waitFor(() => snapshots.length == 31);
    expect(snapshots.last.size, 30);

    // the initial query and the subscription
    expect(relay.received('REQ'), hasLength(2));
    await listener.cancel();
  });

  test('authenticates to a relay that asks for it', () async {
    relay
      ..requireAuthForEvents = true
      ..requireAuthForRequests = true;
    final phone = await openStore();
    final laptop = await openStore();
    await phone.collection('fruits').doc('apple').set({'color': 'red'});
    await waitFor(() => relay.events.isNotEmpty);

    expect((await laptop.collection('fruits').get()).size, 1);
    expect(relay.connectionsAuthenticatedAs(signer.publicKey), 2);
  });

  test('keeps a document locally when no relay is reachable', () async {
    await relay.stop();
    final store = await openStore();
    await store.collection('fruits').doc('apple').set({'color': 'red'});

    expect(dataById(await store.collection('fruits').get()), {
      'apple': {'color': 'red'},
    });
  });
}
