NIP-XX
======

NostrDB - Document Database Protocol
-------------------------------------

`draft` `optional`

This NIP defines a protocol for implementing a document database on top of Nostr, to store, query, and sync structured data across relays.

## Event Structure

### Event Kind

This NIP uses kind `33102` for all database documents.

### Tag Structure

Each document event MUST include the following tags:

#### Public document

```json
{
  "kind": 33102,
  "tags": [
    ["d", "<collection>/<documentId>"],
    ["collection", "<collection>"],
  ],
  "content": "<json>",
}
```

#### Private document

```json
{
  "kind": 33102,
  "tags": [
    ["d", "<collection>/<documentId>"],
    ["collection", "<collection>"],
    ["nip44"]
  ],
  "content": "nip_44(<json>)",
}
```

#### Required Tags

- `d`: Composite identifier in format `collection/documentId` for replaceability
- `collection`: Collection name (alphanumeric, underscore, dash only)

## Operations

### Collection Reference

Collections are logical groupings of documents. A collection path is a string identifier that can be hierarchical:

- Root collection: `users`
- Subcollection: `users/user123/posts`

### Deletion

A document is deleted with a [NIP-09](https://github.com/nostr-protocol/nips/blob/master/09.md) deletion request that names its address:

```json
{
  "kind": 5,
  "tags": [
    ["e", "<id of the document event>"],
    ["a", "33102:<pubkey>:<collection>/<documentId>"],
    ["k", "33102"]
  ],
  "content": "",
}
```

The `a` and `k` tags are REQUIRED: the other clients of the user find the deletions of a document with the `#a` filter, and those of every collection with `#k`. Clients that store documents MUST read these requests and remove the versions up to their `created_at`.

A document written again after its deletion MUST have a later `created_at` than the deletion request.

## Privacy Considerations

- Documents are public by default on Nostr
- Implementations SHOULD support NIP-44 encryption for sensitive data
- Use NIP-42 relay authentication for access control
- Consider separate relays for private collections
