import 'dart:async';
import 'dart:convert';
import 'package:dostr_core/dostr_core.dart' as nostr;
import 'package:sembast/sembast.dart';
import 'package:uuid/uuid.dart';
import 'document.dart';
import 'purplestore.dart';
import 'models/document_snapshot.dart';
import 'models/query_snapshot.dart';
import 'relay_access.dart';

class CollectionReference {
  final String path;
  final PurpleStore store;
  final _uuid = const Uuid();

  CollectionReference({required this.path, required this.store});

  /// Returns a reference to a document with a specific ID
  DocumentReference doc(String id) {
    return DocumentReference(id: id, collection: this);
  }

  /// Creates a new document with an auto-generated ID
  Future<DocumentReference> add(
    Map<String, dynamic> data, {
    bool private = true,
  }) async {
    final docId = _uuid.v4();
    final docRef = doc(docId);
    await docRef.set(data, private: private);
    return docRef;
  }

  /// Gets all documents in the collection
  Future<QuerySnapshot> get({int? limit}) async {
    final docs = await _getLocal();

    // Also fetch from Nostr relays
    final events = store.query(_ownDocuments).where(_isInCollection);

    final nostrDocs = <String, DocumentSnapshot>{};
    await for (final event in events.take(limit ?? 100)) {
      // Skip deleted documents
      if (event.tags.any((tag) => tag[0] == 'deleted' && tag[1] == 'true')) {
        continue;
      }

      // Extract document ID from d tag
      final dTag = event.tags.firstWhere(
        (tag) => tag[0] == 'd',
        orElse: () => ['d', ''],
      );
      if (dTag[1].isEmpty) continue;

      final docId = dTag[1].split('/').last;

      // Check if document is encrypted
      final isEncrypted = event.tags.any((tag) => tag[0] == 'nip44');

      // Decrypt if necessary
      String content;
      if (isEncrypted) {
        content = await decryptContent(event.content);
      } else {
        content = event.content;
      }

      // Parse document data
      final data = jsonDecode(content) as Map<String, dynamic>;

      // Store the event locally
      await storeEventLocal(docId: docId, event: event, documentData: data);

      // Add to results if not already in local results
      if (!docs.any((doc) => doc.id == docId)) {
        nostrDocs[docId] = DocumentSnapshot(
          id: docId,
          data: data,
          createdAt: DateTime.fromMillisecondsSinceEpoch(
            event.createdAt * 1000,
          ),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(
            event.createdAt * 1000,
          ),
          collection: path,
          exists: true,
          isEncrypted: event.tags.any((tag) => tag[0] == 'nip44'),
        );
      }
    }

    // Add Nostr documents that weren't in local store
    docs.addAll(nostrDocs.values);

    return QuerySnapshot(docs: docs, collection: path);
  }

  // relays only index single-letter tags, so they cannot filter on `collection`
  nostr.Filter get _ownDocuments => nostr.Filter(
    kinds: [PurpleStore.documentKind],
    authors: [store.signer.publicKey],
  );

  bool _isInCollection(nostr.Nip01Event event) =>
      event.getFirstTag('collection') == path;

  /// Gets the documents of the collection that are in the local store
  Future<List<DocumentSnapshot>> _getLocal() async {
    final docs = <DocumentSnapshot>[];

    final globalStore = stringMapStoreFactory.store('documents');
    final records = await globalStore.find(
      store.db,
      finder: Finder(filter: Filter.equals('collection', path)),
    );

    for (final record in records) {
      final docData = record.value['content'] as Map<String, dynamic>;
      final eventData = record.value['event'] as Map<String, dynamic>;
      final docId = record.value['docId'] as String;

      final createdAt = eventData['created_at'] as int;
      final tags = eventData['tags'] as List;
      final isEncrypted = tags.any(
        (tag) => tag is List && tag.isNotEmpty && tag[0] == 'nip44',
      );

      docs.add(
        DocumentSnapshot(
          id: docId,
          data: docData,
          createdAt: DateTime.fromMillisecondsSinceEpoch(createdAt * 1000),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(createdAt * 1000),
          collection: path,
          exists: true,
          isEncrypted: isEncrypted,
        ),
      );
    }

    return docs;
  }

  /// Creates a Nostr event for a document
  Future<nostr.Nip01Event> createDocumentEvent({
    required String docId,
    required Map<String, dynamic> data,
    bool private = false,
  }) async {
    final dTag = '$path/$docId';

    final tags = [
      ['d', dTag],
      ['collection', path],
    ];

    // Add encryption tag if private
    if (private) {
      tags.add(['nip44']);
    }

    final content = private
        ? await _encryptContent(jsonEncode(data))
        : jsonEncode(data);

    return nostr.Nip01Event(
      pubkey: store.signer.publicKey,
      kind: PurpleStore.documentKind,
      tags: tags,
      content: content,
    );
  }

  Future<String> _encryptContent(String content) {
    return store.signer.encryptNip44(
      plaintext: content,
      recipientPubkey: store.signer.publicKey,
    );
  }

  Future<String> decryptContent(String encryptedContent) {
    return store.signer.decryptNip44(
      ciphertext: encryptedContent,
      senderPubkey: store.signer.publicKey,
    );
  }

  /// Stores a Nostr event locally in Sembast
  Future<void> storeEventLocal({
    required String docId,
    required nostr.Nip01Event event,
    required Map<String, dynamic> documentData,
  }) async {
    // Use a single global store for all documents
    final globalStore = stringMapStoreFactory.store('documents');
    final key = '$path/$docId';

    // Store with minimal structure
    await globalStore.record(key).put(store.db, {
      'event': event.toJson(),
      'collection': path,
      'docId': docId,
      'content': documentData, // Always decrypted/parsed JSON
    });
  }

  /// Listen to real-time updates for this collection
  Stream<QuerySnapshot> onSnapshot() {
    final controller = StreamController<QuerySnapshot>.broadcast();

    // Get initial data
    get().then((snapshot) {
      controller.add(snapshot);
    });

    // Subscribe to Nostr events for this collection
    final events = store.subscribe(_ownDocuments).where(_isInCollection);

    // one at a time, so that the last snapshot is the newest one
    final subscription = events
        .asyncMap((event) async {
          // Check if it's a deletion
          final isDeleted = event.tags.any(
            (tag) => tag.isNotEmpty && tag[0] == 'deleted' && tag[1] == 'true',
          );

          // Extract document ID
          final dTag = event.tags.firstWhere(
            (tag) => tag[0] == 'd',
            orElse: () => ['d', ''],
          );
          if (dTag[1].isEmpty) return;

          final docId = dTag[1].split('/').last;

          if (isDeleted) {
            // Remove from local store
            final globalStore = stringMapStoreFactory.store('documents');
            final key = '$path/$docId';
            await globalStore.record(key).delete(store.db);
          } else {
            // Check if document is encrypted
            final isEncrypted = event.tags.any((tag) => tag[0] == 'nip44');

            // Decrypt if necessary
            String content;
            if (isEncrypted) {
              content = await decryptContent(event.content);
            } else {
              content = event.content;
            }

            // Parse and store
            final data = jsonDecode(content) as Map<String, dynamic>;
            await storeEventLocal(
              docId: docId,
              event: event,
              documentData: data,
            );
          }

          // Emit updated snapshot
          controller.add(
            QuerySnapshot(docs: await _getLocal(), collection: path),
          );
        })
        .listen(null);

    // Clean up on cancel
    controller.onCancel = subscription.cancel;

    return controller.stream;
  }
}
