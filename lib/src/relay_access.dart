import 'package:dostr_core/dostr_core.dart';
import 'package:dostr_url_set/dostr_url_set.dart';
import 'purplestore.dart';

extension RelayAccess on PurpleStore {
  /// The stored events that match one of [filters], each one once
  Stream<Nip01Event> query(List<Filter> filters) =>
      _events(filters, closeOnEose: true);

  /// The stored events that match one of [filters], then the new ones, until
  /// the listener cancels
  Stream<Nip01Event> subscribe(List<Filter> filters) =>
      _events(filters, closeOnEose: false);

  /// Queues a signed event for the relays, without waiting for their answers
  Future<void> publish(Nip01Event event) async {
    if (relays.isEmpty) return;
    await publishQueue.publish(
      event,
      relaySet: UrlSet.explicit([...relays]),
      account: signer.publicKey,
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
