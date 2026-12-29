import 'package:dostr_core/dostr_core.dart';
import 'package:sembast/sembast.dart';
import 'collection.dart';

class PurpleStore {
  static const int documentKind = 33102;

  final RelayReqs relayReqs;
  final RelayPublishes relayPublishes;

  /// Signs, encrypts and decrypts the documents, and authenticates to the
  /// relays that ask for it (NIP-42)
  final NostrSigner signer;

  /// The relays the documents are read from and published to
  final Set<RelayUrl> relays;

  final Database db;

  PurpleStore({
    required this.relayReqs,
    required this.relayPublishes,
    required this.signer,
    required this.relays,
    required this.db,
  });

  /// Returns a reference to a collection
  CollectionReference collection(String path) {
    return CollectionReference(path: path, store: this);
  }
}
