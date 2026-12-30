// The small figure tiles at the top of a screen, laid out the same way
// everywhere: three to a row on a phone, four on a wider screen, every tile
// in a row the same height, so nothing sits out of line.

import 'dart:ui' show FontFeature;

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// One tile: a label, a figure and, if useful, a short note under it.
class StatTile {
  const StatTile({
    required this.label,
    required this.value,
    required this.icon,
    this.color = AppColors.ink,
    this.note,
    this.onTap,
  });

  final String label;
  final String value;
  final IconData icon;

  /// The figure's colour: green for money in, pink for money out, and so on.
  final Color color;
  final String? note;

  /// When set, the tile can be tapped, for example to show what it is made
  /// of.
  final VoidCallback? onTap;
}

class StatTiles extends StatelessWidget {
  const StatTiles(this.tiles, {super.key, this.perRowOnPhone = 3});

  final List<StatTile> tiles;

  /// Three fit a phone; two leave room for very long figures.
  final int perRowOnPhone;

  static const double _gap = 10;

  @override
  Widget build(BuildContext context) {
    if (tiles.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, box) {
        final perRow = (box.maxWidth >= 720 ? 4 : perRowOnPhone)
            .clamp(1, tiles.length)
            .toInt();
        final rows = <List<StatTile>>[
          for (var i = 0; i < tiles.length; i += perRow)
            tiles.sublist(i, (i + perRow).clamp(0, tiles.length).toInt()),
        ];
        return Column(
          children: [
            for (var r = 0; r < rows.length; r++) ...[
              if (r > 0) const SizedBox(height: _gap),
              // Every tile in a row as tall as the tallest, so a note under
              // one figure does not leave the others hanging short.
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < perRow; i++) ...[
                      if (i > 0) const SizedBox(width: _gap),
                      Expanded(
                        child: i < rows[r].length
                            ? _Tile(rows[r][i])
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile(this.tile);

  final StatTile tile;

  @override
  Widget build(BuildContext context) {
    final body = Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: tile.color.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(tile.icon, size: 15, color: tile.color),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  tile.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style:
                      const TextStyle(color: AppColors.inkSoft, fontSize: 11.5),
                ),
              ),
              if (tile.onTap != null)
                const Icon(Icons.chevron_right_rounded,
                    size: 16, color: AppColors.inkSoft),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              tile.value,
              maxLines: 1,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: tile.color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (tile.note != null) ...[
            const SizedBox(height: 4),
            Text(
              tile.note!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.inkSoft, fontSize: 11),
            ),
          ],
        ],
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
        boxShadow: appCardShadow,
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: tile.onTap,
          child: body,
        ),
      ),
    );
  }
}
