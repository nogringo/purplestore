A decentralized database that stores and syncs data on the Nostr protocol with real-time updates and local caching

## Getting started

PurpleStore talks to relays with [Dostr](https://github.com/nogringo/dostr).

```bash
dart pub add purplestore dostr_core dostr_bip340 dostr_event_store dostr_publish_queue
flutter pub add purplestore dostr_core dostr_bip340 dostr_event_store dostr_publish_queue
```

```dart
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_event_store/dostr_event_store.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:purplestore/purplestore.dart';

final relayManager = RelayManager(
  nostrTransportFactory: webSocketTransportFactory(),
);

final signer = Bip340Signer(privateKey);

final publishQueue = PublishQueue.withDostr(
  relayManager,
  store: MemoryPublishQueueStore(),
  authPolicyOf: (event, account) => AuthPolicy.allow(signer),
)..start();

final purpleStore = PurpleStore(
  relayReqs: RelayReqs(
    relayManager: relayManager,
    eventVerifier: Bip340EventVerifier(),
  ),
  publishQueue: publishQueue,
  signer: signer,
  relays: {RelayUrl.parse("wss://relay.example.com")},
  eventStore: MemoryEventStore(),
);
```

Keep one `RelayManager` and one `PublishQueue` for the whole app. `signer` takes any `NostrSigner`, a NIP-46 bunker or a NIP-07 extension included. A `PurpleStore` works for one account: create another one when the user switches accounts. They can share the same `eventStore` and the same `publishQueue`, whose `authPolicyOf` then picks the signer of `account`.

### Local storage

`eventStore` keeps the documents on the device, as the signed events, encrypted when they are private. `MemoryEventStore` forgets them on restart: they come back from the relays. To keep them across restarts, pass your own [`EventStore`](https://pub.dev/packages/dostr_event_store), on the database of your choice.

`get` and `update` ask the relays first, and use the local version when none is reachable. When the device has the document, or some of the collection, they give up a relay that sent nothing after 3 seconds, besides the authentication. To show a document or a collection without waiting for the relays, listen to it: `onSnapshot` starts with what is stored locally, then follows the changes, those made offline with the same `PurpleStore` included.

What `signer` decrypts stays in memory, so each version of a document is decrypted once per run. To keep that across restarts too, which spares requests to a remote signer, pass a [`CachedNostrSigner`](https://pub.dev/packages/dostr_signer) with a persistent `DecryptionCache`.

### Offline writes

`publishQueue` keeps each write and each deletion until every relay accepted it or refused it for good, and sends it again when a relay was unreachable. `MemoryPublishQueueStore` forgets on restart what is still to send. To keep it, pass your own [`PublishQueueStore`](https://pub.dev/packages/dostr_publish_queue), on the database of your choice.

```dart
// What the relays do not have yet
publishQueue.watchPending().listen((unsent) {
  print('${unsent.length} changes to send');
});

// When the user logs out: what is still to send is lost
await publishQueue.clearLocalAccountData(account: signer.publicKey);
```

## Usage

```dart
final collectionRef = purpleStore.collection("words");

// Listen to real-time updates
final subscription = collectionRef.onSnapshot().listen((snapshot) {
    print('Collection has ${snapshot.docs.length} documents');
});

// Create or update a document
final docRef = collectionRef.doc("hello");
await docRef.set({"word": "world"});

// Add a new document with auto-generated ID
final newDoc = await collectionRef.add({"word": "galaxy"});
print('Created document with ID: ${newDoc.id}');

// Query all documents
final snapshot = await collectionRef.get();
for (var word in snapshot.docs) {
    print('Document ${word.id}: ${word.data()}');
}

// Delete a document
await docRef.delete();
```

### Query

Filter and sort the documents of a snapshot in Dart.

```dart
final snapshot = await purpleStore.collection('users').get();
final adults = snapshot.docs.where((doc) => (doc.get<int>('age') ?? 0) >= 18);
```

## TODO

- [ ] Documents Sharing Capabilities (maybe)
- [ ] Query Capabilities (maybe)
- [ ] Use RxDart (maybe)

## Here is my Nostr for contact and donation.

https://nosta.me/b22b06b051fd5232966a9344a634d956c3dc33a7f5ecdcad9ed11ddc4120a7f2
