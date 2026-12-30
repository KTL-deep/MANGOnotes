import 'package:flutter/material.dart';

/// One rounded Material owns the preview surface, transformed image, controls
/// and shadow. The clip stays fixed while the image itself zooms and pans.
class ExpandedImageViewer extends StatelessWidget {
  const ExpandedImageViewer({super.key, required this.image});
  final ImageProvider image;
  static const radius = 14.0;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Dialog(
      key: const ValueKey('expanded-image-dialog'),
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(radius)),
      ),
      clipBehavior: Clip.antiAlias,
      insetPadding: const EdgeInsets.all(24),
      child: Stack(
        children: [
          InteractiveViewer(
            maxScale: 5.0,
            child: Image(image: image, gaplessPlayback: true),
          ),
          Positioned(
            right: 8,
            top: 8,
            child: IconButton.filledTonal(
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ),
        ],
      ),
    );
  }
}
