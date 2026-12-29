A decentralized database that stores and syncs data on the Nostr protocol with real-time updates and local caching

## Getting started

PurpleStore talks to relays with [Dostr](https://github.com/nogringo/dostr).

```bash
dart pub add purplestore dostr_core dostr_bip340 sembast
flutter pub add purplestore dostr_core dostr_bip340 sembast
```

```dart
import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:purplestore/purplestore.dart';
import 'package:sembast/sembast_io.dart';

final relayManager = RelayManager(
  nostrTransportFactory: webSocketTransportFactory(),
);
final db = await databaseFactoryIo.openDatabase("/database.db");

final purpleStore = PurpleStore(
  relayReqs: RelayReqs(
    relayManager: relayManager,
    eventVerifier: Bip340EventVerifier(),
  ),
  relayPublishes: RelayPublishes(relayManager: relayManager),
  signer: Bip340Signer(privateKey),
  relays: {RelayUrl.parse("wss://relay.example.com")},
  db: db,
);
```

Keep one `RelayManager` for the whole app. `signer` takes any `NostrSigner`, a NIP-46 bunker or a NIP-07 extension included. A `PurpleStore` works for one account: create another one, with its own database, when the user switches accounts.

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

For queries, use [Sembast](https://pub.dev/packages/sembast) directly.

```dart
import 'package:sembast/sembast.dart';

// Access the Sembast database from PurpleStore
final db = purpleStore.db;

// Query documents from the global store
final store = stringMapStoreFactory.store('documents');

// Find all documents in a collection
final finder = Finder(
  filter: Filter.equals('collection', 'users'),
);
final records = await store.find(db, finder: finder);
```

## TODO

- [ ] Documents Sharing Capabilities (maybe)
- [ ] Query Capabilities (maybe)
- [ ] Use RxDart (maybe)

## Here is my Nostr for contact and donation.

https://nosta.me/b22b06b051fd5232966a9344a634d956c3dc33a7f5ecdcad9ed11ddc4120a7f2
