import 'package:dostr_core/dostr_core.dart';
import 'purplestore.dart';

extension RelayAccess on PurpleStore {
  /// The stored events that match one of [filters], each one once
  Stream<Nip01Event> query(List<Filter> filters) =>
      _events(filters, closeOnEose: true);

  /// The stored events that match one of [filters], then the new ones, until
  /// the listener cancels
  Stream<Nip01Event> subscribe(List<Filter> filters) =>
      _events(filters, closeOnEose: false);

  /// Sends a signed event to the relays, without waiting for their answers
  void publish(Nip01Event event) {
    relayPublishes.publish(
      event,
      relays: relays,
      auth: AuthPolicy.allow(signer),
    );
  }

  Stream<Nip01Event> _events(
    List<Filter> filters, {
    required bool closeOnEose,
  }) {
    final req = relayReqs.req(
      relays: {for (final relay in relays) relay: filters},
      closeOnEose: closeOnEose,
      auth: AuthPolicy.allow(signer),
    );
    final seen = <String>{};
    return req.events
        .map((received) => received.event)
        .where((event) => seen.add(event.id));
  }
}
