import '../sync/sync_client.dart';

typedef RequestNotice = ({String title, String body});

/// What to tell someone about [requests] since the last look, updating
/// [seen] (status by `<username>|<request id>`) in place. The owner hears
/// about series friends ask for; a friend hears how theirs were answered.
/// The owner's first look announces what is already waiting; a friend's
/// first look only records.
RequestNotice? requestNotice(
  List<SeriesRequest> requests,
  Map<String, String> seen, {
  required String username,
  required bool owner,
}) {
  final fresh = <SeriesRequest>[];
  for (final r in requests) {
    final key = '$username|${r.id}';
    final last = seen[key];
    if (owner
        ? last == null && r.status == 'waiting'
        : last == 'waiting' && r.status != 'waiting') {
      fresh.add(r);
    }
    seen[key] = r.status;
  }
  if (fresh.isEmpty) return null;
  // The same series asked for twice is named once.
  final titles = {for (final r in fresh) r.title}.toList();
  final names = titles.length > 3
      ? '${titles.take(3).join(', ')} and ${titles.length - 3} more'
      : titles.join(', ');
  if (owner) {
    final who = {for (final r in fresh) ?r.username};
    return (
      title: fresh.length == 1 ? 'New request' : '${fresh.length} new requests',
      body: who.length == 1 ? '${who.first} asked for $names' : names,
    );
  }
  if (fresh.length == 1) {
    return fresh.first.status == 'added'
        ? (title: 'Request added', body: '$names is on its way to the library')
        : (title: 'Request declined', body: names);
  }
  return (title: 'Your requests were answered', body: names);
}
