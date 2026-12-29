import 'dart:async';

import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_event_store/dostr_event_store.dart';
import 'package:dostr_publish_queue/dostr_publish_queue.dart';
import 'package:meta/meta.dart';
import 'collection.dart';

class PurpleStore {
  static const int documentKind = 33102;

  final RelayReqs relayReqs;

  /// Sends the documents and the deletions, again until the relays have them
  ///
  /// The app starts and disposes it. Its `authPolicyOf` authenticates to the
  /// relays that ask for it before they accept an event (NIP-42)
  final PublishQueue publishQueue;

  /// Signs, encrypts and decrypts the documents, and authenticates to the
  /// relays that ask for it before they answer a query (NIP-42)
  ///
  /// Keeps what it decrypts in memory, unless it was given as a
  /// [CachedNostrSigner], which has its own cache
  final NostrSigner signer;

  /// The relays the documents are read from and published to
  final Set<RelayUrl> relays;

  /// Keeps the events of the documents on the device, encrypted when private
  final EventStore eventStore;

  /// The events this device wrote, for its listeners
  @internal
  final StreamController<Nip01Event> written = StreamController.broadcast();

  PurpleStore({
    required this.relayReqs,
    required this.publishQueue,
    required NostrSigner signer,
    required this.relays,
    required this.eventStore,
  }) : signer = signer is CachedNostrSigner
           ? signer
           : CachedNostrSigner(signer, cache: MemoryDecryptionCache());

  /// Returns a reference to a collection
  CollectionReference collection(String path) {
    return CollectionReference(path: path, store: this);
  }
}
