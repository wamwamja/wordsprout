import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'dart:ui' as ui;

import '../services/media_service.dart';
import '../theme/theme.dart';
import 'layout.dart';

/// Full-screen-style preview for pasted screenshots. The user can keep the
/// original image or drag the crop handles before saving.
class ImageCropDialog extends StatefulWidget {
  const ImageCropDialog({
    super.key,
    required this.sourcePath,
    this.title = '预览并裁剪截图',
    this.hint = '拖动白色边角调整裁剪范围，拖动中间移动。',
    this.readError = '这张图片无法读取，请重新复制截图',
  });

  final String sourcePath;
  final String title;
  final String hint;
  final String readError;

  static Future<String?> show(
    BuildContext context, {
    required String sourcePath,
    String title = '预览并裁剪截图',
    String hint = '拖动白色边角调整裁剪范围，拖动中间移动。',
    String readError = '这张图片无法读取，请重新复制截图',
  }) {
    final dialog = ImageCropDialog(
      sourcePath: sourcePath,
      title: title,
      hint: hint,
      readError: readError,
    );
    // Desktop keeps the 640x460 dialog. Phones get a near-full-height sheet
    // with larger touch handles, presets and pinch-to-zoom (plan 4.4).
    if (sproutWidthOf(context) != SproutWidth.compact) {
      return showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => dialog,
      );
    }
    return showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: SproutColors.surface,
      builder: (sheetContext) {
        final media = MediaQuery.of(sheetContext);
        return Padding(
          padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
          child: SizedBox(
            height: media.size.height * 0.9,
            child: SafeArea(top: false, child: dialog),
          ),
        );
      },
    );
  }

  @override
  State<ImageCropDialog> createState() => _ImageCropDialogState();
}

enum _CropCorner { topLeft, topRight, bottomLeft, bottomRight }

class _ImageCropDialogState extends State<ImageCropDialog> {
  ui.Image? _image;
  Rect _crop = const Rect.fromLTWH(0, 0, 1, 1);
  bool _loading = true;
  bool _saving = false;
  String? _error;

  /// Selected preset on phones; null means free-form. Dragging a corner turns
  /// the crop back into free-form so the chip row matches what is visible.
  double? _selectedRatio;

  static const double _desktopHandleSize = 24;
  static const double _compactHandleSize = 44;
  static const double _minimumCropPixels = 40;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.sourcePath).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _image = frame.image;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = widget.readError;
        });
      }
    }
  }

  void _dragCorner(
    _CropCorner corner,
    Offset delta,
    double displayWidth,
    double displayHeight,
  ) {
    final minX = math.min(0.9, _minimumCropPixels / displayWidth);
    final minY = math.min(0.9, _minimumCropPixels / displayHeight);
    var left = _crop.left;
    var top = _crop.top;
    var right = _crop.right;
    var bottom = _crop.bottom;
    final dx = delta.dx / displayWidth;
    final dy = delta.dy / displayHeight;
    switch (corner) {
      case _CropCorner.topLeft:
        left = (left + dx).clamp(0.0, right - minX).toDouble();
        top = (top + dy).clamp(0.0, bottom - minY).toDouble();
      case _CropCorner.topRight:
        right = (right + dx).clamp(left + minX, 1.0).toDouble();
        top = (top + dy).clamp(0.0, bottom - minY).toDouble();
      case _CropCorner.bottomLeft:
        left = (left + dx).clamp(0.0, right - minX).toDouble();
        bottom = (bottom + dy).clamp(top + minY, 1.0).toDouble();
      case _CropCorner.bottomRight:
        right = (right + dx).clamp(left + minX, 1.0).toDouble();
        bottom = (bottom + dy).clamp(top + minY, 1.0).toDouble();
    }
    setState(() {
      _crop = Rect.fromLTRB(left, top, right, bottom);
      _selectedRatio = null;
    });
  }

  void _moveCrop(Offset delta, double displayWidth, double displayHeight) {
    final dx = delta.dx / displayWidth;
    final dy = delta.dy / displayHeight;
    final nextLeft = (_crop.left + dx).clamp(0.0, 1.0 - _crop.width).toDouble();
    final nextTop = (_crop.top + dy).clamp(0.0, 1.0 - _crop.height).toDouble();
    setState(() {
      _crop = Rect.fromLTWH(nextLeft, nextTop, _crop.width, _crop.height);
      _selectedRatio = null;
    });
  }

  /// Applies a centered crop with [ratio] (width / height) in image pixels.
  /// Null keeps the current crop and unlocks free-form movement.
  void _applyRatio(double? ratio) {
    final image = _image;
    if (image == null || !mounted) {
      return;
    }
    setState(() {
      _selectedRatio = ratio;
      if (ratio == null) {
        return;
      }
      final imageAspect = image.width / image.height;
      var width = 1.0;
      var height = 1.0;
      if (ratio > imageAspect) {
        height = imageAspect / ratio;
      } else {
        width = ratio / imageAspect;
      }
      width = width.clamp(0.05, 1.0);
      height = height.clamp(0.05, 1.0);
      _crop = Rect.fromLTWH((1 - width) / 2, (1 - height) / 2, width, height);
    });
  }

  Future<void> _cropAndSave() async {
    final image = _image;
    if (image == null || _saving) {
      return;
    }
    if (_crop.left <= 0.0001 &&
        _crop.top <= 0.0001 &&
        _crop.right >= 0.9999 &&
        _crop.bottom >= 0.9999) {
      Navigator.of(context).pop(widget.sourcePath);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    ui.Image? cropped;
    ui.Picture? picture;
    try {
      final source = Rect.fromLTRB(
        _crop.left * image.width,
        _crop.top * image.height,
        _crop.right * image.width,
        _crop.bottom * image.height,
      );
      final width = math.max(1, source.width.round());
      final height = math.max(1, source.height.round());
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        image,
        source,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );
      picture = recorder.endRecording();
      cropped = await picture.toImage(width, height);
      final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) {
        throw StateError('无法生成裁剪后的图片');
      }
      final path = await MediaService.writeTemporaryPng(
        data.buffer.asUint8List(),
      );
      if (mounted) {
        Navigator.of(context).pop(path);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = '裁剪这张图片失败，可以改用原图';
        });
      }
    } finally {
      cropped?.dispose();
      picture?.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (context.isCompact) {
      return _buildCompact(context);
    }
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 640,
        height: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _image == null
                  ? Center(
                      child: Text(
                        _error ?? '这张图片无法读取',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: SproutColors.danger),
                      ),
                    )
                  : _cropCanvas(),
            ),
            const SizedBox(height: 10),
            Text(
              widget.hint,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: SproutColors.danger),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: _saving
              ? null
              : () => Navigator.of(context).pop(widget.sourcePath),
          child: const Text('使用原图'),
        ),
        FilledButton(
          onPressed: _image == null || _saving ? null : _cropAndSave,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('裁剪并保存'),
        ),
      ],
    );
  }

  Widget _buildCompact(BuildContext context) {
    final theme = Theme.of(context);
    final buttonStyle = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(
        Size.fromHeight(sproutMinTouch),
      ),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge,
                ),
              ),
              IconButton(
                tooltip: '关闭',
                onPressed: _saving ? null : () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _image == null
                ? Center(
                    child: Text(
                      _error ?? '这张图片无法读取',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: SproutColors.danger),
                    ),
                  )
                : _cropCanvas(),
          ),
          if (_image != null) ...[
            const SizedBox(height: 10),
            _ratioChips(context),
          ],
          const SizedBox(height: 6),
          Text(
            '${widget.hint}\n双指缩放可以看清细节。',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
          if (_error != null) ...[
            const SizedBox(height: 6),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: SproutColors.danger),
            ),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: buttonStyle,
                  onPressed: _saving
                      ? null
                      : () => Navigator.of(context).pop(widget.sourcePath),
                  child: const Text('使用原图'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  style: buttonStyle,
                  onPressed: _image == null || _saving ? null : _cropAndSave,
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('裁剪并保存'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _ratioChips(BuildContext context) {
    const presets = <(String, double?)>[
      ('自由', null),
      ('1:1', 1),
      ('4:3', 4 / 3),
      ('16:9', 16 / 9),
    ];
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final preset in presets)
          ChoiceChip(
            label: Text(preset.$1),
            selected: _selectedRatio == preset.$2,
            onSelected: _saving ? null : (_) => _applyRatio(preset.$2),
          ),
      ],
    );
  }

  Widget _cropCanvas() {
    final image = _image!;
    final compact = context.isCompact;
    final handleSize = compact ? _compactHandleSize : _desktopHandleSize;
    final visualHandleSize = compact ? 18.0 : _desktopHandleSize;
    // Phones reserve half a handle on each edge so the 44 dp targets stay
    // fully inside the canvas even when the image fills it.
    final inset = compact ? handleSize / 2 : 0.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = math.max(1.0, constraints.maxWidth - inset * 2);
        final availableHeight = math.max(
          1.0,
          constraints.maxHeight - inset * 2,
        );
        final displayWidth = math.min(
          availableWidth,
          availableHeight * image.width / image.height,
        );
        final displayHeight = displayWidth * image.height / image.width;
        final offset = Offset(
          (constraints.maxWidth - displayWidth) / 2,
          (constraints.maxHeight - displayHeight) / 2,
        );
        final cropRect = Rect.fromLTWH(
          offset.dx + _crop.left * displayWidth,
          offset.dy + _crop.top * displayHeight,
          _crop.width * displayWidth,
          _crop.height * displayHeight,
        );
        final handleRadius = handleSize / 2;
        Widget handle(_CropCorner corner, Offset center, MouseCursor cursor) {
          return Positioned(
            key: ValueKey('crop-handle-${corner.name}'),
            left: center.dx - handleRadius,
            top: center.dy - handleRadius,
            width: handleSize,
            height: handleSize,
            child: MouseRegion(
              cursor: cursor,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (details) => _dragCorner(
                  corner,
                  details.delta,
                  displayWidth,
                  displayHeight,
                ),
                child: Center(
                  child: Container(
                    width: visualHandleSize,
                    height: visualHandleSize,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: SproutColors.leafDark,
                        width: 2,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        final canvas = SizedBox.expand(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: offset.dx,
                top: offset.dy,
                width: displayWidth,
                height: displayHeight,
                child: Image.file(
                  File(widget.sourcePath),
                  fit: BoxFit.fill,
                  gaplessPlayback: true,
                ),
              ),
              Positioned.fill(
                child: CustomPaint(
                  painter: _CropOverlayPainter(cropRect: cropRect),
                ),
              ),
              Positioned.fromRect(
                rect: cropRect,
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onPanUpdate: (details) =>
                      _moveCrop(details.delta, displayWidth, displayHeight),
                  child: Container(color: Colors.transparent),
                ),
              ),
              handle(
                _CropCorner.topLeft,
                cropRect.topLeft,
                SystemMouseCursors.resizeUpLeftDownRight,
              ),
              handle(
                _CropCorner.topRight,
                cropRect.topRight,
                SystemMouseCursors.resizeUpRightDownLeft,
              ),
              handle(
                _CropCorner.bottomLeft,
                cropRect.bottomLeft,
                SystemMouseCursors.resizeUpRightDownLeft,
              ),
              handle(
                _CropCorner.bottomRight,
                cropRect.bottomRight,
                SystemMouseCursors.resizeUpLeftDownRight,
              ),
            ],
          ),
        );
        if (!compact) {
          return canvas;
        }
        // Pinch to zoom the preview (and its handles) without changing the
        // normalized crop rect, so the PNG result contract stays identical.
        return InteractiveViewer(
          key: const Key('crop-zoom'),
          minScale: 1,
          maxScale: 4,
          boundaryMargin: const EdgeInsets.all(120),
          clipBehavior: Clip.hardEdge,
          child: canvas,
        );
      },
    );
  }
}

class _CropOverlayPainter extends CustomPainter {
  const _CropOverlayPainter({required this.cropRect});

  final Rect cropRect;

  @override
  void paint(Canvas canvas, Size size) {
    final outside = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()..addRect(cropRect),
    );
    canvas.drawPath(
      outside,
      Paint()..color = Colors.black.withValues(alpha: 0.45),
    );
    canvas.drawRect(
      cropRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white,
    );
    final grid = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.white.withValues(alpha: 0.55);
    for (var i = 1; i <= 2; i++) {
      final x = cropRect.left + cropRect.width * i / 3;
      final y = cropRect.top + cropRect.height * i / 3;
      canvas.drawLine(
        Offset(x, cropRect.top),
        Offset(x, cropRect.bottom),
        grid,
      );
      canvas.drawLine(
        Offset(cropRect.left, y),
        Offset(cropRect.right, y),
        grid,
      );
    }
  }

  @override
  bool shouldRepaint(_CropOverlayPainter oldDelegate) =>
      oldDelegate.cropRect != cropRect;
}
