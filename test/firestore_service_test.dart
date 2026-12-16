import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:notube_mobile/models/saved_article.dart';
import 'package:notube_mobile/services/firestore_service.dart';
import 'package:notube_shared/alternative.pb.dart';

void main() {
  group('FirestoreService Merge Logic', () {
    final service = FirestoreService();

    test('Cloud item should persist if local is empty', () {
      final cloud = [Alternative()..url = 'http://cloud.com'..title = 'Cloud'];
      final local = <Alternative>[];

      final result = service.mergeAlternatives(local, cloud);

      expect(result.length, 1);
      expect(result.first.title, 'Cloud');
    });

    test('Local item should persist if cloud is empty', () {
      final cloud = <Alternative>[];
      final local = [Alternative()..url = 'http://local.com'..title = 'Local'];

      final result = service.mergeAlternatives(local, cloud);

      expect(result.length, 1);
      expect(result.first.title, 'Local');
    });

    test('Cloud item should overwrite local item if URLs match', () {
      final cloud = [Alternative()..url = 'http://same.com'..title = 'Cloud Version'];
      final local = [Alternative()..url = 'http://same.com'..title = 'Local Version'];

      final result = service.mergeAlternatives(local, cloud);

      expect(result.length, 1);
      expect(result.first.title, 'Cloud Version'); // This confirms the fix
    });

    test('Should merge unique items from both', () {
      final cloud = [Alternative()..url = 'http://cloud.com'..title = 'Cloud'];
      final local = [Alternative()..url = 'http://local.com'..title = 'Local'];

      final result = service.mergeAlternatives(local, cloud);

      expect(result.length, 2);
      expect(result.any((a) => a.title == 'Cloud'), isTrue);
      expect(result.any((a) => a.title == 'Local'), isTrue);
    });
  });

  group('SavedArticle & FirestoreService.parseSavedArticles', () {
    test('tryFromMap parses ISO dates, Timestamps, and falls back for missing fields', () {
      final ts = Timestamp.fromDate(DateTime.utc(2026, 12, 11, 10, 30));
      final fromTs = SavedArticle.tryFromMap({
        'url': 'https://www.example.com/post-1',
        'title': '',
        'savedAt': ts,
        'read': true,
      });

      expect(fromTs, isNotNull);
      expect(fromTs!.title, 'https://www.example.com/post-1');
      expect(fromTs.source, 'example.com');
      expect(fromTs.savedAt, DateTime.utc(2026, 12, 11, 10, 30));
      expect(fromTs.read, isTrue);
      expect(fromTs.toFeedItem().sourceUrl, SavedArticle.sourceMarker);
      expect(fromTs.toMap()['savedAt'], '2026-12-11T10:30:00.000Z');

      expect(SavedArticle.tryFromMap(null), isNull);
      expect(SavedArticle.tryFromMap({'url': '   '}), isNull);
    });

    test('parseSavedArticles deduplicates by URL and sorts newest savedAt first', () {
      final parsed = FirestoreService.parseSavedArticles([
        {
          'url': 'https://example.com/older',
          'title': 'Older',
          'savedAt': '2026-12-10T08:00:00.000Z',
        },
        {
          'url': 'https://example.com/newer',
          'title': 'Newer First',
          'savedAt': '2026-12-11T09:00:00.000Z',
        },
        {
          'url': 'https://example.com/newer',
          'title': 'Duplicate Ignored',
          'savedAt': '2026-12-12T09:00:00.000Z',
        },
        {'title': 'Missing URL'},
      ]);

      expect(parsed.map((e) => e.title).toList(), ['Newer First', 'Older']);
    });
  });
}
