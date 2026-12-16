import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/reading_history.dart';

class WebViewScreen extends StatefulWidget {
  final String url;
  final String title;

  final ReadingHistory? readingHistory;

  const WebViewScreen({
    super.key,
    required this.url,
    required this.title,
    this.readingHistory,
  });

  @override
  State<WebViewScreen> createState() => _WebViewScreenState();
}

class _WebViewScreenState extends State<WebViewScreen> {
  late final WebViewController _controller;
  late final TextEditingController _urlController;
  bool _isLoading = true;
  bool _bypassArchiveCheck = false;
  RecentRead? _resume;
  String? _loadingPage;
  String? _articlePage;
  bool _pageFailed = false;
  bool _canRecord = false;
  int? _pendingOffset;
  Timer? _checkpoint;
  AppLifecycleListener? _lifecycle;

  @override
  void initState() {
    super.initState();
    final initialUri = Uri.parse(widget.url);
    final initialHost = initialUri.host;
    _urlController = TextEditingController(text: widget.url);

    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (String url) {
            if (!mounted) return;
            _stopRecording();
            _loadingPage = url;
            _pageFailed = false;
            setState(() {
              _isLoading = true;
              _urlController.text = url;
            });
          },
          onPageFinished: _finishPage,
          onUrlChange: (change) {
            if (!mounted) return;
            final readingPage = _articlePage ?? _loadingPage;
            if (change.url != readingPage) _stopRecording();
          },
          onWebResourceError: (WebResourceError error) {
            if (mounted && error.isForMainFrame == true) {
              _pageFailed = true;
              _stopRecording();
            }
            debugPrint('Web resource error: ${error.description}');
          },
          onNavigationRequest: (NavigationRequest request) {
            return _handleNavigation(request.url, initialHost);
          },
        ),
      );
    if (widget.readingHistory != null) {
      _lifecycle = AppLifecycleListener(onHide: _flushPosition);
    }
    unawaited(_loadInitialPage(initialUri));
  }

  Future<void> _loadInitialPage(Uri uri) async {
    final history = widget.readingHistory;
    if (history != null) {
      _resume = await history.open(widget.url, widget.title);
      if (!mounted) return;
      try {
        await _controller.setOnScrollPositionChange(_trackPosition);
      } on UnimplementedError {
        // Some WebView platforms can open articles without sending scroll events.
      }
    }
    if (mounted) await _controller.loadRequest(uri);
  }

  Future<void> _finishPage(String url) async {
    if (!mounted) return;
    if (widget.readingHistory == null) {
      setState(() => _isLoading = false);
      return;
    }
    final startedPage = _loadingPage;
    if (startedPage != null && url != startedPage) {
      // Redirects can finish at a URL different from the start callback.
      // Verify the current page before accepting that callback for restoration.
      final current = await _controller.currentUrl();
      if (!mounted || _loadingPage != startedPage || current != url) return;
      _pendingOffset = null;
      _loadingPage = url;
    }
    final resume = _resume;
    if (resume != null && !_pageFailed) {
      // Use the rendered URL after redirects. A position from a different
      // page or archive version could land the reader in unrelated content.
      _articlePage = url;
      _resume = null;
      if (_pendingOffset != null) {
        _flushPosition();
      } else if (resume.page == url && resume.offset > 0) {
        try {
          await _controller.scrollTo(0, resume.offset);
        } catch (_) {
          // Keep the article available when the WebView cannot restore it.
        }
      }
    }
    if (!mounted || (_loadingPage != null && url != _loadingPage)) return;
    _canRecord = url == _articlePage && !_pageFailed;
    setState(() => _isLoading = false);
  }

  void _trackPosition(ScrollPositionChange change) {
    if (!change.y.isFinite) return;
    final offset = math.max(0, change.y.round());
    if (_canRecord) {
      _pendingOffset = offset;
      _checkpoint ??= Timer(const Duration(seconds: 1), _flushPosition);
    } else if (_resume != null && _loadingPage != null && !_pageFailed) {
      // The article can already scroll while images or ads are still loading.
      // Hold that position until the finish callback confirms the page.
      if (offset > 0 || _pendingOffset != null) _pendingOffset = offset;
    }
  }

  void _stopRecording() {
    _canRecord = false;
    _flushPosition();
  }

  void _flushPosition({bool duringDisposal = false}) {
    _checkpoint?.cancel();
    _checkpoint = null;
    final offset = _pendingOffset;
    final page = _articlePage;
    _pendingOffset = null;
    final history = widget.readingHistory;
    if (offset == null || page == null || history == null) return;
    final url = widget.url;
    if (duringDisposal) {
      // History listeners can rebuild only after the route's tree is unlocked.
      scheduleMicrotask(() => history.recordPosition(url, page, offset));
    } else {
      history.recordPosition(url, page, offset);
    }
  }

  @override
  void dispose() {
    _canRecord = false;
    _lifecycle?.dispose();
    _flushPosition(duringDisposal: true);
    _urlController.dispose();
    super.dispose();
  }

  NavigationDecision _handleNavigation(String url, String initialHost) {
    if (_bypassArchiveCheck) {
      _bypassArchiveCheck = false;
      return NavigationDecision.navigate;
    }

    // ... existing logic ...
    final uri = Uri.parse(url);
    final host = uri.host;

    // 1. Allow if already on archive sites
    if (host.contains('archive.ph') ||
        host.contains('archive.is') ||
        host.contains('archive.today') ||
        host.contains('archive.li') ||
        host.contains('archive.vn') ||
        host.contains('archive.fo') ||
        host.contains('archive.md')) {
      return NavigationDecision.navigate;
    }

    // 2. Allow external links (don't archive them)
    // We check if the host ends with the initial host to handle subdomains
    // e.g. initial: nytimes.com, current: www.nytimes.com -> match
    if (!host.endsWith(initialHost) && !initialHost.endsWith(host)) {
      return NavigationDecision.navigate;
    }

    // 3. Check if it's a "Home" page
    if (uri.path.isEmpty || uri.path == '/') {
      return NavigationDecision.navigate;
    }

    // 4. Check for common category/section patterns
    final lowerPath = uri.path.toLowerCase();
    if (lowerPath.contains('/category/') ||
        lowerPath.contains('/tag/') ||
        lowerPath.contains('/topic/') ||
        lowerPath.contains('/section/') ||
        lowerPath.contains('/author/')) {
      return NavigationDecision.navigate;
    }

    // 5. Assume it's an article -> Redirect to archive.ph
    // Remove query parameters to clean the URL
    final cleanUri = uri.replace(queryParameters: {});
    String cleanUrl = cleanUri.toString();
    if (cleanUrl.endsWith('?')) {
      cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
    }

    final archiveUrl = 'https://archive.ph/$cleanUrl';
    debugPrint('Redirecting to archive: $archiveUrl');

    // We must load the new request asynchronously to avoid blocking the delegate
    // and to ensure the current navigation is cancelled first.
    Future.microtask(() => _controller.loadRequest(Uri.parse(archiveUrl)));

    return NavigationDecision.prevent;
  }

  Future<void> _toggleArchive() async {
    final currentUrl = await _controller.currentUrl();
    if (currentUrl == null) return;

    final uri = Uri.parse(currentUrl);
    final host = uri.host;

    final isArchive =
        host.contains('archive.ph') ||
        host.contains('archive.is') ||
        host.contains('archive.today') ||
        host.contains('archive.li') ||
        host.contains('archive.vn') ||
        host.contains('archive.fo') ||
        host.contains('archive.md');

    if (isArchive) {
      final regExp = RegExp(r'^https?:\/\/[^\/]+\/(.+)$');
      final match = regExp.firstMatch(currentUrl);
      if (match != null) {
        String target = match.group(1)!;
        final httpIndex = target.indexOf('http');
        if (httpIndex != -1) {
          target = target.substring(httpIndex);
        }
        _bypassArchiveCheck = true;
        if (mounted) {
          _controller.loadRequest(Uri.parse(target));
        }
      }
    } else {
      final cleanUri = uri.replace(queryParameters: {});
      String cleanUrl = cleanUri.toString();
      if (cleanUrl.endsWith('?')) {
        cleanUrl = cleanUrl.substring(0, cleanUrl.length - 1);
      }
      final archiveUrl = 'https://archive.ph/$cleanUrl';
      if (mounted) {
        _controller.loadRequest(Uri.parse(archiveUrl));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        if (await _controller.canGoBack()) {
          await _controller.goBack();
        } else {
          if (context.mounted) {
            Navigator.of(context).pop();
          }
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: TextField(
            controller: _urlController,
            decoration: InputDecoration(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 8,
              ),
              filled: true,
              fillColor: colors.surfaceContainer,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(20),
                borderSide: BorderSide.none,
              ),
              hintText: 'Search or enter URL',
            ),
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: (value) {
              String url = value.trim();
              if (url.isEmpty) return;

              if (!url.startsWith('http://') && !url.startsWith('https://')) {
                if (url.contains('.') && !url.contains(' ')) {
                  url = 'https://$url';
                } else {
                  // Treat as search query
                  url =
                      'https://www.google.com/search?q=${Uri.encodeComponent(url)}';
                }
              }
              // An address entered by hand is separate from this reading session.
              _resume = null;
              _stopRecording();
              _controller.loadRequest(Uri.parse(url));
            },
          ),
          leading: IconButton(
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).pop(),
          ),
          actions: [
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert),
              onSelected: (value) async {
                if (value == 'open_external') {
                  final currentUrl = await _controller.currentUrl();
                  if (currentUrl != null) {
                    final uri = Uri.parse(currentUrl);
                    try {
                      await launchUrl(
                        uri,
                        mode: LaunchMode.externalApplication,
                      );
                    } catch (e) {
                      debugPrint('Could not launch $uri: $e');
                    }
                  }
                } else if (value == 'toggle_archive') {
                  await _toggleArchive();
                }
              },
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: 'open_external',
                  child: Text('Open in external browser'),
                ),
                const PopupMenuItem(
                  value: 'toggle_archive',
                  child: Text('Toggle archive link'),
                ),
              ],
            ),
          ],
        ),
        body: Stack(
          children: [
            WebViewWidget(controller: _controller),
            if (_isLoading) const Center(child: CircularProgressIndicator()),
          ],
        ),
      ),
    );
  }
}
