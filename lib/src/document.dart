import 'dart:async';
import 'package:dostr_core/dostr_core.dart';
import 'collection.dart';
import 'local_access.dart';
import 'models/document_snapshot.dart';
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

    // Broadcast to Nostr network
    collection.store.publish(event);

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
    await set(mergedData);
  }

  /// Deletes a document
  Future<void> delete() async {
    final store = collection.store;

    // First, get the current document event to find its ID
    final events = store.query(collection.documentsFilter(id: id, limit: 1));

    String? eventIdToDelete;
    await for (final event in events) {
      eventIdToDelete = event.id;
      break;
    }

    if (eventIdToDelete != null) {
      // Broadcast NIP-09 deletion event
      final deletion = await store.signer.sign(
        Nip01Event(
          pubkey: store.signer.publicKey,
          kind: 5,
          tags: [
            ['e', eventIdToDelete],
          ],
          content: 'delete',
        ),
      );
      store.publish(deletion);

      // Refuse the document if a relay still sends it
      await store.eventStore.add(deletion);
    }

    // The local version may not be the one the relays have
    await store.eventStore.remove([collection.documentsFilter(id: id)]);
  }

  /// Gets a document snapshot
  Future<DocumentSnapshot> get() async {
    final local = await collection.localDocument(id);
    if (local != null) return local;

    // Try to fetch from Nostr if not in local store
    final events = collection.store.query(
      collection.documentsFilter(id: id, limit: 1),
    );
    await for (final event in events) {
      await collection.save(event);
      break;
    }

    return _getLocal();
  }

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

  /// Listen to real-time updates for this document
  Stream<DocumentSnapshot> onSnapshot() {
    final controller = StreamController<DocumentSnapshot>.broadcast();

    // Get initial data
    get().then((snapshot) {
      controller.add(snapshot);
    });

    // Subscribe to Nostr events for this specific document
    final events = collection.store.subscribe(
      collection.documentsFilter(id: id),
    );

    // one at a time, so that the last snapshot is the newest one
    final subscription = events
        .asyncMap((event) async {
          await collection.save(event);
          controller.add(await _getLocal());
        })
        .listen(null);

    // Clean up on cancel
    controller.onCancel = subscription.cancel;

    return controller.stream;
  }

  @override
  String toString() => 'DocumentReference($path)';
}
