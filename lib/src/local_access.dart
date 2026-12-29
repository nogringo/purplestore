import 'dart:convert';
import 'dart:math';
import 'package:dostr_core/dostr_core.dart';
import 'collection.dart';
import 'models/document_snapshot.dart';
import 'purplestore.dart';

extension LocalAccess on CollectionReference {
  /// Matches the document [id], or the documents of every collection, since
  /// relays only index single-letter tags: see [contains]
  Filter documentsFilter({String? id, int? limit}) => Filter(
    kinds: [PurpleStore.documentKind],
    authors: [store.signer.publicKey],
    dTags: id == null ? null : ['$path/$id'],
    limit: limit,
  );

  bool contains(Nip01Event event) =>
      event.getFirstTag('collection') == path &&
      (event.dTag?.startsWith('$path/') ?? false);

  /// Stores an event a relay sent, unless a newer version is stored
  Future<void> save(Nip01Event event) async {
    // throws before an unreadable version replaces a readable one
    if (!_isDeleted(event)) await _dataOf(event);
    await store.eventStore.add(event);
  }

  Future<List<DocumentSnapshot>> localDocuments() async => [
    for (final event in await store.eventStore.query([documentsFilter()]))
      if (contains(event) && !_isDeleted(event)) await _snapshotOf(event),
  ];

  Future<DocumentSnapshot?> localDocument(String id) async {
    final event = await _localEvent(id);
    return event == null || _isDeleted(event) ? null : _snapshotOf(event);
  }

  /// The current time, or later if the stored version is as recent: of two
  /// versions with the same `created_at`, NIP-01 keeps the lower id
  Future<int> nextCreatedAt(String id) async {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final current = await _localEvent(id);
    return current == null ? now : max(now, current.createdAt + 1);
  }

  Future<Nip01Event?> _localEvent(String id) async =>
      (await store.eventStore.query([documentsFilter(id: id)])).firstOrNull;

  Future<DocumentSnapshot> _snapshotOf(Nip01Event event) async {
    final date = DateTime.fromMillisecondsSinceEpoch(event.createdAt * 1000);
    return DocumentSnapshot(
      id: event.dTag!.substring(path.length + 1),
      data: await _dataOf(event),
      createdAt: date,
      updatedAt: date,
      collection: path,
      exists: true,
      isEncrypted: _isEncrypted(event),
    );
  }

  Future<Map<String, dynamic>> _dataOf(Nip01Event event) async {
    final content = _isEncrypted(event)
        ? await decryptContent(event.content)
        : event.content;
    return jsonDecode(content) as Map<String, dynamic>;
  }

  bool _isEncrypted(Nip01Event event) =>
      event.tags.any((tag) => tag.firstOrNull == 'nip44');

  bool _isDeleted(Nip01Event event) => event.getFirstTag('deleted') == 'true';
}
