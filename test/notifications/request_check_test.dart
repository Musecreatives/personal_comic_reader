import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/core/notifications/request_check.dart';
import 'package:shaddai_reader/core/sync/sync_client.dart';

SeriesRequest _r(int id, String title, String status) =>
    SeriesRequest(id: id, title: title, status: status, username: 'ada');

void main() {
  test('the owner hears once about each waiting request', () {
    final seen = <String, String>{};
    notice(List<SeriesRequest> r) =>
        requestNotice(r, seen, username: 'me', owner: true);

    final first = notice([_r(1, 'Batman', 'waiting'), _r(2, 'Batman', 'waiting'),
        _r(3, 'Doom', 'declined')]);
    expect(first!.title, '2 new requests');
    expect(first.body, 'ada asked for Batman');
    expect(notice([_r(1, 'Batman', 'waiting')]), isNull);
    expect(notice([_r(4, 'Saga', 'waiting')])!.title, 'New request');
  });

  test('a friend hears when a request is answered, not on the first look', () {
    final seen = <String, String>{};
    notice(List<SeriesRequest> r) =>
        requestNotice(r, seen, username: 'ada', owner: false);

    expect(notice([_r(1, 'Batman', 'waiting'), _r(2, 'Doom', 'added')]), isNull);
    expect(notice([_r(1, 'Batman', 'added')])!.title, 'Request added');
    expect(notice([_r(1, 'Batman', 'added')]), isNull);
  });
}
