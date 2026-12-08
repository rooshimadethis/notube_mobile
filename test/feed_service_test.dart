import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:notube_mobile/models/feed_source.dart';
import 'package:notube_mobile/services/feed_discovery.dart';
import 'package:notube_mobile/services/feed_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const source = FeedSource(
  title: 'Journal',
  url: 'https://example.com/feed',
  category: 'Science',
);

String rss([String items = '']) => '<rss><channel>$items</channel></rss>';

const article = '''
<item><title>Today in science</title><link>/today</link>
  <enclosure type="image/png" url="cover.png"/>
</item>
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'all failed sources report an error; no followed sources is empty',
    () async {
      final service = FeedService.withClient(
        MockClient((_) async => http.Response('', 503)),
      );
      await expectLater(service.fetchFeeds([source]), throwsStateError);
      expect(await service.fetchFeeds([]), isEmpty);
    },
  );

  test('an unavailable source does not block another source', () async {
    final service = FeedService.withClient(
      MockClient((request) async {
        return request.url.path == '/feed'
            ? http.Response(rss(article), 200)
            : http.Response('', 503);
      }),
    );
    final items = await service.fetchFeeds([
      source,
      const FeedSource(
        title: 'Unavailable',
        url: 'https://example.com/unavailable',
        category: 'Science',
      ),
    ]);
    expect(items.single.title, 'Today in science');
  });

  test(
    'emits a fast publisher while another request is still pending',
    () async {
      final slow = Completer<http.Response>();
      final service = FeedService.withClient(
        MockClient(
          (request) async => request.url.path == '/feed'
              ? http.Response(rss(article), 200)
              : slow.future,
        ),
      );
      final batches = StreamIterator(
        service.fetchFeedsStream([
          source,
          const FeedSource(
            title: 'Slow',
            url: 'https://example.com/slow',
            category: 'Science',
          ),
        ]),
      );
      expect(await batches.moveNext(), isTrue);
      expect(batches.current, isEmpty);
      expect(await batches.moveNext(), isTrue);
      expect(batches.current.single.title, 'Today in science');
      expect(slow.isCompleted, isFalse);
      slow.complete(
        http.Response(
          rss('<item><title>A second paper</title><link>/paper</link></item>'),
          200,
        ),
      );
      expect(await batches.moveNext(), isTrue);
      expect(batches.current, hasLength(2));
      expect(await batches.moveNext(), isFalse);
    },
  );

  test(
    'cold start shows disk articles before revalidation and retains validators',
    () async {
      final initial = FeedService.withClient(
        MockClient(
          (_) async =>
              http.Response(rss(article), 200, headers: {'etag': '"v1"'}),
        ),
      );
      expect(await initial.fetchFeeds([source]), hasLength(1));

      final response = Completer<http.Response>();
      final restarted = FeedService.withClient(
        MockClient((request) async {
          expect(request.headers['if-none-match'], '"v1"');
          return response.future;
        }),
      );
      final batches = StreamIterator(
        restarted.fetchFeedsStream([source], forceRefresh: true),
      );
      expect(await batches.moveNext(), isTrue);
      expect(batches.current.single.link, 'https://example.com/today');
      response.complete(http.Response('', 503));
      expect(await batches.moveNext(), isFalse);
    },
  );

  test(
    'mood filtering reuses cached scores and persists the selection',
    () async {
      final negative =
          '<item><title>Horrible and terrible disaster</title>'
          '<link>/negative</link></item>';
      final service = FeedService.withClient(
        MockClient((_) async => http.Response(rss(article + negative), 200)),
      );
      expect(await service.fetchFeeds([source]), hasLength(1));
      await service.setHideNegative(false);

      final restarted = FeedService.withClient(
        MockClient((_) async {
          fail('A fresh disk entry must not require a network request.');
        }),
      );
      final items = await restarted.fetchFeeds([source]);
      expect(items, hasLength(2));
      expect(
        items.where((item) => item.isNegative).single.link,
        'https://example.com/negative',
      );
    },
  );

  test(
    'scrolling past persists separately from read and can be cleared',
    () async {
      const link = 'https://example.com/today';
      final client = MockClient((_) async => http.Response('', 503));
      final service = FeedService.withClient(client);
      await service.markArticlesAsSkipped([link]);
      final restarted = FeedService.withClient(client);
      await restarted.loadReadArticles();
      expect(restarted.isArticleSkipped(link), isTrue);
      expect(restarted.isArticleRead(link), isFalse);
      await restarted.markArticleAsUnread(link);
      final reopened = FeedService.withClient(client);
      await reopened.loadReadArticles();
      expect(reopened.isArticleSkipped(link), isFalse);
    },
  );

  test(
    'refresh keeps cache on failure and clears it on a valid empty feed',
    () async {
      var attempt = 0;
      final service = FeedService.withClient(
        MockClient((request) async {
          if (attempt > 0) expect(request.headers['if-none-match'], '"v1"');
          return switch (attempt++) {
            0 => http.Response(rss(article), 200, headers: {'etag': '"v1"'}),
            1 => http.Response('', 304),
            2 => http.Response('<html>Maintenance</html>', 200),
            3 => http.Response('', 503),
            4 => http.Response(rss(), 200, headers: {'etag': '"v2"'}),
            _ => throw StateError('Unexpected network request'),
          };
        }),
      );

      expect(
        (await service.fetchFeeds([source])).single.link,
        'https://example.com/today',
      );
      for (var i = 0; i < 3; i++) {
        expect(
          await service.fetchFeeds([source], forceRefresh: true),
          hasLength(1),
        );
      }
      expect(await service.fetchFeeds([source], forceRefresh: true), isEmpty);
      expect(await service.fetchFeeds([source]), isEmpty);
      expect(attempt, 5);
    },
  );

  test('overlapping refreshes share one request for the same feed', () async {
    final started = Completer<void>();
    final response = Completer<http.Response>();
    var requests = 0;
    final service = FeedService.withClient(
      MockClient((_) {
        if (++requests == 1) started.complete();
        return response.future;
      }),
    );
    final first = service.fetchFeeds([source]);
    await started.future;
    final second = service.fetchFeedsStream([source], forceRefresh: true);
    final both = second.toList();
    await Future<void>.delayed(Duration.zero);
    response.complete(http.Response(rss(article), 200));
    expect(await first, hasLength(1));
    expect((await both).last, hasLength(1));
    expect(requests, 1);
  });

  test(
    'prefixed Atom resolves links and images against the redirect target',
    () async {
      final service = FeedService.withClient(
        MockClient((request) async {
          if (request.url.path == '/feed') {
            return http.Response(
              '',
              302,
              headers: {'location': '/journal/feed.xml'},
            );
          }
          return http.Response('''
        <a:feed xmlns:a="http://www.w3.org/2005/Atom">
          <a:title>Science Journal</a:title>
          <a:entry>
            <a:title>Plants and light</a:title>
            <a:link href="posts/plants"/>
            <a:link rel="enclosure" type="image/png" href="plants.png"/>
          </a:entry>
        </a:feed>
      ''', 200);
        }),
      );
      final item = (await service.fetchFeeds([source])).single;
      expect(item.sourceUrl, source.url);
      expect(item.source, 'Science Journal');
      expect(item.link, 'https://example.com/journal/posts/plants');
      expect(item.imageUrl, 'https://example.com/journal/plants.png');
    },
  );

  test(
    'reads RSS 1.0 with arbitrary prefixes and items outside the channel',
    () async {
      final client = MockClient(
        (_) async => http.Response('''
      <r:RDF xmlns:r="http://www.w3.org/1999/02/22-rdf-syntax-ns#"
          xmlns:news="http://purl.org/rss/1.0/">
        <news:channel><news:title>RDF Journal</news:title></news:channel>
        <news:item><news:title>Plants and light</news:title>
          <news:link>/plants</news:link></news:item>
      </r:RDF>
    ''', 200),
      );
      final discovery = FeedDiscovery(client);
      final found = await discovery.checkDirectoryFeed(
        Uri.parse(source.url),
        allowUrl: (_) => true,
      );
      expect(found?.title, 'RDF Journal');
      final items = await FeedService.withClient(client).fetchFeeds([found!]);
      expect(items.single.link, 'https://example.com/plants');
    },
  );

  test('RSS numeric offsets determine position in the timeline', () async {
    final service = FeedService.withClient(
      MockClient(
        (_) async => http.Response(
          rss(
            '<item><title>Earlier</title><link>/earlier</link>'
            '<pubDate>Tue, 08 Dec 2026 14:00:00 GMT</pubDate></item>'
            '<item><title>Later</title><link>/later</link>'
            '<pubDate>Tue, 08 Dec 2026 10:00:00 -0500</pubDate></item>'
            '<item><title>Unknown date</title><link>/unknown</link>'
            '<pubDate>invalid</pubDate></item>',
          ),
          200,
        ),
      ),
    );
    final items = await service.fetchFeeds([source]);
    expect(items.map((item) => item.title), [
      'Later',
      'Earlier',
      'Unknown date',
    ]);
    expect(items.first.publishedDate, DateTime.utc(2026, 12, 8, 15));
  });

  test(
    'large publisher leaves a restart snapshot without stale validators',
    () async {
      final response = rss(
        [
          '<item><title>${'x' * 33000}</title><link>/huge</link>'
              '<pubDate>Tue, 08 Dec 2026 14:00:00 GMT</pubDate></item>',
          for (var i = 0; i < 150; i++)
            '<item><title>Science journal $i</title><link>/large-$i</link>'
                '<description>${'Scientific updates. ' * 60}</description></item>',
        ].join(),
      );
      final initial = FeedService.withClient(
        MockClient(
          (_) async =>
              http.Response(response, 200, headers: {'etag': '"complete"'}),
        ),
      );
      expect(await initial.fetchFeeds([source]), hasLength(151));

      final checked = Completer<void>();
      final restarted = FeedService.withClient(
        MockClient((request) async {
          expect(request.headers, isNot(contains('if-none-match')));
          checked.complete();
          return http.Response(response, 200);
        }),
      );
      final batches = StreamIterator(restarted.fetchFeedsStream([source]));
      expect(await batches.moveNext(), isTrue);
      expect(batches.current.length, inInclusiveRange(1, 150));
      await checked.future;
      expect(await batches.moveNext(), isTrue);
      expect(batches.current, hasLength(151));
      expect(await batches.moveNext(), isFalse);
    },
  );

  test('oversized responses are discarded', () async {
    final client = MockClient((_) async => http.Response('0123456789', 200));
    final result = await readFeedPage(
      client,
      Uri.parse(source.url),
      maxBytes: 9,
    );
    expect(result, isNull);
  });
}
