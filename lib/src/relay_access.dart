import 'package:async/async.dart';
import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'purplestore.dart';

/// How long a query waits for a relay that sends nothing, without counting the
/// authentication, when the device has something to fall back on
const fallbackTimeout = Duration(seconds: 3);

extension RelayAccess on PurpleStore {
  /// The stored events that match one of [filters], each one once
  ///
  /// With [hasFallback], a relay that sent nothing after [fallbackTimeout] is
  /// given up
  Stream<Nip01Event> query(List<Filter> filters, {bool hasFallback = false}) {
    if (!hasFallback) return _once(_request(filters).events.map(_eventOf));

    final first = _request(filters, timeout: fallbackTimeout);
    final answering = <RelayUrl>{};
    // the timeout of a request cannot be extended: a relay it cut off while it
    // was answering is asked again
    Stream<RelayReqEvent> second() {
      final cutOff = answering
          .where(
            (relay) =>
                first.outcomes[relay]?.status == RelayRequestStatus.timedOut,
          )
          .toSet();
      return cutOff.isEmpty
          ? const Stream.empty()
          : _request(filters, relays: cutOff).events;
    }

    return _once(
      Stream.fromIterable([
        () => first.events.map((received) {
          answering.add(received.relayUrl);
          return received;
        }),
        second,
      ]).asyncExpand((round) => round()).map(_eventOf),
    );
  }

  /// The stored events that match one of [filters], then the new ones, those
  /// of this device included, until the listener cancels
  Stream<Nip01Event> subscribe(List<Filter> filters) => _once(
    StreamGroup.merge([
      written.stream.where(
        (event) => filters.any((filter) => filter.matches(event)),
      ),
      _request(filters, closeOnEose: false).events.map(_eventOf),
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

  RelayReq _request(
    List<Filter> filters, {
    Set<RelayUrl>? relays,
    bool closeOnEose = true,
    Duration? timeout,
  }) => relayReqs.req(
    relays: {for (final relay in relays ?? this.relays) relay: filters},
    closeOnEose: closeOnEose,
    auth: AuthPolicy.allow(signer),
    timeout: timeout,
  );

  Nip01Event _eventOf(RelayReqEvent received) => received.event;

  Stream<Nip01Event> _once(Stream<Nip01Event> events) {
    final seen = <String>{};
    return events.where((event) => seen.add(event.id));
  }
}
