import 'package:flutter_test/flutter_test.dart';
import 'package:shaddai_reader/backends/suwayomi/suwayomi_backend.dart';
import 'package:shaddai_reader/core/backend/models.dart';

void main() {
  final nodes = [
    {'title': 'beta', 'inLibraryAt': '10', 'latestReadChapter': {'lastReadAt': '0'}},
    {'title': 'Alpha', 'inLibraryAt': '30', 'latestReadChapter': null},
    {'title': 'gamma', 'inLibraryAt': '20', 'latestReadChapter': {'lastReadAt': '500'},
        'latestUploadedChapter': {'uploadDate': '9'}},
  ];
  List<String> order(SeriesSort s) =>
      [for (final n in sortLibraryNodes(nodes, s)) n['title'] as String];

  test('last read first, never-read titles after, A-Z', () {
    expect(order(SeriesSort.lastRead), ['gamma', 'Alpha', 'beta']);
  });
  test('date added newest first', () {
    expect(order(SeriesSort.dateAdded), ['Alpha', 'gamma', 'beta']);
  });
  test('title ignores case', () {
    expect(order(SeriesSort.title), ['Alpha', 'beta', 'gamma']);
  });
  test('latest chapter, missing dates last', () {
    expect(order(SeriesSort.dateUpdated), ['gamma', 'Alpha', 'beta']);
  });
}
