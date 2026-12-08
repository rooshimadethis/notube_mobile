import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:notube_mobile/models/feed_item.dart';
import 'package:notube_mobile/models/feed_source.dart';
import 'package:notube_mobile/screens/feed_screen.dart';
import 'package:notube_mobile/services/feed_service.dart';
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

FeedItem _article(String title, String path, {bool isNegative = false}) {
  return FeedItem(
    title: title,
    link: 'https://example.com/$path',
    description: 'Summary for $title',
    source: 'Publisher',
    sourceUrl: 'https://example.com/feed',
    category: 'News',
    isNegative: isNegative,
  );
}

void main() {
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
    final first = find.widgetWithText(FeedArticleCard, 'Headline 0');
    expect(tester.widget<FeedArticleCard>(first).compact, isTrue);
    expect(find.text('Summary for Headline 0'), findsNothing);
  });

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
}
