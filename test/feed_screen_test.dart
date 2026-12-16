import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:notube_mobile/models/feed_item.dart';
import 'package:notube_mobile/models/feed_source.dart';
import 'package:notube_mobile/models/saved_article.dart';
import 'package:notube_mobile/screens/feed_screen.dart';
import 'package:notube_mobile/services/auth_service.dart';
import 'package:notube_mobile/services/feed_service.dart';
import 'package:notube_mobile/services/firestore_service.dart';
import 'package:notube_mobile/services/reading_history.dart';
import 'package:notube_mobile/widgets/feed_article_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FeedService extends FeedService {
  _FeedService()
    : super.withClient(
        MockClient(
          (_) async =>
              throw StateError('The widget should use the controlled stream.'),
        ),
      );

  final batches = StreamController<List<FeedItem>>();

  @override
  Future<List<FeedSource>> loadFeedSources() async => [];

  @override
  Stream<List<FeedItem>> fetchFeedsStream(
    List<FeedSource> sources, {
    bool forceRefresh = false,
    bool applyMoodFilter = true,
    bool persist = true,
  }) async* {
    if (forceRefresh) {
      yield [];
      return;
    }
    await loadReadArticles();
    yield* batches.stream;
  }
}

FeedItem _article(
  String title,
  String path, {
  bool isNegative = false,
  DateTime? publishedDate,
}) {
  return FeedItem(
    title: title,
    link: 'https://example.com/$path',
    description: 'Summary for $title',
    publishedDate: publishedDate,
    source: 'Publisher',
    sourceUrl: 'https://example.com/feed',
    category: 'News',
    isNegative: isNegative,
  );
}

class _TestUser extends Fake implements User {
  _TestUser(this.uid);

  @override
  final String uid;
}

class _TestAuth extends Fake implements AuthService {
  _TestAuth([String? uid]) : _currentUser = uid == null ? null : _TestUser(uid);

  final changes = StreamController<User?>.broadcast();
  final User? _currentUser;

  @override
  User? get currentUser => _currentUser;

  @override
  Stream<User?> get user => changes.stream;
}

class _TestFirestore extends Fake implements FirestoreService {
  final savedStream = StreamController<List<SavedArticle>>.broadcast();
  List<SavedArticle> currentSaved = [];
  final List<(String uid, String url, bool read)> readUpdates = [];
  final List<(String uid, String url)> removals = [];

  @override
  Stream<List<SavedArticle>> watchSavedArticles(String userId) =>
      savedStream.stream;

  @override
  Future<List<SavedArticle>> getSavedArticles(String userId) async =>
      currentSaved;

  @override
  Future<void> setSavedArticleRead(String userId, String url, bool read) async {
    readUpdates.add((userId, url, read));
    currentSaved = currentSaved
        .map((item) => item.url == url ? item.copyWith(read: read) : item)
        .toList();
  }

  @override
  Future<void> removeSavedArticle(String userId, String url) async {
    removals.add((userId, url));
    currentSaved = currentSaved.where((item) => item.url != url).toList();
  }
}

SavedArticle _saved(
  String title,
  String url, {
  required DateTime savedAt,
  bool read = false,
}) {
  return SavedArticle(
    url: url,
    title: title,
    description: 'Saved summary for $title',
    source: 'example.com',
    savedAt: savedAt,
    read: read,
  );
}

void main() {
  testWidgets('continue reading shows up to three articles without feed data', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final history = ReadingHistory();
    for (var i = 1; i <= 4; i++) {
      await history.open('https://example.com/read-$i', 'Recent $i');
    }
    await history.pendingWrites;
    final service = _FeedService();
    await tester.pumpWidget(
      MaterialApp(
        home: FeedScreen(
          sourceRevision: 0,
          onSourcesChanged: () {},
          feedService: service,
          readingHistory: ReadingHistory(),
        ),
      ),
    );
    unawaited(service.batches.close());
    await tester.pumpAndSettle();

    expect(find.text('Continue reading'), findsOneWidget);
    expect(find.text('Recent 1'), findsNothing);
    expect(find.text('Recent 2'), findsOneWidget);
    expect(find.text('Recent 3'), findsOneWidget);
    expect(find.text('Recent 4'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Recent 4')).dy,
      lessThan(tester.getTopLeft(find.text('Recent 3')).dy),
    );
  });

  test('recent reads persist checkpoints without changing recency', () async {
    SharedPreferences.setMockInitialValues({});
    final history = ReadingHistory();
    const first = 'https://example.com/first';
    const second = 'https://example.com/second';
    const renderedPage = 'https://example.com/first/redirected';

    await history.open(first, 'First');
    await history.open(second, 'Second');
    history.recordPosition(first, renderedPage, 1900);
    await history.pendingWrites;

    final reloaded = ReadingHistory();
    await reloaded.load();
    expect(reloaded.entries.value.map((item) => item.url), [second, first]);
    final resumed = await reloaded.open(first, 'First');
    expect(resumed.offset, 1900);
    expect(resumed.page, renderedPage);
    expect(reloaded.entries.value.map((item) => item.url), [first, second]);
    await reloaded.pendingWrites;
  });

  testWidgets('all articles grow as sources respond and passed rows compact', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final service = _FeedService();
    final entries = [
      for (var i = 0; i < 30; i++) _article('Headline $i', 'story-$i'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: FeedScreen(
          sourceRevision: 0,
          onSourcesChanged: () {},
          feedService: service,
        ),
      ),
    );
    service.batches.add(entries);
    await tester.pump();
    expect(find.text('All articles'), findsOneWidget);
    expect(find.text('Summary for Headline 0'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    service.batches.add([
      _article('Slow headline', 'slow-story'),
      _article('Negative headline', 'negative-story', isNegative: true),
      ...entries,
      entries.first,
    ]);
    unawaited(service.batches.close());
    await tester.pump();
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('Slow headline'), findsOneWidget);
    expect(find.text('Negative headline'), findsNothing);
    expect(find.text('Headline 0'), findsOneWidget);

    await tester.tap(find.byTooltip('Feed options'));
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.text('Hide negative articles')));
    await tester.pumpAndSettle();
    expect(find.text('Negative headline'), findsOneWidget);

    final timeline = find.byType(CustomScrollView);
    final gesture = await tester.startGesture(tester.getCenter(timeline));
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, -340));
    await tester.pump(const Duration(milliseconds: 200));
    final anchor = find.text('Headline 4');
    final before = tester.getTopLeft(anchor);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(anchor).dy, closeTo(before.dy, 1));
    expect(service.isArticleSkipped(entries.first.link), isTrue);
    expect(service.isArticleRead(entries.first.link), isFalse);

    await tester.drag(timeline, const Offset(0, 270));
    await tester.pumpAndSettle();
    await tester.pumpAndSettle();
    // Multiple passed articles collapse into an accordion until expanded.
    final accordion = find.textContaining('folded articles');
    expect(accordion, findsOneWidget);
    expect(find.text('Headline 0'), findsNothing);

    await tester.tap(accordion);
    await tester.pumpAndSettle();
    final first = find.widgetWithText(FeedArticleCard, 'Headline 0');
    expect(tester.widget<FeedArticleCard>(first).compact, isTrue);
    expect(find.text('Summary for Headline 0'), findsNothing);
  });

  testWidgets(
    'consecutive folded articles collapse into an accordion while single ones stay visible',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'read_articles': [
          'https://example.com/r1',
          'https://example.com/r2',
          'https://example.com/r3',
          'https://example.com/single-read',
        ],
        'skipped_articles': [
          'https://example.com/s1',
          'https://example.com/s2',
        ],
      });
      final service = _FeedService();
      final entries = [
        _article('Read 1', 'r1'),
        _article('Read 2', 'r2'),
        _article('Read 3', 'r3'),
        _article('Unread A', 'u1'),
        _article('Single Read', 'single-read'),
        _article('Unread B', 'u2'),
        _article('Skipped 1', 's1'),
        _article('Skipped 2', 's2'),
        _article('Unread C', 'u3'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            sourceRevision: 0,
            onSourcesChanged: () {},
            feedService: service,
          ),
        ),
      );
      service.batches.add(entries);
      unawaited(service.batches.close());
      await tester.pumpAndSettle();

      // 3 consecutive read articles collapse into a "3 read articles" accordion.
      expect(find.text('3 read articles'), findsOneWidget);
      expect(find.text('Read 1'), findsNothing);
      expect(find.text('Read 2'), findsNothing);
      expect(find.text('Read 3'), findsNothing);

      // Unread articles and a lone folded article stay visible.
      expect(find.text('Unread A'), findsOneWidget);
      expect(find.text('Single Read'), findsOneWidget);
      expect(find.text('Unread B'), findsOneWidget);

      // 2 consecutive skipped articles collapse into a "2 folded articles" accordion.
      expect(find.text('2 folded articles'), findsOneWidget);
      expect(find.text('Skipped 1'), findsNothing);
      expect(find.text('Skipped 2'), findsNothing);

      // Expanding reveals the grouped articles; tapping again collapses them.
      await tester.tap(find.text('3 read articles'));
      await tester.pumpAndSettle();
      expect(find.text('Read 1'), findsOneWidget);
      expect(find.text('Read 2'), findsOneWidget);
      expect(find.text('Read 3'), findsOneWidget);

      await tester.tap(find.text('3 read articles'));
      await tester.pumpAndSettle();
      expect(find.text('Read 1'), findsNothing);
      expect(find.text('Read 2'), findsNothing);
      expect(find.text('Read 3'), findsNothing);
    },
  );

  testWidgets(
    'unfolding an item splits its group and folding merges adjacent runs',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'read_articles': [
          'https://example.com/a1',
          'https://example.com/a2',
          'https://example.com/a3',
        ],
      });
      final service = _FeedService();
      final entries = [
        _article('Article 1', 'a1'),
        _article('Article 2', 'a2'),
        _article('Article 3', 'a3'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            sourceRevision: 0,
            onSourcesChanged: () {},
            feedService: service,
          ),
        ),
      );
      service.batches.add(entries);
      unawaited(service.batches.close());
      await tester.pumpAndSettle();

      // Expand the 3-item accordion and mark the middle article as unread.
      await tester.tap(find.text('3 read articles'));
      await tester.pumpAndSettle();

      final article2Card = find.widgetWithText(FeedArticleCard, 'Article 2');
      await tester.tap(
        find.descendant(
          of: article2Card,
          matching: find.byTooltip('Article options'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark as unread'));
      await tester.pumpAndSettle();

      // Now Article 1 and Article 3 are single folded articles, so no accordion remains.
      expect(find.textContaining('read articles'), findsNothing);
      expect(find.textContaining('folded articles'), findsNothing);
      expect(find.text('Article 1'), findsOneWidget);
      expect(find.text('Article 2'), findsOneWidget);
      expect(find.text('Summary for Article 2'), findsOneWidget);
      expect(find.text('Article 3'), findsOneWidget);

      // Marking Article 2 read again merges all three back into a collapsed accordion.
      await tester.tap(
        find.descendant(
          of: find.widgetWithText(FeedArticleCard, 'Article 2'),
          matching: find.byTooltip('Article options'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mark as read'));
      await tester.pumpAndSettle();

      expect(find.text('3 read articles'), findsOneWidget);
      expect(find.text('Article 1'), findsNothing);
      expect(find.text('Article 2'), findsNothing);
      expect(find.text('Article 3'), findsNothing);
    },
  );

  testWidgets(
    'large late batch waits above the reader without moving the viewport',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final service = _FeedService();
      final entries = [
        for (var i = 0; i < 40; i++) _article('Current $i', 'current-$i'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            sourceRevision: 0,
            onSourcesChanged: () {},
            feedService: service,
          ),
        ),
      );
      service.batches.add(entries);
      await tester.pump();
      final timeline = find.byType(CustomScrollView);
      await tester.drag(timeline, const Offset(0, -700));
      // The loading indicator stays active until the second batch arrives.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final anchor = find.text('Current 12');
      final before = tester.getTopLeft(anchor).dy;
      service.batches.add([
        for (var i = 0; i < 30; i++) _article('New $i', 'new-$i'),
        ...entries,
      ]);
      unawaited(service.batches.close());
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(anchor).dy, closeTo(before, 1));
      expect(find.text('New 0'), findsNothing);
      await tester.tap(find.text('New articles'));
      await tester.pumpAndSettle();
      expect(find.text('New 0'), findsOneWidget);
    },
  );

  group('Saved articles holder', () {
    testWidgets(
      'renders unread saved articles in a separate top holder above Feed and never skips them on scroll',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final service = _FeedService();
        final auth = _TestAuth('user-1');
        final cloud = _TestFirestore();

        final rssEntries = [
          _article(
            'RSS Duplicate',
            'saved-new',
            publishedDate: DateTime.utc(2026, 12, 11, 12),
          ),
          _article(
            'Negative RSS',
            'neg-rss',
            isNegative: true,
            publishedDate: DateTime.utc(2026, 12, 11, 11),
          ),
          for (var i = 0; i < 20; i++)
            _article(
              'RSS Story $i',
              'rss-$i',
              publishedDate: DateTime.utc(2026, 12, 11, 10).subtract(
                Duration(minutes: i),
              ),
            ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: FeedScreen(
              sourceRevision: 0,
              onSourcesChanged: () {},
              feedService: service,
              authService: auth,
              firestoreService: cloud,
            ),
          ),
        );

        cloud.savedStream.add([
          _saved(
            'Saved Newest',
            'https://example.com/saved-new',
            savedAt: DateTime.utc(2026, 12, 10, 10),
          ),
          _saved(
            'Saved Older',
            'https://example.com/saved-old',
            savedAt: DateTime.utc(2026, 12, 8, 10),
          ),
        ]);
        service.batches.add(rssEntries);
        unawaited(service.batches.close());
        await tester.pumpAndSettle();

        expect(find.text('Saved to read'), findsOneWidget);
        expect(find.text('2'), findsOneWidget);
        expect(find.text('Feed'), findsOneWidget);

        // Newest saved is above older saved, and both are above Feed and RSS items.
        final newestTop = tester.getTopLeft(find.text('Saved Newest')).dy;
        final olderTop = tester.getTopLeft(find.text('Saved Older')).dy;
        final feedTop = tester.getTopLeft(find.text('Feed')).dy;
        final rssTop = tester.getTopLeft(find.text('RSS Story 0')).dy;
        expect(newestTop, lessThan(olderTop));
        expect(olderTop, lessThan(feedTop));
        expect(feedTop, lessThan(rssTop));

        // Duplicate RSS item is suppressed while unread in the top holder, and negative RSS is filtered.
        expect(find.text('RSS Duplicate'), findsNothing);
        expect(find.text('Negative RSS'), findsNothing);

        // Scroll past the top holder into the RSS feed; saved articles must not be skipped.
        final timeline = find.byType(CustomScrollView);
        await tester.drag(timeline, const Offset(0, -500));
        await tester.pumpAndSettle();
        await tester.drag(timeline, const Offset(0, 500));
        await tester.pumpAndSettle();

        expect(service.isArticleSkipped('https://example.com/saved-new'), isFalse);
        expect(service.isArticleSkipped('https://example.com/saved-old'), isFalse);
        expect(find.text('Saved to read'), findsOneWidget);
        expect(find.text('Saved Newest'), findsOneWidget);
        expect(find.text('Saved Older'), findsOneWidget);
      },
    );

    testWidgets(
      'marking saved article read collapses it into Feed underneath, unread restores it, and remove deletes it',
      (tester) async {
        SharedPreferences.setMockInitialValues({
          'read_articles': ['https://example.com/rss-read-1'],
        });
        final service = _FeedService();
        final auth = _TestAuth('user-1');
        final cloud = _TestFirestore();

        final rssEntries = [
          _article(
            'RSS Read 1',
            'rss-read-1',
            publishedDate: DateTime.utc(2026, 12, 11, 10),
          ),
          _article(
            'RSS Unread 2',
            'rss-unread-2',
            publishedDate: DateTime.utc(2026, 12, 9, 10),
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: FeedScreen(
              sourceRevision: 0,
              onSourcesChanged: () {},
              feedService: service,
              authService: auth,
              firestoreService: cloud,
            ),
          ),
        );

        cloud.savedStream.add([
          _saved(
            'Saved One',
            'https://example.com/saved-1',
            savedAt: DateTime.utc(2026, 12, 10, 10),
          ),
        ]);
        service.batches.add(rssEntries);
        unawaited(service.batches.close());
        await tester.pumpAndSettle();

        // Mark Saved One as read via its menu.
        final savedCard = find.widgetWithText(FeedArticleCard, 'Saved One');
        await tester.tap(
          find.descendant(
            of: savedCard,
            matching: find.byTooltip('Article options'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mark as read'));
        await tester.pumpAndSettle();

        expect(cloud.readUpdates, [('user-1', 'https://example.com/saved-1', true)]);
        // Top holder disappears once no unread saved articles remain; Saved One mixes & collapses with RSS Read 1.
        expect(find.text('Saved to read'), findsNothing);
        expect(find.text('2 read articles'), findsOneWidget);
        expect(find.text('Saved One'), findsNothing);

        // Expand the read accordion and mark Saved One as unread -> moves back to top holder.
        await tester.tap(find.text('2 read articles'));
        await tester.pumpAndSettle();
        expect(find.text('Saved One'), findsOneWidget);

        await tester.tap(
          find.descendant(
            of: find.widgetWithText(FeedArticleCard, 'Saved One'),
            matching: find.byTooltip('Article options'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Mark as unread'));
        await tester.pumpAndSettle();

        expect(cloud.readUpdates.last, ('user-1', 'https://example.com/saved-1', false));
        expect(find.text('Saved to read'), findsOneWidget);
        expect(find.text('Saved One'), findsOneWidget);
        expect(find.text('2 read articles'), findsNothing);

        // Remove Saved One from the saved holder.
        await tester.tap(
          find.descendant(
            of: find.widgetWithText(FeedArticleCard, 'Saved One'),
            matching: find.byTooltip('Article options'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove'));
        await tester.pumpAndSettle();

        expect(cloud.removals, [('user-1', 'https://example.com/saved-1')]);
        expect(find.text('Saved to read'), findsNothing);
        expect(find.text('Saved One'), findsNothing);
      },
    );
  });
}
