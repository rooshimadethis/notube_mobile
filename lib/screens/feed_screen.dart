import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';
import '../models/feed_item.dart';
import '../models/saved_article.dart';
import '../services/auth_service.dart';
import '../services/feed_service.dart';
import '../services/firestore_service.dart';
import '../services/reading_history.dart';
import '../widgets/feed_article_card.dart';
import 'feed_source_screen.dart';
import 'settings_screen.dart';
import 'webview_screen.dart';

class FeedScreen extends StatefulWidget {
  const FeedScreen({
    super.key,
    required this.sourceRevision,
    required this.onSourcesChanged,
    this.feedService,
    this.authService,
    this.firestoreService,
    this.readingHistory,
  });

  final int sourceRevision;
  final VoidCallback onSourcesChanged;
  final FeedService? feedService;
  final AuthService? authService;
  final FirestoreService? firestoreService;
  final ReadingHistory? readingHistory;

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

enum _ArticleAction { hide, toggleRead, expand, remove }

enum _FeedAction { moodFilter, settings }

sealed class _TimelineRow {
  const _TimelineRow(this.key);

  final String key;
}

final class _ArticleRow extends _TimelineRow {
  _ArticleRow(this.item, {this.inGroup = false})
    : super('article:${item.link}');

  final FeedItem item;
  final bool inGroup;
}

final class _FoldedGroupRow extends _TimelineRow {
  _FoldedGroupRow({required this.items, required this.expanded})
    : super('group:${items.first.link}');

  final List<FeedItem> items;
  final bool expanded;
}

class _FeedScreenState extends State<FeedScreen> {
  static const _savedCachePrefix = 'saved_articles_cache_v1:';

  late final _feedService = widget.feedService ?? FeedService();
  late final AuthService? _authService;
  late final FirestoreService? _firestoreService;
  late final _readingHistory = widget.readingHistory ?? ReadingHistory.instance;
  final _scrollController = ScrollController();
  final _sliverKey = GlobalKey();
  final _passed = <String>{};
  final _newerLinks = <String>{};
  // Tracks which folded runs are currently expanded by member links so the
  // open state survives prepends or splitting a run when one item is unread.
  final _expandedFoldedLinks = <String>{};
  StreamSubscription<User?>? _authSubscription;
  StreamSubscription<List<SavedArticle>>? _savedSubscription;
  String? _currentUserId;
  int _savedLoadToken = 0;
  List<SavedArticle> _savedArticles = [];
  Map<String, SavedArticle> _savedByUrl = {};
  List<SavedArticle> _unreadSavedArticles = [];
  List<FeedItem> _articles = [];
  List<FeedItem> _visibleArticles = [];
  List<_TimelineRow> _rows = const [];
  List<_TimelineRow> _renderedRows = const [];
  Map<String, int> _rowIndexes = {};
  List<FeedItem>? _pendingArticles;
  bool _loading = true;
  bool _failed = false;
  bool _scrolling = false;
  bool _restoringOffset = false;
  int? _firstVisibleIndex;
  int _scrollId = 0;
  int _refreshId = 0;

  T? _maybeRead<T>() {
    try {
      return Provider.of<T>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    _authService = widget.authService ?? _maybeRead<AuthService>();
    _firestoreService = widget.firestoreService ?? _maybeRead<FirestoreService>();
    if (_authService != null) {
      _onAuthChanged(_authService.currentUser);
      _authSubscription = _authService.user.listen(_onAuthChanged);
    }
    _load();
    unawaited(_readingHistory.load());
  }

  @override
  void didUpdateWidget(covariant FeedScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sourceRevision != oldWidget.sourceRevision) _load();
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _savedSubscription?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _onAuthChanged(User? user) {
    final uid = user?.uid;
    if (uid == _currentUserId && (uid == null || _savedSubscription != null)) {
      return;
    }
    _currentUserId = uid;
    final token = ++_savedLoadToken;
    _savedSubscription?.cancel();
    _savedSubscription = null;

    if (uid == null) {
      if (_savedArticles.isNotEmpty) {
        _applySavedArticles(const []);
      }
      return;
    }

    _loadSavedArticlesForUser(uid, token);
  }

  Future<void> _loadSavedArticlesForUser(String uid, int token) async {
    var streamDelivered = false;

    if (_firestoreService != null) {
      _savedSubscription = _firestoreService.watchSavedArticles(uid).listen(
        (items) {
          if (!mounted || token != _savedLoadToken) return;
          streamDelivered = true;
          _applySavedArticles(items);
          _cacheSavedArticles(uid, items);
        },
        onError: (_) {
          // Keep cached saved articles if snapshot listener errors offline.
        },
      );
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      if (!mounted || token != _savedLoadToken || streamDelivered) return;
      final raw = prefs.getString('$_savedCachePrefix$uid');
      if (raw != null) {
        final decoded = jsonDecode(raw);
        final cached = FirestoreService.parseSavedArticles(decoded);
        if (cached.isNotEmpty && !streamDelivered) {
          _applySavedArticles(cached);
        }
      }
    } catch (_) {
      // Ignore cache read/decode errors.
    }
  }

  Future<void> _cacheSavedArticles(String uid, List<SavedArticle> items) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        '$_savedCachePrefix$uid',
        jsonEncode(items.map((item) => item.toMap()).toList()),
      );
    } catch (_) {
      // Ignore cache write errors.
    }
  }

  void _applySavedArticles(List<SavedArticle> items) {
    _savedArticles = List<SavedArticle>.from(items);
    _savedByUrl = {for (final item in _savedArticles) item.url: item};
    _unreadSavedArticles =
        _savedArticles.where((item) => !item.read).toList(growable: false);
    if (mounted) {
      _updateTimeline(_articles, stageNewer: false);
    }
  }

  Future<void> _load({bool refresh = false}) async {
    final refreshId = ++_refreshId;
    setState(() {
      _loading = true;
      _failed = false;
      _pendingArticles = null;
    });
    if (refresh && _currentUserId != null && _firestoreService != null) {
      final uid = _currentUserId!;
      unawaited(
        _firestoreService.getSavedArticles(uid).then((items) {
          if (!mounted || uid != _currentUserId) return;
          _applySavedArticles(items);
          _cacheSavedArticles(uid, items);
        }, onError: (_) {}),
      );
    }
    try {
      final sources = await _feedService.loadFeedSources();
      final preferences = await _feedService.getFeedPreferences();
      if (!mounted || refreshId != _refreshId) return;
      final followed = sources.where(
        (source) => _feedService.isFeedEnabled(source, preferences),
      );
      await for (final articles in _feedService.fetchFeedsStream(
        followed.toList(),
        forceRefresh: refresh,
        applyMoodFilter: false,
      )) {
        // An older refresh may still finish after the user changes sources.
        if (!mounted || refreshId != _refreshId) return;
        if (_scrolling && _visibleArticles.isNotEmpty) {
          _pendingArticles = articles;
        } else {
          _pendingArticles = null;
          _updateTimeline(articles, stageNewer: true);
        }
      }
    } catch (_) {
      if (!mounted || refreshId != _refreshId) return;
      setState(() => _failed = true);
      if (_visibleArticles.isNotEmpty) _notify('Couldn’t refresh articles.');
    } finally {
      if (mounted && refreshId == _refreshId) {
        setState(() => _loading = false);
      }
    }
  }

  void _setArticles(List<FeedItem> articles) {
    _articles = articles;
    _newerLinks.retainAll(articles.map((item) => item.link));
    final unreadSavedUrls = _unreadSavedArticles.map((s) => s.url).toSet();
    final rssUrls = <String>{for (final item in articles) item.link};
    final readSavedItems = <FeedItem>[
      for (final saved in _savedArticles)
        if (saved.read && !rssUrls.contains(saved.url)) saved.toFeedItem(),
    ];
    final combined = <FeedItem>[
      for (final item in articles)
        if (!unreadSavedUrls.contains(item.link)) item,
    ];
    if (readSavedItems.isNotEmpty) {
      readSavedItems.sort((a, b) {
        final byDate = switch ((a.publishedDate, b.publishedDate)) {
          (final DateTime first, final DateTime second) => second.compareTo(
            first,
          ),
          (null, final DateTime _) => 1,
          (final DateTime _, null) => -1,
          _ => 0,
        };
        return byDate != 0 ? byDate : a.link.compareTo(b.link);
      });
      for (final savedItem in readSavedItems) {
        final savedDate = savedItem.publishedDate;
        var insertAt = combined.length;
        if (savedDate != null) {
          for (var i = 0; i < combined.length; i++) {
            final itemDate = combined[i].publishedDate;
            if (itemDate == null || itemDate.isBefore(savedDate)) {
              insertAt = i;
              break;
            }
          }
        }
        combined.insert(insertAt, savedItem);
      }
    }

    final seen = <String>{};
    final eligible = combined
        .where(
          (item) =>
              (!_feedService.hideNegative ||
                  !item.isNegative ||
                  SavedArticle.isSavedItem(item) ||
                  _savedByUrl.containsKey(item.link)) &&
              seen.add(item.link),
        )
        .toList();
    _visibleArticles = eligible
        .where((item) => !_newerLinks.contains(item.link))
        .toList();
    if (_visibleArticles.isEmpty) {
      _newerLinks.clear();
      _visibleArticles = eligible;
    }
    _rebuildRows();
  }

  bool _isItemRead(FeedItem item) {
    final saved = _savedByUrl[item.link];
    if (saved != null) return saved.read;
    return _feedService.isArticleRead(item.link);
  }

  bool _isFolded(FeedItem item) {
    if (_isItemRead(item)) return true;
    return !SavedArticle.isSavedItem(item) &&
        !_savedByUrl.containsKey(item.link) &&
        _feedService.isArticleSkipped(item.link);
  }

  void _rebuildRows() {
    final activeFoldedLinks = <String>{};
    final rows = <_TimelineRow>[];
    var index = 0;
    while (index < _visibleArticles.length) {
      final item = _visibleArticles[index];
      if (!_isFolded(item)) {
        rows.add(_ArticleRow(item));
        index++;
        continue;
      }
      var end = index + 1;
      while (end < _visibleArticles.length &&
          _isFolded(_visibleArticles[end])) {
        end++;
      }
      if (end - index == 1) {
        rows.add(_ArticleRow(item));
      } else {
        final group = _visibleArticles.sublist(index, end);
        for (final entry in group) {
          activeFoldedLinks.add(entry.link);
        }
        final expanded = group.any(
          (entry) => _expandedFoldedLinks.contains(entry.link),
        );
        rows.add(_FoldedGroupRow(items: group, expanded: expanded));
        if (expanded) {
          for (final entry in group) {
            rows.add(_ArticleRow(entry, inGroup: true));
          }
        }
      }
      index = end;
    }
    _expandedFoldedLinks.retainAll(activeFoldedLinks);
    _rows = rows;
    _rowIndexes = {for (var i = 0; i < _rows.length; i++) _rows[i].key: i};
  }

  String _anchorLink(_TimelineRow row) => switch (row) {
    _ArticleRow(:final item) => item.link,
    _FoldedGroupRow(:final items) => items.first.link,
  };

  int? _findRowIndex(_TimelineRow anchor) {
    final direct = _rowIndexes[anchor.key];
    if (direct != null) return direct;
    final link = _anchorLink(anchor);
    for (var i = 0; i < _rows.length; i++) {
      final row = _rows[i];
      if (row is _ArticleRow && row.item.link == link) return i;
      if (row is _FoldedGroupRow &&
          row.items.any((item) => item.link == link)) {
        return i;
      }
    }
    return null;
  }

  void _toggleGroup(_FoldedGroupRow group) {
    setState(() {
      if (group.expanded) {
        for (final item in group.items) {
          _expandedFoldedLinks.remove(item.link);
        }
      } else {
        for (final item in group.items) {
          _expandedFoldedLinks.add(item.link);
        }
      }
      _rebuildRows();
    });
  }

  RenderSliverList? get _sliver =>
      _sliverKey.currentContext?.findRenderObject() as RenderSliverList?;

  RenderBox? _firstVisibleRow(RenderSliverList sliver) {
    for (
      var row = sliver.firstChild;
      row != null;
      row = sliver.childAfter(row)
    ) {
      final offset = sliver.childScrollOffset(row);
      if (offset != null &&
          offset + row.size.height > sliver.constraints.scrollOffset) {
        return row;
      }
    }
    return null;
  }

  void _updateTimeline(List<FeedItem> articles, {bool stageNewer = false}) {
    final sliver = _sliver;
    final row = sliver != null && sliver.constraints.scrollOffset > 0
        ? _firstVisibleRow(sliver)
        : null;
    final anchorRow = row == null ? null : _renderedRows[sliver!.indexOf(row)];
    final link = anchorRow == null ? null : _anchorLink(anchorRow);
    final position = row == null
        ? null
        : sliver!.childScrollOffset(row)! - sliver.constraints.scrollOffset;
    setState(() {
      if (link == null) {
        _newerLinks.clear();
      } else if (stageNewer) {
        // A large prepend can move the current row outside the sliver's layout
        // range. Queue new rows above it until the reader returns to the top.
        final known = _visibleArticles.map((item) => item.link).toSet();
        final preceding = articles.takeWhile((item) => item.link != link);
        if (articles.any((item) => item.link == link)) {
          _newerLinks.addAll(
            preceding
                .where(
                  (item) =>
                      !known.contains(item.link) &&
                      (!_feedService.hideNegative || !item.isNegative),
                )
                .map((item) => item.link),
          );
        }
      }
      _setArticles(articles);
    });
    final index = anchorRow == null ? null : _findRowIndex(anchorRow);
    final anchoredKey = index == null ? null : _rows[index].key;
    if (index == null || position == null || anchoredKey == null) return;

    // Late sources and compacted rows can change the height above the reader.
    // Keep the same visible row in place when it still has a laid-out row.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _scrolling || !_scrollController.hasClients) return;
      final currentSliver = _sliver;
      if (currentSliver == null || _rowIndexes[anchoredKey] != index) return;
      for (
        var child = currentSliver.firstChild;
        child != null;
        child = currentSliver.childAfter(child)
      ) {
        if (currentSliver.indexOf(child) != index) continue;
        final offset = currentSliver.childScrollOffset(child);
        if (offset != null) {
          final delta =
              offset - currentSliver.constraints.scrollOffset - position;
          final scroll = _scrollController.position;
          final target = (scroll.pixels + delta).clamp(
            scroll.minScrollExtent,
            scroll.maxScrollExtent,
          );
          if ((target - scroll.pixels).abs() > 0.5) {
            _restoringOffset = true;
            _scrollController.jumpTo(target);
            _restoringOffset = false;
          }
        }
        break;
      }
    });
  }

  bool _trackScroll(ScrollNotification notification) {
    if (notification.depth != 0 || _restoringOffset) return false;
    if (notification is ScrollStartNotification) {
      _scrollId++;
      _scrolling = true;
      _firstVisibleIndex = _visibleStartIndex();
    } else if (notification is ScrollUpdateNotification && _scrolling) {
      final scrollId = _scrollId;
      final forward = (notification.scrollDelta ?? 0) > 0;
      // Scroll updates can arrive before the sliver lays out at its new offset.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scrollId == _scrollId) _recordPassedArticles(forward);
      });
    } else if (notification is ScrollEndNotification) {
      final scrollId = _scrollId;
      // Changing row heights during a drag or fling moves the content under the reader.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || scrollId != _scrollId) return;
        _scrolling = false;
        _finishScroll();
      });
    }
    return false;
  }

  int? _visibleStartIndex() {
    final sliver = _sliver;
    final row = sliver == null ? null : _firstVisibleRow(sliver);
    return row == null ? null : sliver!.indexOf(row);
  }

  void _recordPassedArticles(bool forward) {
    final first = _visibleStartIndex();
    final previous = _firstVisibleIndex;
    _firstVisibleIndex = first;
    if (!forward || previous == null || first == null) return;
    for (
      var index = previous;
      index < first && index < _renderedRows.length;
      index++
    ) {
      final row = _renderedRows[index];
      if (row is _ArticleRow) {
        final link = row.item.link;
        if (!_isItemRead(row.item) &&
            !SavedArticle.isSavedItem(row.item) &&
            !_savedByUrl.containsKey(link) &&
            !_feedService.isArticleSkipped(link)) {
          _passed.add(link);
        }
      }
    }
  }

  Future<void> _finishScroll() async {
    final atTop =
        _scrollController.hasClients &&
        _scrollController.offset <=
            _scrollController.position.minScrollExtent + 4;
    if (_passed.isEmpty &&
        _pendingArticles == null &&
        !(atTop && _newerLinks.isNotEmpty)) {
      return;
    }
    final passed = _passed.toList();
    _passed.clear();
    try {
      if (passed.isNotEmpty) await _feedService.markArticlesAsSkipped(passed);
    } catch (_) {
      if (mounted) _notify('Couldn’t save article history.');
    }
    if (!mounted) return;
    if (_scrolling) {
      _pendingArticles ??= _articles;
      return;
    }
    final articles = _pendingArticles ?? _articles;
    _pendingArticles = null;
    _updateTimeline(articles, stageNewer: true);
  }

  void _showNewArticles() {
    _scrollId++;
    _scrolling = false;
    final articles = _pendingArticles ?? _articles;
    _pendingArticles = null;
    if (_scrollController.hasClients) {
      _restoringOffset = true;
      _scrollController.jumpTo(_scrollController.position.minScrollExtent);
      _restoringOffset = false;
    }
    // The current sliver constraints still describe the old offset until layout.
    setState(() {
      _newerLinks.clear();
      _setArticles(articles);
    });
    if (_passed.isNotEmpty) _finishScroll();
  }

  Future<void> _toggleMoodFilter() async {
    try {
      await _feedService.setHideNegative(!_feedService.hideNegative);
      if (mounted) _updateTimeline(_articles);
    } catch (_) {
      if (mounted) _notify('Couldn’t save the mood filter.');
    }
  }

  Future<void> _openSources() async {
    var changed = false;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => FeedSourceScreen(onChanged: () => changed = true),
      ),
    );
    if (changed && mounted) widget.onSourcesChanged();
  }

  Future<void> _openArticleView(String url, String title) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => WebViewScreen(
            url: url,
            title: title,
            readingHistory: _readingHistory,
          ),
          fullscreenDialog: true,
        ),
      );

  Future<void> _openArticle(FeedItem item) async {
    final reading = _openArticleView(item.link, item.title);
    if (!_isItemRead(item)) {
      await _actOnArticle(item, _ArticleAction.toggleRead);
    }
    await reading;
  }

  Future<void> _setRead(FeedItem item, bool read) async {
    final saved = _savedByUrl[item.link];
    if (saved != null) {
      final previous = _savedArticles;
      final updated = _savedArticles
          .map(
            (entry) =>
                entry.url == item.link ? entry.copyWith(read: read) : entry,
          )
          .toList();
      _applySavedArticles(updated);
      if (read) {
        await _feedService.markArticleAsRead(item.link);
      } else {
        _passed.remove(item.link);
        _expandedFoldedLinks.remove(item.link);
        await _feedService.markArticleAsUnread(item.link);
      }
      final uid = _currentUserId;
      if (uid != null) {
        await _cacheSavedArticles(uid, updated);
        if (_firestoreService != null) {
          try {
            await _firestoreService.setSavedArticleRead(uid, item.link, read);
          } catch (_) {
            if (mounted) {
              _applySavedArticles(previous);
              await _cacheSavedArticles(uid, previous);
              _notify('Couldn’t update the saved article.');
            }
          }
        }
      }
      return;
    }

    if (read) {
      await _feedService.markArticleAsRead(item.link);
    } else {
      _passed.remove(item.link);
      _expandedFoldedLinks.remove(item.link);
      await _feedService.markArticleAsUnread(item.link);
    }
    if (mounted) _updateTimeline(_articles);
  }

  Future<void> _actOnArticle(FeedItem item, _ArticleAction action) async {
    try {
      switch (action) {
        case _ArticleAction.toggleRead:
          await _setRead(item, !_isItemRead(item));
        case _ArticleAction.expand:
          await _setRead(item, false);
        case _ArticleAction.remove:
          final previous = _savedArticles;
          final updated = _savedArticles
              .where((entry) => entry.url != item.link)
              .toList();
          _applySavedArticles(updated);
          final uid = _currentUserId;
          if (uid != null) {
            await _cacheSavedArticles(uid, updated);
            if (_firestoreService != null) {
              try {
                await _firestoreService.removeSavedArticle(uid, item.link);
              } catch (_) {
                if (mounted) {
                  _applySavedArticles(previous);
                  await _cacheSavedArticles(uid, previous);
                  _notify('Couldn’t remove the saved article.');
                }
                return;
              }
            }
          }
          if (mounted) _notify('Removed saved article');
        case _ArticleAction.hide:
          final confirmed = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              title: const Text('Hide source?'),
              content: Text(
                'Hide articles from ${item.source}? You can follow it again in Sources.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('Hide'),
                ),
              ],
            ),
          );
          if (confirmed != true) return;
          await _feedService.disableFeedSource(item.sourceUrl);
          if (!mounted) return;
          _updateTimeline(
            _articles
                .where((entry) => entry.sourceUrl != item.sourceUrl)
                .toList(),
          );
          _notify('Hidden ${item.source}');
          widget.onSourcesChanged();
      }
    } catch (_) {
      if (mounted) _notify('Couldn’t update the article or source.');
    }
  }

  void _notify(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('All articles'),
        actions: [
          if (_newerLinks.isNotEmpty)
            TextButton(
              onPressed: _showNewArticles,
              child: const Text('New articles'),
            ),
          IconButton(
            tooltip: 'Sources',
            icon: const Icon(Icons.rss_feed),
            onPressed: _openSources,
          ),
          PopupMenuButton<_FeedAction>(
            tooltip: 'Feed options',
            onSelected: (action) {
              switch (action) {
                case _FeedAction.moodFilter:
                  _toggleMoodFilter();
                case _FeedAction.settings:
                  Navigator.of(context).push<void>(
                    MaterialPageRoute(builder: (_) => const SettingsScreen()),
                  );
              }
            },
            itemBuilder: (_) => [
              CheckedPopupMenuItem(
                value: _FeedAction.moodFilter,
                checked: _feedService.hideNegative,
                child: const Text('Hide negative articles'),
              ),
              const PopupMenuItem(
                value: _FeedAction.settings,
                child: Text('Settings'),
              ),
            ],
          ),
        ],
      ),
      body: ValueListenableBuilder(
        valueListenable: _readingHistory.entries,
        builder: (context, recent, _) {
          final empty =
              recent.isEmpty &&
              _unreadSavedArticles.isEmpty &&
              _visibleArticles.isEmpty;
          if (_loading && empty) {
            return const Center(child: CircularProgressIndicator());
          }
          return Stack(
            children: [
              RefreshIndicator(
                onRefresh: () => _load(refresh: true),
                child: empty ? _emptyList() : _articleList(recent),
              ),
              if (_loading)
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: LinearProgressIndicator(),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _emptyList() {
    final message = _failed
        ? 'Couldn’t load articles.'
        : _articles.isNotEmpty
        ? 'The mood filter hid these articles.'
        : 'No articles found.';
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(24, 48, 24, 16),
      children: [
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 12),
        Center(
          child: FilledButton.tonal(
            onPressed: () => _load(refresh: true),
            child: const Text('Refresh'),
          ),
        ),
        Center(
          child: TextButton(
            onPressed: _openSources,
            child: const Text('Browse sources'),
          ),
        ),
      ],
    );
  }

  Widget _articleList(List<RecentRead> recent) {
    final rows = _renderedRows = _rows;
    final indexes = _rowIndexes;
    final hasSaved = _unreadSavedArticles.isNotEmpty;
    final hasFeed = rows.isNotEmpty;
    return NotificationListener<ScrollNotification>(
      onNotification: _trackScroll,
      child: CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          if (recent.isNotEmpty)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              sliver: SliverToBoxAdapter(child: _continueReading(recent)),
            ),
          if (hasSaved)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              sliver: SliverToBoxAdapter(child: _savedArticlesHolder()),
            ),
          if ((hasSaved || recent.isNotEmpty) && hasFeed)
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              sliver: SliverToBoxAdapter(
                child: Text(
                  'Feed',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                  ),
                ),
              ),
            ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
            sliver: SliverList(
              key: _sliverKey,
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final row = rows[index];
                  return switch (row) {
                    _FoldedGroupRow() => _foldedGroupCard(row),
                    _ArticleRow() => _dismissibleArticle(row),
                  };
                },
                childCount: rows.length,
                findChildIndexCallback: (key) =>
                    indexes[(key as ValueKey<String>).value],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _continueReading(List<RecentRead> recent) {
    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              'Continue reading',
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          for (final (index, item) in recent.indexed) ...[
            if (index > 0) const Divider(height: 2, indent: 16, endIndent: 16),
            ListTile(
              dense: true,
              title: Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openArticleView(item.url, item.title),
            ),
          ],
        ],
      ),
    );
  }

  Widget _savedArticlesHolder() {
    final colors = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.fromBorderSide(appOutline(colors)),
      ),
      padding: const EdgeInsets.fromLTRB(10, 12, 10, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Row(
              children: [
                Icon(Icons.bookmark_rounded, size: 18, color: colors.primary),
                const SizedBox(width: 6),
                Text(
                  'Saved to read',
                  style: TextStyle(
                    color: colors.onSurface,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: colors.primaryContainer,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${_unreadSavedArticles.length}',
                    style: TextStyle(
                      color: colors.onPrimaryContainer,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
          for (final saved in _unreadSavedArticles)
            _dismissibleSavedArticle(saved),
        ],
      ),
    );
  }

  Widget _dismissibleSavedArticle(SavedArticle saved) {
    final item = saved.toFeedItem();
    return Dismissible(
      key: ValueKey('saved:${saved.url}'),
      confirmDismiss: (_) async {
        await _actOnArticle(item, _ArticleAction.toggleRead);
        return false;
      },
      background: ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: const Center(child: Text('Mark as read')),
      ),
      child: _articleCard(item, false),
    );
  }

  Widget _dismissibleArticle(_ArticleRow row) {
    final item = row.item;
    final read = _isItemRead(item);
    return Padding(
      key: ValueKey(row.key),
      padding: row.inGroup ? const EdgeInsets.only(left: 12) : EdgeInsets.zero,
      child: Dismissible(
        key: ValueKey('dismiss:${item.link}'),
        confirmDismiss: (_) async {
          await _actOnArticle(item, _ArticleAction.toggleRead);
          return false;
        },
        background: ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: Center(child: Text(read ? 'Mark as unread' : 'Mark as read')),
        ),
        child: _articleCard(item, read),
      ),
    );
  }

  Widget _foldedGroupCard(_FoldedGroupRow group) {
    final colors = Theme.of(context).colorScheme;
    final allRead = group.items.every(_isItemRead);
    final label = allRead
        ? '${group.items.length} read articles'
        : '${group.items.length} folded articles';
    return Card(
      key: ValueKey(group.key),
      margin: const EdgeInsets.only(bottom: 8),
      color: colors.surfaceContainer,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _toggleGroup(group),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    color: colors.onSurfaceVariant,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Icon(
                group.expanded ? Icons.expand_less : Icons.expand_more,
                size: 20,
                color: colors.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _articleCard(FeedItem item, bool read) {
    final isSaved =
        SavedArticle.isSavedItem(item) || _savedByUrl.containsKey(item.link);
    final compact = !isSaved && _feedService.isArticleSkipped(item.link);
    return FeedArticleCard(
      item: item,
      read: read,
      compact: compact,
      onOpen: () => _openArticle(item),
      actions: PopupMenuButton<_ArticleAction>(
        tooltip: 'Article options',
        icon: const Icon(Icons.more_vert, size: 18),
        onSelected: (action) => _actOnArticle(item, action),
        itemBuilder: (_) => [
          PopupMenuItem(
            value: _ArticleAction.toggleRead,
            child: Text(read ? 'Mark as unread' : 'Mark as read'),
          ),
          if (!read && compact)
            const PopupMenuItem(
              value: _ArticleAction.expand,
              child: Text('Expand article'),
            ),
          if (isSaved)
            const PopupMenuItem(
              value: _ArticleAction.remove,
              child: Text('Remove'),
            )
          else
            const PopupMenuItem(
              value: _ArticleAction.hide,
              child: Text('Hide source'),
            ),
        ],
      ),
    );
  }
}
