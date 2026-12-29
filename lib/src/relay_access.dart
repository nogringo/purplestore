import 'package:async/async.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'purplestore.dart';

/// How long a query waits for the relays when the device has a version to fall
/// back on
const fallbackTimeout = Duration(seconds: 3);

extension RelayAccess on PurpleStore {
  /// The stored events that match one of [filters], each one once
  ///
  /// [timeout], 10 seconds by default, does not count the authentication
  Stream<Nip01Event> query(List<Filter> filters, {Duration? timeout}) =>
      _once(_received(filters, closeOnEose: true, timeout: timeout));

  /// The stored events that match one of [filters], then the new ones, those
  /// of this device included, until the listener cancels
  Stream<Nip01Event> subscribe(List<Filter> filters) => _once(
    StreamGroup.merge([
      written.stream.where(
        (event) => filters.any((filter) => filter.matches(event)),
      ),
      _received(filters, closeOnEose: false),
    ]),
  );

  /// Stores a signed event, tells the listeners, and queues it for the relays
  Future<void> write(Nip01Event event) async {
    // Before the local store, which nothing sends to the relays
    await _publish(event);
    await eventStore.add(event);
    written.add(event);
  }

  /// Queues a signed event for the relays, without waiting for their answers
  Future<void> _publish(Nip01Event event) async {
    if (relays.isEmpty) return;
    await publishQueue.publish(
      event,
      relaySet: UrlSet.explicit([...relays]),
      account: signer.publicKey,
    );
  }

  Stream<Nip01Event> _received(
    List<Filter> filters, {
    required bool closeOnEose,
    Duration? timeout,
  }) {
    final req = relayReqs.req(
      relays: {for (final relay in relays) relay: filters},
      closeOnEose: closeOnEose,
      auth: AuthPolicy.allow(signer),
      timeout: timeout,
    );
    return req.events.map((received) => received.event);
  }

  Stream<Nip01Event> _once(Stream<Nip01Event> events) {
    final seen = <String>{};
    return events.where((event) => seen.add(event.id));
  }
}
