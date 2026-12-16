import 'package:flutter/material.dart';

import '../app_theme.dart';
import 'discover_screen.dart';
import 'feed_screen.dart';
import 'home_screen.dart';

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _selectedIndex = 0;
  int _sourceRevision = 0;

  void _sourcesChanged() => setState(() => _sourceRevision++);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _selectedIndex,
        children: [
          FeedScreen(
            sourceRevision: _sourceRevision,
            onSourcesChanged: _sourcesChanged,
          ),
          DiscoverScreen(
            isActive: _selectedIndex == 1,
            sourceRevision: _sourceRevision,
            onSourcesChanged: _sourcesChanged,
          ),
          HomeScreen(isActive: _selectedIndex == 2),
        ],
      ),
      bottomNavigationBar: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border(top: appOutline(Theme.of(context).colorScheme)),
        ),
        child: BottomNavigationBar(
          currentIndex: _selectedIndex,
          onTap: (index) {
            setState(() {
              _selectedIndex = index;
            });
          },
          items: const [
            BottomNavigationBarItem(
              icon: Icon(Icons.menu_book_outlined),
              activeIcon: Icon(Icons.menu_book),
              label: 'Read',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.explore_outlined),
              activeIcon: Icon(Icons.explore),
              label: 'Discover',
            ),
            BottomNavigationBarItem(
              icon: Icon(Icons.bookmarks_outlined),
              activeIcon: Icon(Icons.bookmarks),
              label: 'Saved sites',
            ),
          ],
        ),
      ),
    );
  }
}
