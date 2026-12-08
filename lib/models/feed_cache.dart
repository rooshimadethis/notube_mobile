import 'feed_item.dart';

class FeedCacheEntry {
  final List<FeedItem> items;
  final DateTime timestamp; // When we last successfully checked (200 or 304)
  final String? etag;
  final String? lastModified;
  final bool complete;

  FeedCacheEntry({
    required this.items,
    required this.timestamp,
    this.etag,
    this.lastModified,
    this.complete = true,
  });

  factory FeedCacheEntry.fromJson(Map<String, dynamic> json, String sourceUrl) {
    return FeedCacheEntry(
      timestamp: DateTime.fromMillisecondsSinceEpoch(json['checkedAt'] as int),
      complete: json['complete'] as bool? ?? true,
      etag: json['etag'] as String?,
      lastModified: json['lastModified'] as String?,
      items: [
        for (final item in json['items'] as List<dynamic>)
          FeedItem(
            title: item['title'] as String,
            link: item['link'] as String,
            description: item['description'] as String,
            publishedDate: DateTime.tryParse(item['date'] as String? ?? ''),
            source: item['source'] as String,
            sourceUrl: sourceUrl,
            category: item['category'] as String,
            imageUrl: item['image'] as String?,
            sourceIconUrl: item['sourceIcon'] as String?,
            isNegative: item['negative'] as bool,
          ),
      ],
    );
  }

  Map<String, Object?> toJson(
    String sourceUrl,
    List<FeedItem> cachedItems, {
    required bool complete,
  }) => {
    'url': sourceUrl,
    'checkedAt': timestamp.millisecondsSinceEpoch,
    'complete': complete,
    'etag': complete ? etag : null,
    'lastModified': complete ? lastModified : null,
    'items': [
      for (final item in cachedItems)
        {
          'title': item.title,
          'link': item.link,
          'description': String.fromCharCodes(item.description.runes.take(300)),
          'date': item.publishedDate?.toIso8601String(),
          'source': item.source,
          'category': item.category,
          'image': item.imageUrl,
          'sourceIcon': item.sourceIconUrl,
          'negative': item.isNegative,
        },
    ],
  };
}

enum FetchStatus { success, notModified, error }

class FetchResult {
  final FetchStatus status;
  final List<FeedItem> items;
  final String? etag;
  final String? lastModified;

  FetchResult.success({required this.items, this.etag, this.lastModified})
    : status = FetchStatus.success;

  FetchResult.notModified()
    : status = FetchStatus.notModified,
      items = [],
      etag = null,
      lastModified = null;

  FetchResult.error()
    : status = FetchStatus.error,
      items = [],
      etag = null,
      lastModified = null;
}
