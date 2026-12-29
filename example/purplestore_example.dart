import 'dart:io';

import 'package:dostr_bip340/dostr_bip340.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:path/path.dart';
import 'package:purplestore/purplestore.dart';
import 'package:sembast/sembast_io.dart';

void main() async {
  final relayManager = RelayManager(
    nostrTransportFactory: webSocketTransportFactory(),
  );

  final keyPair = Bip340.generateKeyPair();

  final dir = await Directory.systemTemp.createTemp("purplestore_example");
  final dbPath = join(dir.path, 'my_database.db');
  final db = await databaseFactoryIo.openDatabase(dbPath);

  final purpleStore = PurpleStore(
    relayReqs: RelayReqs(
      relayManager: relayManager,
      eventVerifier: Bip340EventVerifier(),
    ),
    relayPublishes: RelayPublishes(relayManager: relayManager),
    signer: Bip340Signer(keyPair.privateKey),
    relays: {RelayUrl.parse("ws://localhost:7777")},
    db: db,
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
  await db.close();
  await relayManager.dispose();

  print('Example completed and all resources cleaned up');
}
