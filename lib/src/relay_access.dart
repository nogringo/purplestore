import 'package:dostr_core/dostr_core.dart';
import 'purplestore.dart';

extension RelayAccess on PurpleStore {
  /// The stored events that match [filter], each one once
  Stream<Nip01Event> query(Filter filter) => _events(filter, closeOnEose: true);

  /// The stored events that match [filter], then the new ones, until the
  /// listener cancels
  Stream<Nip01Event> subscribe(Filter filter) =>
      _events(filter, closeOnEose: false);

  /// Sends a signed event to the relays, without waiting for their answers
  void publish(Nip01Event event) {
    relayPublishes.publish(
      event,
      relays: relays,
      auth: AuthPolicy.allow(signer),
    );
  }

  Stream<Nip01Event> _events(Filter filter, {required bool closeOnEose}) {
    final req = relayReqs.req(
      relays: {
        for (final relay in relays) relay: [filter],
      },
      closeOnEose: closeOnEose,
      auth: AuthPolicy.allow(signer),
    );
    final seen = <String>{};
    return req.events
        .map((received) => received.event)
        .where((event) => seen.add(event.id));
  }
}
