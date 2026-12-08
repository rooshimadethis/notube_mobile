import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../models/feed_item.dart';
import '../services/feed_service.dart';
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
  });

  final int sourceRevision;
  final VoidCallback onSourcesChanged;
  final FeedService? feedService;

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

enum _ArticleAction { hide, toggleRead, expand }

enum _FeedAction { moodFilter, settings }

class _FeedScreenState extends State<FeedScreen> {
  late final _feedService = widget.feedService ?? FeedService();
  final _scrollController = ScrollController();
  final _sliverKey = GlobalKey();
  final _passed = <String>{};
  final _newerLinks = <String>{};
  List<FeedItem> _articles = [];
  List<FeedItem> _visibleArticles = [];
  List<FeedItem> _renderedArticles = const [];
  Map<String, int> _visibleIndexes = {};
  List<FeedItem>? _pendingArticles;
  bool _loading = true;
  bool _failed = false;
  bool _scrolling = false;
  bool _restoringOffset = false;
  int? _firstVisibleIndex;
  int _scrollId = 0;
  int _refreshId = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant FeedScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.sourceRevision != oldWidget.sourceRevision) _load();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _load({bool refresh = false}) async {
    final refreshId = ++_refreshId;
    setState(() {
      _loading = true;
      _failed = false;
      _pendingArticles = null;
    });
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
    final seen = <String>{};
    final eligible = articles
        .where(
          (item) =>
              (!_feedService.hideNegative || !item.isNegative) &&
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
    _visibleIndexes = {
      for (var index = 0; index < _visibleArticles.length; index++)
        _visibleArticles[index].link: index,
    };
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
    final link = row == null
        ? null
        : _renderedArticles[sliver!.indexOf(row)].link;
    final position = row == null
        ? null
        : sliver!.childScrollOffset(row)! - sliver.constraints.scrollOffset;
    setState(() {
      if (link == null) {
        _newerLinks.clear();
      } else if (stageNewer) {
        // A large prepend can move the current row outside the sliver's layout
        // range. Queue new rows above it until the reader returns to the top.
        final known = _renderedArticles.map((item) => item.link).toSet();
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
    final index = _visibleIndexes[link];
    if (index == null || position == null) return;

    // Late sources and compacted rows can change the height above the reader.
    // Keep the same visible article in place when it still has a laid-out row.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _scrolling || !_scrollController.hasClients) return;
      final currentSliver = _sliver;
      if (currentSliver == null || _visibleIndexes[link] != index) return;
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
    for (var index = previous; index < first; index++) {
      final link = _renderedArticles[index].link;
      if (!_feedService.isArticleRead(link) &&
          !_feedService.isArticleSkipped(link)) {
        _passed.add(link);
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

  Future<void> _openArticle(FeedItem item) async {
    final reading = Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WebViewScreen(url: item.link, title: item.title),
        fullscreenDialog: true,
      ),
    );
    if (!_feedService.isArticleRead(item.link)) {
      await _actOnArticle(item, _ArticleAction.toggleRead);
    }
    await reading;
  }

  Future<void> _setRead(FeedItem item, bool read) async {
    if (read) {
      await _feedService.markArticleAsRead(item.link);
    } else {
      _passed.remove(item.link);
      await _feedService.markArticleAsUnread(item.link);
    }
    if (mounted) _updateTimeline(_articles);
  }

  Future<void> _actOnArticle(FeedItem item, _ArticleAction action) async {
    try {
      switch (action) {
        case _ArticleAction.toggleRead:
          await _setRead(item, !_feedService.isArticleRead(item.link));
        case _ArticleAction.expand:
          await _setRead(item, false);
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
      body: _loading && _visibleArticles.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              children: [
                RefreshIndicator(
                  onRefresh: () => _load(refresh: true),
                  child: _visibleArticles.isEmpty
                      ? _emptyList()
                      : _articleList(),
                ),
                if (_loading)
                  const Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: LinearProgressIndicator(),
                  ),
              ],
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

  Widget _articleList() {
    final articles = _renderedArticles = _visibleArticles;
    final indexes = _visibleIndexes;
    return NotificationListener<ScrollNotification>(
      onNotification: _trackScroll,
      child: CustomScrollView(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 20),
            sliver: SliverList(
              key: _sliverKey,
              delegate: SliverChildBuilderDelegate(
                (context, index) {
                  final item = articles[index];
                  final read = _feedService.isArticleRead(item.link);
                  return Dismissible(
                    key: ValueKey(item.link),
                    confirmDismiss: (_) async {
                      await _actOnArticle(item, _ArticleAction.toggleRead);
                      return false;
                    },
                    background: ColoredBox(
                      color: Theme.of(context).colorScheme.surfaceContainerHigh,
                      child: Center(
                        child: Text(read ? 'Mark as unread' : 'Mark as read'),
                      ),
                    ),
                    child: _articleCard(item, read),
                  );
                },
                childCount: articles.length,
                findChildIndexCallback: (key) =>
                    indexes[(key as ValueKey<String>).value],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _articleCard(FeedItem item, bool read) {
    return FeedArticleCard(
      item: item,
      read: read,
      compact: _feedService.isArticleSkipped(item.link),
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
          if (!read && _feedService.isArticleSkipped(item.link))
            const PopupMenuItem(
              value: _ArticleAction.expand,
              child: Text('Expand article'),
            ),
          const PopupMenuItem(
            value: _ArticleAction.hide,
            child: Text('Hide source'),
          ),
        ],
      ),
    );
  }
}
