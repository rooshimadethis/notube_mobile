import 'package:cloud_firestore/cloud_firestore.dart';

import 'feed_item.dart';

class SavedArticle {
  const SavedArticle({
    required this.url,
    required this.title,
    required this.description,
    required this.source,
    required this.savedAt,
    this.imageUrl,
    this.read = false,
  });

  static const sourceMarker = 'notube:saved';

  static bool isSavedItem(FeedItem item) => item.sourceUrl == sourceMarker;

  final String url;
  final String title;
  final String description;
  final String source;
  final String? imageUrl;
  final DateTime savedAt;
  final bool read;

  SavedArticle copyWith({
    String? url,
    String? title,
    String? description,
    String? source,
    String? imageUrl,
    DateTime? savedAt,
    bool? read,
  }) {
    return SavedArticle(
      url: url ?? this.url,
      title: title ?? this.title,
      description: description ?? this.description,
      source: source ?? this.source,
      imageUrl: imageUrl ?? this.imageUrl,
      savedAt: savedAt ?? this.savedAt,
      read: read ?? this.read,
    );
  }

  static SavedArticle? tryFromMap(dynamic raw) {
    if (raw is! Map) return null;
    final rawUrl = raw['url'];
    if (rawUrl is! String) return null;
    final url = rawUrl.trim();
    if (url.isEmpty) return null;

    final rawTitle = raw['title'];
    final title = rawTitle is String && rawTitle.trim().isNotEmpty
        ? rawTitle.trim()
        : url;

    final rawDescription = raw['description'];
    final description = rawDescription is String ? rawDescription.trim() : '';

    final rawSource = raw['source'];
    final fallbackHost = Uri.tryParse(
      url,
    )?.host.replaceFirst(RegExp(r'^www\.'), '');
    final source = rawSource is String && rawSource.trim().isNotEmpty
        ? rawSource.trim()
        : (fallbackHost != null && fallbackHost.isNotEmpty
              ? fallbackHost
              : 'Saved');

    final rawImage = raw['imageUrl'];
    final imageUrl = rawImage is String && rawImage.trim().isNotEmpty
        ? rawImage.trim()
        : null;

    final savedAt = _parseSavedAt(raw['savedAt']);
    final read = raw['read'] == true;

    return SavedArticle(
      url: url,
      title: title,
      description: description,
      source: source,
      imageUrl: imageUrl,
      savedAt: savedAt,
      read: read,
    );
  }

  static DateTime _parseSavedAt(dynamic value) {
    if (value is Timestamp) return value.toDate().toUtc();
    if (value is DateTime) return value.toUtc();
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed.toUtc();
    }
    return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }

  Map<String, dynamic> toMap() {
    return {
      'url': url,
      'title': title,
      'description': description,
      'source': source,
      'imageUrl': imageUrl,
      'savedAt': savedAt.toUtc().toIso8601String(),
      'read': read,
    };
  }

  FeedItem toFeedItem() {
    return FeedItem(
      title: title.isNotEmpty ? title : url,
      link: url,
      description: description,
      publishedDate: savedAt,
      source: source,
      sourceUrl: sourceMarker,
      category: 'Saved',
      imageUrl: imageUrl,
      isNegative: false,
    );
  }
}
