## 2.0.0

- **Breaking**: replace `ndk` with [Dostr](https://github.com/nogringo/dostr). `PurpleStore` takes `relayReqs`, `relayPublishes`, `signer` and `relays` instead of `ndk`
- **Breaking**: documents are published to `relays` only, no longer to the NIP-65 write relays of the user
- **Breaking**: a collection only holds the documents of its user, no longer those of other authors
- **Breaking**: a failed encryption or decryption throws the `SignerRequestException` of the signer
- Fix the collection queries, which most relays refused because they filtered on the `collection` tag
- `set` and `delete` wait for the signature, and throw when the signer refuses
- A collection listener no longer queries the relays again for each event

## 1.0.2

- update git repo url

## 1.0.1

- 160 pub point

## 1.0.0

- Initial version.
