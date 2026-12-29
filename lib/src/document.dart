import 'dart:async';
import 'dart:math';
import 'package:dostr_core/dostr_core.dart';
import 'collection.dart';
import 'local_access.dart';
import 'models/document_snapshot.dart';
import 'purplestore.dart';
import 'relay_access.dart';

class DocumentReference {
  final String id;
  final CollectionReference collection;

  DocumentReference({required this.id, required this.collection});

  String get path => '${collection.path}/$id';

  /// Creates or overwrites a document
  Future<void> set(Map<String, dynamic> data, {bool private = true}) async {
    // Create Nostr event
    final event = await collection.store.signer.sign(
      await collection.createDocumentEvent(
        docId: id,
        data: data,
        private: private,
      ),
    );

    // Before the local store, which nothing sends to the relays
    await collection.store.publish(event);

    // Store the event locally
    await collection.store.eventStore.add(event);
  }

  /// Updates fields in a document (merge)
  Future<void> update(Map<String, dynamic> data) async {
    // Get existing document
    final snapshot = await get();
    if (!snapshot.exists) {
      throw Exception('Document does not exist');
    }

    // Merge with existing data
    final currentData = snapshot.data() ?? {};
    final mergedData = {...currentData, ...data};

    // Set with merged data
    await set(mergedData, private: snapshot.isEncrypted);
  }

  /// Deletes a document, on the other devices of the user too
  Future<void> delete() async {
    final store = collection.store;

    // The relays may have another version than the local one
    final versions = {
      ?await collection.localEvent(id),
      ...await store
          .query([collection.documentsFilter(id: id, limit: 1)])
          .take(1)
          .toList(),
    };
    if (versions.isEmpty) return;

    // NIP-09 deletes the versions up to the date of the deletion
    final createdAt = versions
        .map((version) => version.createdAt)
        .fold(await collection.nextCreatedAt(id), max);
    final deletion = await store.signer.sign(
      Nip01Event(
        pubkey: store.signer.publicKey,
        kind: deletionKind,
        tags: [
          for (final version in versions) ['e', version.id],
          ['a', collection.address(id)],
          ['k', '${PurpleStore.documentKind}'],
        ],
        content: 'delete',
        createdAt: createdAt,
      ),
    );

    await store.publish(deletion);
    await store.eventStore.add(deletion);
  }

  /// Gets a document snapshot, from the local store if no relay is reachable
  Future<DocumentSnapshot> get() async {
    // Every relay is asked, since one may have missed the deletion
    final events = collection.store.query(_filters);
    await for (final event in events) {
      await collection.save(event);
    }

    return _getLocal();
  }

  List<Filter> get _filters => [
    collection.documentsFilter(id: id),
    collection.deletionsFilter(id: id),
  ];

  Future<DocumentSnapshot> _getLocal() async =>
      await collection.localDocument(id) ??
      DocumentSnapshot(
        id: id,
        data: null,
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
        collection: collection.path,
        exists: false,
      );

  /// Listen to real-time updates for this document, from the local version if
  /// there is one
  Stream<DocumentSnapshot> onSnapshot() {
    final controller = StreamController<DocumentSnapshot>.broadcast();

    // Get initial data, without waiting for the relays if it is stored
    collection
        .localDocument(id)
        .then((local) async {
          controller.add(local ?? await get());
        })
        .catchError(controller.addError);

    // Subscribe to Nostr events for this specific document
    final events = collection.store.subscribe(_filters);

    // one at a time, so that the last snapshot is the newest one
    final subscription = events
        .asyncMap((event) async {
          await collection.save(event);
          controller.add(await _getLocal());
        })
        .listen(null, onError: controller.addError);

    // Clean up on cancel
    controller.onCancel = subscription.cancel;

    return controller.stream;
  }

  @override
  String toString() => 'DocumentReference($path)';
}
