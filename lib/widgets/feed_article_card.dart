import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../models/feed_item.dart';

class FeedArticleCard extends StatelessWidget {
  const FeedArticleCard({
    super.key,
    required this.item,
    required this.onOpen,
    this.read = false,
    this.compact = false,
    this.showSource = true,
    this.actions,
  });

  final FeedItem item;
  final VoidCallback onOpen;
  final bool read;
  final bool compact;
  final bool showSource;
  final Widget? actions;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final collapsed = read || compact;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            14,
            collapsed ? 2 : 12,
            actions == null ? 14 : 2,
            collapsed ? 2 : 12,
          ),
          child: Row(
            crossAxisAlignment: collapsed
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showSource) ...[
                      Text(
                        '${item.source} · ${item.category}',
                        maxLines: collapsed ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.primary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                    ],
                    Text(
                      item.title,
                      maxLines: collapsed ? 2 : null,
                      overflow: collapsed ? TextOverflow.ellipsis : null,
                      style: TextStyle(
                        color: read
                            ? colors.onSurfaceVariant
                            : colors.onSurface,
                        fontSize: collapsed ? 14 : 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (!collapsed && item.description.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        item.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (!collapsed && item.imageUrl != null) ...[
                const SizedBox(width: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: CachedNetworkImage(
                    imageUrl: item.imageUrl!,
                    width: 62,
                    height: 62,
                    fit: BoxFit.cover,
                    errorWidget: (_, _, _) => const SizedBox.shrink(),
                  ),
                ),
              ],
              if (actions != null) actions!,
            ],
          ),
        ),
      ),
    );
  }
}
