import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef RecentRead = ({String url, String title, String? page, int offset});

class ReadingHistory {
  static final instance = ReadingHistory();
  static const _key = 'recent_reads_v1';
  static const _limit = 3;

  final _entries = ValueNotifier<List<RecentRead>>(const []);
  ValueListenable<List<RecentRead>> get entries => _entries;
  Future<void>? _load;
  Future<void> _writes = Future.value();
  SharedPreferences? _prefs;

  Future<void> load() => _load ??= _loadEntries();

  Future<void> _loadEntries() async {
    try {
      final prefs = _prefs = await SharedPreferences.getInstance();
      final entries = <RecentRead>[];
      for (final raw in prefs.getStringList(_key) ?? const <String>[]) {
        final entry = _decode(raw);
        if (entry == null || entries.any((item) => item.url == entry.url)) {
          continue;
        }
        entries.add(entry);
        if (entries.length == _limit) break;
      }
      _entries.value = List.unmodifiable(entries);
    } catch (_) {
      // A local storage failure should not prevent opening articles.
    }
  }

  RecentRead? _decode(String raw) {
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final url = data['url'] as String;
      final uri = Uri.tryParse(url);
      final offset = data['offset'] as int;
      if (uri == null ||
          !const {'http', 'https'}.contains(uri.scheme) ||
          uri.host.isEmpty ||
          offset < 0) {
        return null;
      }
      return (
        url: url,
        title: data['title'] as String,
        page: data['page'] as String?,
        offset: offset,
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<RecentRead> open(String url, String title) async {
    await load();
    final previous = _entries.value
        .where((item) => item.url == url)
        .firstOrNull;
    final entry = (
      url: url,
      title: title,
      page: previous?.page,
      offset: previous?.offset ?? 0,
    );
    final others = _entries.value.where((item) => item.url != url);
    _entries.value = List.unmodifiable([entry, ...others.take(_limit - 1)]);
    _save();
    return entry;
  }

  void recordPosition(String url, String page, int offset) {
    final entries = _entries.value;
    final index = entries.indexWhere((item) => item.url == url);
    if (index < 0) return;
    final entry = entries[index];
    if (entry.page == page && entry.offset == offset) return;
    // A late scroll checkpoint cannot change open order or revive an evicted item.
    final updated = entries.toList();
    updated[index] = (url: url, title: entry.title, page: page, offset: offset);
    _entries.value = List.unmodifiable(updated);
    _save();
  }

  void _save() {
    final prefs = _prefs;
    if (prefs == null) return;
    final snapshot = [
      for (final item in _entries.value)
        jsonEncode({
          'url': item.url,
          'title': item.title,
          'page': item.page,
          'offset': item.offset,
        }),
    ];
    // Serialize snapshots so an older position cannot finish writing last.
    _writes = _writes.then((_) async {
      try {
        await prefs.setStringList(_key, snapshot);
      } catch (_) {
        // Keep the session usable even if a checkpoint cannot be written.
      }
    });
  }

  @visibleForTesting
  Future<void> get pendingWrites => _writes;
}
