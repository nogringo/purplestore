import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_event_store/dostr_event_store.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:purplestore/purplestore.dart';

void main() async {
  final relayManager = RelayManager(
    nostrTransportFactory: webSocketTransportFactory(),
  );

  final signer = Bip340Signer(Bip340.generateKeyPair().privateKey);

  final publishQueue = PublishQueue.withDostr(
    relayManager,
    store: MemoryPublishQueueStore(),
    authPolicyOf: (event, account) => AuthPolicy.allow(signer),
  )..start();

  final eventStore = MemoryEventStore();

  final purpleStore = PurpleStore(
    relayReqs: RelayReqs(
      relayManager: relayManager,
      eventVerifier: Bip340EventVerifier(),
    ),
    publishQueue: publishQueue,
    signer: signer,
    relays: {RelayUrl.parse("ws://localhost:7777")},
    eventStore: eventStore,
  );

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

  // Wait a bit for operations to complete
  await Future.delayed(Duration(seconds: 1));

  // Clean up resources properly
  await subscription.cancel();
  await publishQueue.dispose();
  await eventStore.close();
  await relayManager.dispose();

  print('Example completed and all resources cleaned up');
}
