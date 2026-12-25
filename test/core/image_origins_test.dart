import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/core/network/image_origins.dart';

void main() {
  tearDown(forgetImageLogins);

  test('a cover shown by link alone gets its own server\'s login, others none', () {
    trustImageOrigin('https://s.example/komga', const {'Authorization': 'k'});
    trustImageOrigin('https://s.example/suwayomi/', const {'Authorization': 's'});
    String? auth(String url) => imageHeadersFor(url, const {})['Authorization'];

    expect(auth('https://s.example/suwayomi/api/v1/manga/1/thumbnail'), 's');
    expect(auth('https://s.example/komga/api/v1/series/1/thumbnail'), 'k');
    expect(auth('https://s.example/komga2/x'), isNull);
    expect(auth('https://s.example.evil.test/komga/x'), isNull);
    expect(auth('https://comicvine.gamespot.com/a.jpg'), isNull);
    forgetImageLogins();
    expect(auth('https://s.example/komga/api'), isNull);
  });
}
