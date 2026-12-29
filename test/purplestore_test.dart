import 'dart:async';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_event_store/dostr_event_store.dart';
import 'package:dostr_mock_relay/dostr_mock_relay.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:purplestore/purplestore.dart';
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

  /// A device of the user, with its own local events
  Future<PurpleStore> openStore({
    Set<RelayUrl>? relays,
    NostrSigner? account,
    EventStore? events,
    PublishQueueStore? unsent,
  }) async {
    final relayManager = RelayManager(
      nostrTransportFactory: webSocketTransportFactory(),
      reconnectGiveUpAfter: const Duration(seconds: 1),
    );
    final eventStore = events ?? MemoryEventStore();
    final owner = account ?? signer;
    final publishQueue = PublishQueue.withDostr(
      relayManager,
      store: unsent ?? MemoryPublishQueueStore(),
      authPolicyOf: (_, _) => AuthPolicy.allow(owner),
      publishTimeout: const Duration(seconds: 1),
      tickInterval: const Duration(milliseconds: 100),
      initialBackoff: const Duration(milliseconds: 100),
    )..start();
    addTearDown(() async {
      await publishQueue.dispose();
      await relayManager.dispose();
      await eventStore.close();
    });
    return PurpleStore(
      relayReqs: RelayReqs(
        relayManager: relayManager,
        eventVerifier: Bip340EventVerifier(),
      ),
      publishQueue: publishQueue,
      signer: owner,
      relays: relays ?? {relay.url},
      eventStore: eventStore,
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

  Future<void> allSent(PurpleStore store) =>
      store.publishQueue.watchPending().firstWhere((unsent) => unsent.isEmpty);

  /// Waits until an attempt to send what [store] wrote last has failed
  Future<void> sendFailed(PurpleStore store) => store.publishQueue
      .watchPending()
      .firstWhere((unsent) => (unsent.lastOrNull?.attempts ?? 0) > 0);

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
    await waitFor(() => relay.received('REQ').length == 8);

    const fields = {'ids', 'authors', 'kinds', 'since', 'until', 'limit'};
    for (final req in relay.received('REQ')) {
      for (final filter in req.skip(2).cast<Map>()) {
        for (final key in filter.keys) {
          expect(key, anyOf(isIn(fields), matches(r'^#[a-zA-Z]$')));
        }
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

  test('update keeps a document public or private', () async {
    final store = await openStore();
    for (final private in [true, false]) {
      final doc = store.collection('fruits').doc('$private');
      await doc.set({'color': 'red'}, private: private);
      await doc.update({'size': 2});

      final snapshot = await doc.get();
      expect(snapshot.isEncrypted, private);
      expect(snapshot.data(), {'color': 'red', 'size': 2});
    }
    await waitFor(
      () => relay.events.any(
        (event) => event.content == '{"color":"red","size":2}',
      ),
    );
  });

  test('a stored document follows the changes of another device', () async {
    final phone = (await openStore()).collection('fruits').doc('apple');
    final laptop = (await openStore()).collection('fruits').doc('apple');
    await phone.set({'color': 'red'});
    await waitFor(() => relay.received('EVENT').length == 1);
    expect((await laptop.get()).data(), {'color': 'red'});

    await phone.set({'color': 'green'});
    await waitFor(() => relay.received('EVENT').length == 2);
    expect((await laptop.get()).data(), {'color': 'green'});

    await phone.delete();
    await waitFor(() => relay.events.any((event) => event.kind == 5));
    expect((await laptop.get()).exists, isFalse);
  });

  test('update keeps the fields another device wrote', () async {
    final phone = (await openStore()).collection('fruits').doc('apple');
    final laptop = (await openStore()).collection('fruits').doc('apple');
    await phone.set({'color': 'red'});
    await waitFor(() => relay.received('EVENT').length == 1);
    await laptop.get();
    await phone.update({'color': 'green'});
    await waitFor(() => relay.received('EVENT').length == 2);

    await laptop.update({'size': 2});
    expect((await laptop.get()).data(), {'color': 'green', 'size': 2});
  });

  test('a document listener starts with the local version at once', () async {
    relay.answerRequests = false;
    final doc = (await openStore()).collection('fruits').doc('apple');
    await doc.set({'color': 'red'});

    final snapshot = await doc.onSnapshot().first.timeout(
      const Duration(seconds: 2),
    );
    expect(snapshot.data(), {'color': 'red'});
  });

  test('a collection listener starts with the local documents', () async {
    relay.answerRequests = false;
    final collection = (await openStore()).collection('fruits');
    await collection.doc('apple').set({'color': 'red'});

    final snapshot = await collection.onSnapshot().first.timeout(
      const Duration(seconds: 2),
    );
    expect(dataById(snapshot), {
      'apple': {'color': 'red'},
    });
  });

  test('a collection listener then gives what the relays have', () async {
    final events = MemoryEventStore();
    final phone = (await openStore()).collection('fruits');
    await phone.doc('apple').set({'color': 'red'});
    await waitFor(() => relay.received('EVENT').length == 1);
    await (await openStore(events: events)).collection('fruits').get();
    await phone.doc('apple').delete();
    await phone.doc('banana').set({'color': 'yellow'});
    await waitFor(() => relay.received('EVENT').length == 3);

    final snapshots = <QuerySnapshot>[];
    final listener = (await openStore(
      events: events,
    )).collection('fruits').onSnapshot().listen(snapshots.add);
    await waitFor(
      () => snapshots.lastOrNull?.docs.map((doc) => doc.id).join() == 'banana',
    );
    expect(dataById(snapshots.first), {
      'apple': {'color': 'red'},
    });
    await listener.cancel();
  });

  test('a collection listener does not start empty', () async {
    final phone = (await openStore()).collection('fruits');
    await phone.doc('apple').set({'color': 'red'});
    await waitFor(() => relay.events.isNotEmpty);

    final laptop = (await openStore()).collection('fruits');
    expect((await laptop.onSnapshot().first).size, 1);
  });

  String? colorIn(Object snapshot) => switch (snapshot) {
    QuerySnapshot(:final docs) => docs.firstOrNull?.get('color'),
    DocumentSnapshot() => snapshot.get('color'),
    _ => null,
  };

  final listeners = <String, Stream<Object> Function(CollectionReference)>{
    'collection': (fruits) => fruits.onSnapshot(),
    'document': (fruits) => fruits.doc('apple').onSnapshot(),
  };
  for (final MapEntry(key: name, value: listen) in listeners.entries) {
    test('a $name listener receives its errors, then goes on', () async {
      final key = Bip340.generateKeyPair().privateKey;
      final phone = (await openStore(
        account: Bip340Signer(key),
      )).collection('fruits').doc('apple');
      await phone.set({'color': 'red'});
      await waitFor(() => relay.events.isNotEmpty);

      final refusing = _HookedSigner(key, () async => throw _Refused());
      final laptop = await openStore(account: refusing);
      final snapshots = <Object>[];
      final errors = <Object>[];
      final listener = listen(
        laptop.collection('fruits'),
      ).listen(snapshots.add, onError: errors.add);
      // one of the initial read, one of the event
      await waitFor(() => errors.length == 2);
      expect(errors, everyElement(isA<_Refused>()));
      expect(snapshots, isEmpty);

      refusing.beforeDecrypt = () async {};
      await phone.set({'color': 'green'});
      await waitFor(() => snapshots.isNotEmpty);
      await listener.cancel();
    });

    test('a cancelled $name listener reports nothing', () async {
      final key = Bip340.generateKeyPair().privateKey;
      final phone = await openStore(account: Bip340Signer(key));
      await phone.collection('fruits').doc('apple').set({'color': 'red'});
      await waitFor(() => relay.events.isNotEmpty);

      final asked = Completer<void>();
      final answer = Completer<void>();
      final slow = _HookedSigner(key, () {
        if (!asked.isCompleted) asked.complete();
        return answer.future;
      });
      final laptop = await openStore(account: slow);
      final listener = listen(laptop.collection('fruits')).listen((_) {});
      await asked.future;

      await listener.cancel();
      await laptop.eventStore.close();
      answer.complete();
      // an uncaught error would fail the test
      await Future.delayed(const Duration(milliseconds: 200));
    });

    test('a $name listener shows local changes when offline', () async {
      final fruits = (await openStore()).collection('fruits');
      await fruits.doc('apple').set({'color': 'red'});
      final colors = <String?>[];
      final listener = listen(
        fruits,
      ).listen((snapshot) => colors.add(colorIn(snapshot)));
      await waitFor(() => colors.isNotEmpty);

      await relay.stop();
      await fruits.doc('apple').set({'color': 'green'});
      await waitFor(() => colors.last == 'green');
      await listener.cancel();
    });

    test('a $name listener shows local changes without relays', () async {
      final fruits = (await openStore(relays: {})).collection('fruits');
      final colors = <String?>[];
      final listener = listen(
        fruits,
      ).listen((snapshot) => colors.add(colorIn(snapshot)));
      await waitFor(() => colors.isNotEmpty);

      await fruits.doc('apple').set({'color': 'red'});
      await waitFor(() => colors.length == 2);
      await fruits.doc('apple').delete();
      await waitFor(() => colors.length == 3);
      expect(colors, [null, 'red', null]);
      await listener.cancel();
    });

    test('a $name listener shows a local change once', () async {
      final store = await openStore();
      final fruits = store.collection('fruits');
      final colors = <String?>[];
      final listener = listen(
        fruits,
      ).listen((snapshot) => colors.add(colorIn(snapshot)));
      await waitFor(() => colors.isNotEmpty);

      await fruits.doc('apple').set({'color': 'red'});
      await allSent(store);
      // the time for the relay to send it back
      await Future.delayed(const Duration(milliseconds: 200));
      expect(colors, [null, 'red']);
      await listener.cancel();
    });

    test('a $name listener ends with the newest version', () async {
      final key = Bip340.generateKeyPair().privateKey;
      final events = MemoryEventStore();
      final before = await openStore(
        account: Bip340Signer(key),
        events: events,
        relays: {},
      );
      await before.collection('fruits').doc('apple').set({'color': 'red'});

      final answer = Completer<void>();
      var asked = 0;
      final slowAtFirst = _HookedSigner(
        key,
        () async => asked++ == 0 ? await answer.future : null,
      );
      final fruits = (await openStore(
        account: slowAtFirst,
        events: events,
        relays: {},
      )).collection('fruits');
      final colors = <String?>[];
      final listener = listen(
        fruits,
      ).listen((snapshot) => colors.add(colorIn(snapshot)));
      await waitFor(() => asked == 1);

      await fruits.doc('apple').set({'color': 'green'});
      await Future.delayed(const Duration(milliseconds: 100));
      answer.complete();
      await waitFor(() => colors.contains('red') && colors.contains('green'));
      expect(colors, ['red', 'green']);
      await listener.cancel();
    });
  }

  test('delete requests the deletion of the event', () async {
    final store = await openStore();
    final doc = store.collection('fruits').doc('apple');
    await doc.set({'color': 'red'});
    await waitFor(() => relay.events.isNotEmpty);
    final published = relay.events.single;

    await doc.delete();
    await waitFor(() => relay.events.single.kind == 5);

    final deletion = relay.events.single;
    expect(deletion.getTags('e'), [published.id]);
    expect(deletion.getTags('a'), [
      '${PurpleStore.documentKind}:${signer.publicKey}:fruits/apple',
    ]);
    expect(deletion.getTags('k'), ['${PurpleStore.documentKind}']);
    expect((await doc.get()).exists, isFalse);
  });

  test('delete does not wait for a relay that went down', () async {
    final store = await openStore();
    final doc = store.collection('fruits').doc('apple');
    await doc.set({'color': 'red'});
    await allSent(store);

    await relay.stop();
    await doc.delete().timeout(const Duration(seconds: 2));
    expect(
      await store.eventStore.query([
        Filter(kinds: [33102]),
      ]),
      isEmpty,
    );
  });

  test('deletes a document the device does not have, even offline', () async {
    final phone = await openStore();
    await phone.collection('fruits').doc('apple').set({'color': 'red'});
    await allSent(phone);

    await relay.stop();
    final laptop = await openStore();
    await laptop.collection('fruits').doc('apple').delete();
    await relay.start();
    await allSent(laptop);
    expect(relay.events.single.kind, 5);
    expect((await phone.collection('fruits').get()).isEmpty, isTrue);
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

    // the initial queries, of the documents and the deletions, and the
    // subscription
    expect(relay.received('REQ'), hasLength(3));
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
    final doc = store.collection('fruits').doc('apple');
    expect((await doc.get()).data(), {'color': 'red'});
    await doc.update({'size': 2});
    expect((await doc.get()).data(), {'color': 'red', 'size': 2});
  });

  test('what is stored does not wait long for a silent relay', () async {
    final store = await openStore();
    final fruits = store.collection('fruits');
    final words = store.collection('words');
    final emptied = store.collection('emptied');
    for (final id in ['apple', 'banana', 'cherry']) {
      await fruits.doc(id).set({'name': id});
    }
    await fruits.doc('cherry').delete();
    await words.doc('hello').set({'word': 'world'});
    await emptied.doc('old').set({'word': 'gone'});
    await emptied.doc('old').delete();
    await allSent(store);
    relay.answerRequests = false;

    final (apple, _, cherry, allWords, nothing) = await (
      fruits.doc('apple').get(),
      fruits.doc('banana').update({'size': 2}),
      fruits.doc('cherry').get(),
      words.get(),
      emptied.get(),
    ).wait.timeout(const Duration(seconds: 5));
    expect(apple.data(), {'name': 'apple'});
    expect(cherry.exists, isFalse);
    expect(dataById(allWords), {
      'hello': {'word': 'world'},
    });
    expect(nothing.isEmpty, isTrue);
    expect((await fruits.doc('banana').get()).data(), {
      'name': 'banana',
      'size': 2,
    });
  });

  test('a stored collection waits for a relay that is answering', () async {
    final phone = (await openStore()).collection('fruits');
    for (final id in ['apple', 'banana', 'cherry']) {
      await phone.doc(id).set({'name': id});
    }
    await waitFor(() => relay.events.length == 3);
    relay.onMessage = (client, message) {
      if (message.first != 'REQ') return false;
      final filter = Filter.fromJson(message[2] as Map<String, dynamic>);
      final events = relay.matchingEvents(filter).toList();
      void send(Iterable<Nip01Event> some) {
        for (final event in some) {
          client.send(['EVENT', message[1], event.toJson()]);
        }
      }

      send(events.take(1));
      Timer(const Duration(milliseconds: 3500), () {
        send(events.skip(1));
        client.send(['EOSE', message[1]]);
      });
      return true;
    };

    final laptop = (await openStore()).collection('fruits');
    await laptop.doc('date').set({'name': 'date'});
    expect((await laptop.get()).size, 4);
  });

  test('what the device does not have waits for a slow relay', () async {
    final phone = await openStore();
    await phone.collection('fruits').doc('apple').set({'color': 'red'});
    await allSent(phone);
    final stored = relay.events;

    final slow = MockRelay();
    await slow.start(events: stored, delayResponse: const Duration(seconds: 4));
    addTearDown(() => slow.stop());
    final laptop = await openStore(relays: {slow.url});
    final (apple, fruits) = await (
      laptop.collection('fruits').doc('apple').get(),
      laptop.collection('fruits').get(),
    ).wait;
    expect(apple.data(), {'color': 'red'});
    expect(fruits.size, 1);
  });

  test('an edit made offline is sent once the relay is back', () async {
    final phone = await openStore();
    final doc = phone.collection('fruits').doc('apple');
    await doc.set({'color': 'red'});
    await allSent(phone);

    await relay.stop();
    await doc.set({'color': 'green'});
    await sendFailed(phone);
    await relay.start();
    await allSent(phone);

    expect((await doc.get()).data(), {'color': 'green'});
    final laptop = await openStore();
    expect(dataById(await laptop.collection('fruits').get()), {
      'apple': {'color': 'green'},
    });
  });

  test('a deletion made offline is sent once the relay is back', () async {
    final phone = await openStore();
    final doc = phone.collection('fruits').doc('apple');
    await doc.set({'color': 'red'});
    await allSent(phone);

    await relay.stop();
    await doc.delete();
    await sendFailed(phone);
    await relay.start();
    await allSent(phone);

    final laptop = await openStore();
    expect((await laptop.collection('fruits').get()).isEmpty, isTrue);
  });

  test('what was written offline is sent after a restart', () async {
    final unsent = MemoryPublishQueueStore();
    final phone = await openStore(unsent: unsent);
    for (final id in ['apple', 'banana']) {
      await phone.collection('fruits').doc(id).set({'name': id});
    }
    await allSent(phone);

    await relay.stop();
    await phone.collection('fruits').doc('apple').set({'name': 'pear'});
    await phone.collection('fruits').doc('banana').delete();
    await phone.publishQueue.dispose();
    await relay.start();

    await allSent(await openStore(unsent: unsent));
    final laptop = await openStore();
    expect(dataById(await laptop.collection('fruits').get()), {
      'apple': {'name': 'pear'},
    });
  });

  test('queues the events under the account that wrote them', () async {
    final store = await openStore();
    final doc = store.collection('fruits').doc('apple');
    await doc.set({'color': 'red'});
    await doc.delete();

    final queued = await store.publishQueue.listAll();
    expect(queued.map((record) => record.event.kind), [
      PurpleStore.documentKind,
      5,
    ]);
    expect(queued.map((record) => record.account).toSet(), {signer.publicKey});
  });

  test('works without relays', () async {
    final store = await openStore(relays: {});
    final doc = store.collection('fruits').doc('apple');
    await doc.set({'color': 'red'});
    expect((await doc.get()).data(), {'color': 'red'});
    await doc.delete();
    expect((await doc.get()).exists, isFalse);
  });

  /// The event of a public document, as the account wrote it at [createdAt]
  Future<Nip01Event> documentEvent(
    String path,
    String content, {
    required int createdAt,
    NostrSigner? author,
  }) {
    author ??= signer;
    return author.sign(
      Nip01Event(
        pubkey: author.publicKey,
        kind: PurpleStore.documentKind,
        tags: [
          ['d', path],
          ['collection', path.split('/').first],
        ],
        content: content,
        createdAt: createdAt,
      ),
    );
  }

  test('the last of the writes of one second wins', () async {
    final store = await openStore();
    final doc = store.collection('fruits').doc('apple');
    for (var i = 0; i < 10; i++) {
      await doc.set({'number': i}, private: false);
    }
    expect((await doc.get()).data(), {'number': 9});
    await waitFor(() => relay.events.singleOrNull?.content == '{"number":9}');
  });

  test(
    'an older version from a relay does not replace the local one',
    () async {
      relay.publish(
        await documentEvent('fruits/apple', '{"color":"old"}', createdAt: 1000),
      );
      final events = MemoryEventStore();
      await events.add(
        await documentEvent('fruits/apple', '{"color":"new"}', createdAt: 2000),
      );
      final collection = (await openStore(events: events)).collection('fruits');

      final snapshots = <DocumentSnapshot>[];
      final listener = collection
          .doc('apple')
          .onSnapshot()
          .listen(snapshots.add);
      await waitFor(() => snapshots.length == 2);
      expect(snapshots.last.data(), {'color': 'new'});
      expect(dataById(await collection.get()), {
        'apple': {'color': 'new'},
      });
      await listener.cancel();
    },
  );

  test('a collection gives the newer version a relay just sent', () async {
    final events = MemoryEventStore();
    await events.add(
      await documentEvent('fruits/apple', '{"color":"old"}', createdAt: 1000),
    );
    relay.publish(
      await documentEvent('fruits/apple', '{"color":"new"}', createdAt: 2000),
    );

    final store = await openStore(events: events);
    expect(dataById(await store.collection('fruits').get()), {
      'apple': {'color': 'new'},
    });
  });

  test('a document ignores the versions of other authors', () async {
    relay.publish(
      await documentEvent(
        'fruits/apple',
        '{"color":"blue"}',
        createdAt: 1000,
        author: Bip340Signer(Bip340.generateKeyPair().privateKey),
      ),
    );

    final store = await openStore();
    final doc = store.collection('fruits').doc('apple');
    expect((await doc.get()).exists, isFalse);
  });

  test(
    'a deleted document stays deleted when a relay sends it again',
    () async {
      final store = await openStore();
      final collection = store.collection('fruits');
      await collection.doc('apple').set({'color': 'red'});
      await waitFor(() => relay.events.isNotEmpty);
      final published = relay.events.single;
      await collection.doc('apple').delete();

      final other = MockRelay();
      await other.start(events: [published]);
      addTearDown(() => other.stop());
      final later = await openStore(
        relays: {other.url},
        events: store.eventStore,
      );
      expect((await later.collection('fruits').get()).isEmpty, isTrue);
      expect(
        (await later.collection('fruits').doc('apple').get()).exists,
        isFalse,
      );
    },
  );

  test('a deletion reaches a device that was offline', () async {
    final phone = await openStore();
    final events = MemoryEventStore();
    final laptop = await openStore(events: events);
    for (final id in ['apple', 'banana']) {
      await phone.collection('fruits').doc(id).set({'name': id});
    }
    await waitFor(() => relay.events.length == 2);
    expect((await laptop.collection('fruits').get()).size, 2);

    await phone.collection('fruits').doc('apple').delete();
    await waitFor(() => relay.events.any((event) => event.kind == 5));

    final reopened = (await openStore(events: events)).collection('fruits');
    expect(dataById(await reopened.get()), {
      'banana': {'name': 'banana'},
    });
    expect((await reopened.doc('apple').get()).exists, isFalse);
  });

  test('the listeners follow a deletion made on another device', () async {
    final phone = await openStore();
    final laptop = await openStore();
    await phone.collection('fruits').doc('apple').set({'color': 'red'});
    await waitFor(() => relay.events.isNotEmpty);

    final fruits = <QuerySnapshot>[];
    final apples = <DocumentSnapshot>[];
    final collection = laptop.collection('fruits');
    final listeners = [
      collection.onSnapshot().listen(fruits.add),
      collection.doc('apple').onSnapshot().listen(apples.add),
    ];
    await waitFor(() => fruits.length == 2 && apples.length == 2);
    expect(fruits.last.size, 1);
    expect(apples.last.exists, isTrue);

    await phone.collection('fruits').doc('apple').delete();
    await waitFor(() => fruits.last.isEmpty && !apples.last.exists);
    for (final listener in listeners) {
      await listener.cancel();
    }
  });

  test('a listener ignores the deletions of other collections', () async {
    final store = await openStore();
    final words = store.collection('words').doc('hello');
    await words.set({'word': 'world'});
    final snapshots = <QuerySnapshot>[];
    final listener = store
        .collection('fruits')
        .onSnapshot()
        .listen(snapshots.add);
    await waitFor(() => snapshots.isNotEmpty);

    await words.delete();
    await waitFor(() => relay.events.any((event) => event.kind == 5));
    await Future.delayed(const Duration(milliseconds: 100));
    expect(snapshots, hasLength(1));
    await listener.cancel();
  });

  test('a document can be written again right after its deletion', () async {
    final phone = await openStore();
    final laptop = await openStore();
    final doc = phone.collection('fruits').doc('apple');
    for (var i = 0; i < 3; i++) {
      await doc.set({'color': 'red'}, private: false);
      await doc.delete();
      expect((await phone.collection('fruits').get()).isEmpty, isTrue);
    }
    await doc.set({'color': 'red'}, private: false);
    expect((await doc.get()).exists, isTrue);
    await allSent(phone);

    expect(dataById(await laptop.collection('fruits').get()), {
      'apple': {'color': 'red'},
    });
  });

  test('a document is gone even if a relay missed its deletion', () async {
    final other = MockRelay();
    await other.start();
    addTearDown(() => other.stop());
    final both = {relay.url, other.url};
    final phone = await openStore(relays: both);
    await phone.collection('fruits').doc('apple').set({'color': 'red'});
    await waitFor(() => relay.events.isNotEmpty && other.events.isNotEmpty);
    final shared = await openStore(events: phone.eventStore);
    await shared.collection('fruits').doc('apple').delete();
    await waitFor(() => relay.events.single.kind == 5);
    expect(other.events.single.kind, PurpleStore.documentKind);

    final laptop = (await openStore(relays: both)).collection('fruits');
    expect((await laptop.doc('apple').get()).exists, isFalse);
    expect((await laptop.get()).isEmpty, isTrue);
  });

  test('deletes a document no relay has', () async {
    await relay.stop();
    final store = await openStore();
    final doc = store.collection('fruits').doc('apple');
    await doc.set({'color': 'red'});
    await doc.delete();
    expect((await doc.get()).exists, isFalse);
  });

  test('two accounts can share an event store', () async {
    final events = MemoryEventStore();
    final mine = await openStore(events: events);
    final other = await openStore(
      events: events,
      account: Bip340Signer(Bip340.generateKeyPair().privateKey),
    );
    await mine.collection('fruits').doc('apple').set({'color': 'red'});
    await other.collection('fruits').doc('apple').set({'color': 'green'});

    expect(dataById(await mine.collection('fruits').get()), {
      'apple': {'color': 'red'},
    });
    expect(dataById(await other.collection('fruits').get()), {
      'apple': {'color': 'green'},
    });
  });

  test('asks the signer to decrypt each version once', () async {
    var decryptions = 0;
    final counting = _HookedSigner(
      Bip340.generateKeyPair().privateKey,
      () async => decryptions++,
    );
    final store = await openStore(account: counting);
    final collection = store.collection('fruits');
    await collection.doc('apple').set({'color': 'red'});
    await collection.doc('banana').set({'color': 'yellow'});
    for (var i = 0; i < 3; i++) {
      expect((await collection.get()).size, 2);
    }

    expect(decryptions, 2);
  });
}

class _HookedSigner extends Bip340Signer {
  Future<void> Function() beforeDecrypt;

  _HookedSigner(super.privateKey, this.beforeDecrypt);

  @override
  Future<String> decryptNip44({
    required String ciphertext,
    required String senderPubkey,
  }) async {
    await beforeDecrypt();
    return super.decryptNip44(
      ciphertext: ciphertext,
      senderPubkey: senderPubkey,
    );
  }
}

class _Refused implements Exception {}
