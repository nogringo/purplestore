import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_event_store/dostr_event_store.dart';
import 'collection.dart';

class PurpleStore {
  static const int documentKind = 33102;

  final RelayReqs relayReqs;
  final RelayPublishes relayPublishes;

  /// Signs, encrypts and decrypts the documents, and authenticates to the
  /// relays that ask for it (NIP-42)
  ///
  /// Keeps what it decrypts in memory, unless it was given as a
  /// [CachedNostrSigner], which has its own cache
  final NostrSigner signer;

  /// The relays the documents are read from and published to
  final Set<RelayUrl> relays;

  /// Keeps the events of the documents on the device, encrypted when private
  final EventStore eventStore;

  PurpleStore({
    required this.relayReqs,
    required this.relayPublishes,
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
