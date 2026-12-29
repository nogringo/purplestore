## 2.0.0

- **Breaking**: replace `ndk` with [Dostr](https://github.com/nogringo/dostr). `PurpleStore` takes `relayReqs`, `publishQueue`, `signer` and `relays` instead of `ndk`
- **Breaking**: replace `sembast` with the `EventStore` of [dostr_event_store](https://pub.dev/packages/dostr_event_store). `PurpleStore` takes `eventStore` instead of `db`, and does not read the databases of the previous versions
- **Breaking**: private documents are stored encrypted, so a query on their content goes through the snapshots
- **Breaking**: remove `CollectionReference.storeEventLocal`
- **Breaking**: documents are published to `relays` only, no longer to the NIP-65 write relays of the user
- **Breaking**: a collection or a document only gives what its user wrote, no longer the versions of other authors
- **Breaking**: a failed encryption or decryption throws the `SignerRequestException` of the signer
- Fix the collection queries, which most relays refused because they filtered on the `collection` tag
- `set` and `delete` wait for the signature, and throw when the signer refuses
- A collection listener no longer queries the relays again for each event
- A collection listener starts with the local documents, without waiting for the relays
- Fix the listeners not showing what the device itself wrote or deleted until a relay sent it back, so never while offline
- Fix the errors of a listener, such as a decryption the user refused, which were uncaught instead of reaching its `onError`
- Fix the writes and the deletions no relay received, which were never sent again: the `PublishQueue` of [dostr_publish_queue](https://pub.dev/packages/dostr_publish_queue) sends them until the relays have them, after a restart too if its store is kept
- Fix an older version from a relay replacing a newer local one
- Fix `CollectionReference.get` giving the local version of a document when a relay just sent a newer one
- Fix the relays keeping the first of two writes made in the same second
- Fix deletions, which the other devices of the user never saw: `delete` names the address of the document, and collections and listeners apply the deletions the relays have
- `delete` no longer waits for the relays, which took 10 seconds when the connection had dropped, and also deletes a document the device does not have while offline
- A deleted document no longer comes back when a relay still sends it
- Fix `DocumentReference.get` and `update` missing what another device changed: they ask every relay each time, and use the local version when none is reachable
- `get` and `update` give up a relay that sent nothing after 3 seconds when the device has the document or the collection, instead of 10 when the connection had dropped
- Fix `update` making a public document private
- A collection gives its documents from the last written to the first

## 1.0.2

- update git repo url

## 1.0.1

- 160 pub point

## 1.0.0

- Initial version.
