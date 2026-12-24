import 'dart:io';

import 'package:flutter/material.dart';

import '../models/models.dart';
import '../services/platform_service.dart';
import '../theme/theme.dart';

class CardVisual extends StatelessWidget {
  const CardVisual({
    super.key,
    required this.card,
    this.size = 160,
    this.radius = 20,
    this.showTerm = false,
    this.preferThumbnail = true,
  });

  final WordCard card;
  final double size;
  final double radius;
  final bool showTerm;
  final bool preferThumbnail;

  @override
  Widget build(BuildContext context) {
    // Small grids and lists read the 320px thumbnail. Review uses the full
    // image so GIFs play even at the smaller answer-face sizes.
    final thumbPath = card.imageThumbAbsolutePath;
    final useThumb = preferThumbnail &&
        size <= 240 &&
        thumbPath != null &&
        !card.imageMissing &&
        File(thumbPath).existsSync();
    final imagePath = useThumb ? thumbPath : card.imageAbsolutePath;
    final emoji = card.imageEmoji;
    Widget content;
    if (imagePath != null && !card.imageMissing && File(imagePath).existsSync()) {
      content = Image.file(
        File(imagePath),
        fit: BoxFit.cover,
        cacheWidth: (size * MediaQuery.of(context).devicePixelRatio).round(),
        errorBuilder: (context, error, stack) => _fallback(emoji),
      );
    } else {
      content = _fallback(emoji);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Container(
        width: size,
        height: size,
        color: SproutColors.leafWash,
        child: Stack(
          fit: StackFit.expand,
          children: [
            content,
            if (showTerm)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  color: Colors.black.withValues(alpha: 0.28),
                  child: Text(
                    card.term,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _fallback(String? emoji) {
    if (emoji != null) {
      return Center(
        child: Text(emoji, style: TextStyle(fontSize: size * 0.46)),
      );
    }
    if (card.imageMissing) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.broken_image_outlined,
                color: SproutColors.inkSoft, size: 34),
            SizedBox(height: 6),
            Text('图片不见了', style: TextStyle(fontSize: 12)),
          ],
        ),
      );
    }
    return Center(
      child: Text(
        card.term.isEmpty ? '🌱' : card.term.substring(0, 1).toUpperCase(),
        style: TextStyle(
          fontSize: size * 0.34,
          fontWeight: FontWeight.w700,
          color: SproutColors.leafDark,
        ),
      ),
    );
  }
}

Future<bool> playCardAudio(
  WordCard card, {
  required bool allowTts,
  bool showMessage = true,
  BuildContext? context,
}) async {
  final path = card.audioAbsolutePath;
  if (path != null && !card.audioMissing && File(path).existsSync()) {
    await PlatformService.playAudio(path);
    return true;
  }
  if (allowTts && card.term.isNotEmpty) {
    await PlatformService.speak(card.term);
    return true;
  }
  if (showMessage && context != null && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('暂无发音，可以在家长区补一段录音')),
    );
  }
  return false;
}

class AudioAction extends StatelessWidget {
  const AudioAction({
    super.key,
    required this.card,
    required this.allowTts,
    this.label = '再听一次',
  });

  final WordCard card;
  final bool allowTts;
  final String label;

  @override
  Widget build(BuildContext context) {
    final hasAudio = card.audioAbsolutePath != null && !card.audioMissing;
    if (!hasAudio && !allowTts) {
      return const SizedBox.shrink();
    }
    return TextButton.icon(
      onPressed: () => playCardAudio(card, allowTts: allowTts, context: context),
      icon: const Icon(Icons.volume_up_rounded, size: 20),
      label: Text(label),
    );
  }
}
