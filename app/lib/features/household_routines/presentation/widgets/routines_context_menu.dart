import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/design_system/duo_colors.dart';

/// The popup owns its width; the trigger retains its standard 48px hit area.
/// Flutter positions the route against the trigger and clamps it to the viewport.
class RoutinesContextMenu extends StatelessWidget {
  final String tooltip;
  final List<PopupMenuEntry<String>> items;
  final ValueChanged<String> onSelected;

  const RoutinesContextMenu({
    super.key,
    required this.tooltip,
    required this.items,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final width = math.max(
      0.0,
      math.min(280.0, media.size.width - media.padding.horizontal - 32),
    );
    return PopupMenuButton<String>(
      tooltip: tooltip,
      color: DuoColors.orbitSurface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: DuoColors.orbitBorder),
      ),
      constraints: BoxConstraints(
        minWidth: math.min(220.0, width),
        maxWidth: width,
      ),
      position: PopupMenuPosition.under,
      icon: const Icon(
        Icons.more_vert_rounded,
        color: DuoColors.orbitTextSecondary,
      ),
      onSelected: onSelected,
      itemBuilder: (_) => items,
    );
  }
}
