import 'dart:async';
import 'dart:convert';
import 'package:dostr_core/dostr_core.dart';
import 'package:uuid/uuid.dart';
import 'document.dart';
import 'local_access.dart';
import 'purplestore.dart';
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

  /// Gets all documents in the collection, the last written first
  Future<QuerySnapshot> get({int? limit}) async {
    final stored = await store.eventStore.query([
      documentsFilter(),
      deletionsFilter(),
    ]);
    final hasFallback = stored.any(contains);

    // apart, so that the limit does not count the deletions
    final deletions = store
        .query([deletionsFilter()], hasFallback: hasFallback)
        .where(contains);
    final documents = store
        .query([documentsFilter()], hasFallback: hasFallback)
        .where(contains)
        .take(limit ?? 100);
    await Future.wait([_saveAll(deletions), _saveAll(documents)]);

    return _getLocal();
  }

  Future<void> _saveAll(Stream<Nip01Event> events) async {
    await for (final event in events) {
      await save(event);
    }
  }

  Future<QuerySnapshot> _getLocal() async =>
      QuerySnapshot(docs: await localDocuments(), collection: path);

  /// Creates a Nostr event for a document
  Future<Nip01Event> createDocumentEvent({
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

    return Nip01Event(
      pubkey: store.signer.publicKey,
      kind: PurpleStore.documentKind,
      tags: tags,
      content: content,
      createdAt: await nextCreatedAt(docId),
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

  /// Listen to real-time updates for this collection, from the local documents
  /// if there are some
  Stream<QuerySnapshot> onSnapshot() {
    final controller = StreamController<QuerySnapshot>.broadcast();

    // Get initial data, without waiting for the relays if some is stored
    final stored = _getLocal();
    stored
        .then((local) async {
          controller.add(local.isNotEmpty ? local : await get());
        })
        .catchError(controller.addError);

    // Subscribe to Nostr events for this collection
    final events = store
        .subscribe([documentsFilter(), deletionsFilter()])
        .where(contains);

    // one at a time, after the stored documents, so that the last snapshot is
    // the newest one
    final subscription = events
        .asyncMap((event) async {
          await stored.then((_) {}, onError: (_) {});
          await save(event);
          controller.add(await _getLocal());
        })
        .listen(null, onError: controller.addError);

    // Clean up on cancel
    controller.onCancel = subscription.cancel;

    return controller.stream;
  }
}
