A decentralized database that stores and syncs data on the Nostr protocol with real-time updates and local caching

## Getting started

PurpleStore talks to relays with [Dostr](https://github.com/nogringo/dostr).

```bash
dart pub add purplestore dostr_core dostr_bip340 dostr_event_store
flutter pub add purplestore dostr_core dostr_bip340 dostr_event_store
```

```dart
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_event_store/dostr_event_store.dart';
import 'package:purplestore/purplestore.dart';

final relayManager = RelayManager(
  nostrTransportFactory: webSocketTransportFactory(),
);

final purpleStore = PurpleStore(
  relayReqs: RelayReqs(
    relayManager: relayManager,
    eventVerifier: Bip340EventVerifier(),
  ),
  relayPublishes: RelayPublishes(relayManager: relayManager),
  signer: Bip340Signer(privateKey),
  relays: {RelayUrl.parse("wss://relay.example.com")},
  eventStore: MemoryEventStore(),
);
```

Keep one `RelayManager` for the whole app. `signer` takes any `NostrSigner`, a NIP-46 bunker or a NIP-07 extension included. A `PurpleStore` works for one account: create another one when the user switches accounts. They can share the same `eventStore`.

### Local storage

`eventStore` keeps the documents on the device, as the signed events, encrypted when they are private. `MemoryEventStore` forgets them on restart: they come back from the relays, except what no relay received. To keep them across restarts, pass your own [`EventStore`](https://pub.dev/packages/dostr_event_store), on the database of your choice.

`get` and `update` ask the relays first, and use the local version when none is reachable. To show a document or a collection without waiting for the relays, listen to it: `onSnapshot` starts with what is stored locally.

What `signer` decrypts stays in memory, so each version of a document is decrypted once per run. To keep that across restarts too, which spares requests to a remote signer, pass a [`CachedNostrSigner`](https://pub.dev/packages/dostr_signer) with a persistent `DecryptionCache`.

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
