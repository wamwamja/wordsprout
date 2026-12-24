import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/core_client.dart';
import '../models/models.dart';
import '../services/illustration_service.dart';
import '../services/media_service.dart';
import '../services/platform_service.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/common.dart';
import '../widgets/emoji_picker.dart';
import '../widgets/image_crop_dialog.dart';
import '../widgets/image_source_sheet.dart';
import '../widgets/layout.dart';
import 'parent/parent_screen.dart';

/// Create or edit a card, or complete an inbox draft.
///
/// The same form serves three modes:
///  * new card (no [existing], no [draft]),
///  * edit card ([existing] set),
///  * inbox draft ([draft] set) which can be saved back as a draft or
///    converted into a real card.
class CardEditScreen extends StatefulWidget {
  const CardEditScreen({
    super.key,
    required this.profile,
    this.group,
    this.existing,
    this.draft,
    this.illustrationGenerator,
  });

  final Profile profile;
  final Group? group;
  final WordCard? existing;
  final InboxDraft? draft;

  /// Tests inject a fake generator; the app uses the native credential store.
  final IllustrationGenerator? illustrationGenerator;

  @override
  State<CardEditScreen> createState() => _CardEditScreenState();
}

class _CardEditScreenState extends State<CardEditScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _term;
  late final TextEditingController _meaning;
  late final TextEditingController _reading;
  late final TextEditingController _example;
  late final TextEditingController _source;
  late final TextEditingController _note;
  final _termFocus = FocusNode();
  final _moreController = ExpansionTileController();

  late InboxDraft? _savedDraft = widget.draft;
  late String? _groupId;
  List<Group> _groups = const [];
  bool _groupsLoaded = false;

  String _emoji = '';
  String? _newImagePath;

  /// 320px thumbnail temp file for `_newImagePath` (10.5). Optional: if the
  /// adapter cannot decode the image we still save the full picture.
  String? _imageThumbPath;
  bool _removeImage = false;
  String? _newAudioPath;
  bool _removeAudio = false;
  bool _recording = false;
  bool _saving = false;
  bool _allowPop = false;
  String? _initialSnapshot;
  bool _prepareImage = false;
  bool _moreExpanded = false;
  bool _lookupLoading = false;
  String? _error;
  Timer? _recordTimer;

  late IllustrationGenerator _illustrationGenerator;
  bool _generatorReady = false;
  bool _generating = false;
  String? _generatedImagePath;
  String _generatedCaption = '';
  String? _generationError;
  IllustrationErrorKind? _generationErrorKind;
  int _generationElapsed = 0;
  int _generationToken = 0;
  Timer? _generationTimer;
  String _lastDescription = '';

  WordCard? get _existing => widget.existing;
  bool get _isEdit => _existing != null;
  bool get _isDraft => widget.draft != null;

  String? get _storedImagePath =>
      _savedDraft?.imageAbsolutePath ?? _existing?.imageAbsolutePath;
  String? get _storedAudioPath =>
      _savedDraft?.audioAbsolutePath ?? _existing?.audioAbsolutePath;
  bool get _storedImageMissing =>
      _savedDraft?.imageMissing ?? _existing?.imageMissing ?? false;
  bool get _storedAudioMissing =>
      _savedDraft?.audioMissing ?? _existing?.audioMissing ?? false;

  String? get _groupLabel {
    final id = _groupId ?? widget.group?.id;
    if (id == null) {
      return '未选择分组';
    }
    for (final group in _groups) {
      if (group.id == id) {
        return group.name;
      }
    }
    return widget.group?.name ?? '未选择分组';
  }

  @override
  void initState() {
    super.initState();
    final draft = widget.draft;
    final existing = widget.existing;
    _term = TextEditingController(text: draft?.term ?? existing?.term ?? '');
    _meaning = TextEditingController(
      text: draft?.meaningZh ?? existing?.meaningZh ?? '',
    );
    _reading = TextEditingController(
      text: draft?.reading ?? existing?.reading ?? '',
    );
    _example = TextEditingController(
      text: draft?.example ?? existing?.example ?? '',
    );
    _source = TextEditingController(
      text: draft?.source ?? existing?.source ?? '',
    );
    _note = TextEditingController(text: draft?.note ?? existing?.note ?? '');
    _emoji = draft?.imageEmoji ?? existing?.imageEmoji ?? '';
    _groupId = draft?.groupId ?? widget.group?.id ?? existing?.groupId;
    _initialSnapshot = _snapshot();
    _moreExpanded = existing != null
        ? (existing.reading.isNotEmpty ||
              existing.example.isNotEmpty ||
              existing.source.isNotEmpty ||
              existing.note.isNotEmpty)
        : (draft != null &&
              (draft.reading.isNotEmpty ||
                  draft.example.isNotEmpty ||
                  draft.source.isNotEmpty ||
                  draft.note.isNotEmpty));
    if (!_isEdit && !_isDraft) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _termFocus.requestFocus();
        }
      });
    }
  }

  AppState? _editingApp;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_editingApp == null) {
      _editingApp = AppScope.of(context);
      _editingApp!.beginLocalEditing();
    }
    final state = AppScope.of(context);
    if (!_generatorReady) {
      _generatorReady = true;
      _illustrationGenerator =
          widget.illustrationGenerator ??
          ImageGenerationService(client: state.client);
    }
    if (_groupsLoaded) {
      return;
    }
    _groupsLoaded = true;
    try {
      _groups = state.client
          .listGroups(widget.profile.id)
          .map((summary) => summary.group)
          .where((group) => !group.isArchived)
          .toList();
    } catch (_) {
      _groups = state.activeGroups;
    }
    if (_groupId != null && !_groups.any((group) => group.id == _groupId)) {
      _groupId = null;
    }
  }

  @override
  void dispose() {
    _editingApp?.endLocalEditing();
    _recordTimer?.cancel();
    _generationTimer?.cancel();
    if (_generating) {
      unawaited(_illustrationGenerator.cancel());
    }
    if (_recording) {
      PlatformService.stopRecording();
    }
    final temporaryImage = _newImagePath;
    if (temporaryImage != null) {
      unawaited(_deleteTemporaryImage(temporaryImage));
    }
    final temporaryThumb = _imageThumbPath;
    if (temporaryThumb != null) {
      unawaited(_deleteTemporaryImage(temporaryThumb));
    }
    final generatedImage = _generatedImagePath;
    if (generatedImage != null) {
      unawaited(_deleteTemporaryImage(generatedImage));
    }
    final temporaryAudio = _newAudioPath;
    if (temporaryAudio != null) {
      unawaited(_deleteTemporaryFile(temporaryAudio));
    }
    _term.dispose();
    _meaning.dispose();
    _reading.dispose();
    _example.dispose();
    _source.dispose();
    _note.dispose();
    _termFocus.dispose();
    _moreController.dispose();
    super.dispose();
  }

  bool get _hasImage {
    if (_emoji.isNotEmpty) {
      return true;
    }
    if (_newImagePath != null) {
      return true;
    }
    if (_removeImage) {
      return false;
    }
    return _storedImagePath != null;
  }

  String? get _previewImage {
    if (_newImagePath != null) {
      return _newImagePath;
    }
    if (_removeImage) {
      return null;
    }
    return _storedImagePath;
  }

  Future<void> _pickEmoji() async {
    final emoji = await EmojiPickerSheet.show(context, selected: _emoji);
    if (emoji == null) {
      return;
    }
    final previous = _newImagePath;
    setState(() {
      _emoji = emoji;
      _newImagePath = null;
      _removeImage = true;
    });
    if (previous != null) {
      unawaited(_deleteTemporaryImage(previous));
    }
  }

  Future<String?> _thumbnailFor(String imagePath) async {
    try {
      return await MediaService.prepareThumbnail(imagePath);
    } catch (_) {
      return null;
    }
  }

  Future<void> _refreshThumbnail(String imagePath) async {
    final thumb = await _thumbnailFor(imagePath);
    if (!mounted || _newImagePath != imagePath) {
      if (thumb != null) {
        unawaited(_deleteTemporaryImage(thumb));
      }
      return;
    }
    final previous = _imageThumbPath;
    setState(() => _imageThumbPath = thumb);
    if (previous != null && previous != thumb) {
      unawaited(_deleteTemporaryImage(previous));
    }
  }

  Future<void> _pickImage() async {
    final path = await PlatformService.pickImage();
    if (path == null) {
      return;
    }
    setState(() {
      _prepareImage = true;
      _error = null;
    });
    try {
      final prepared = await MediaService.prepareImage(path);
      final thumb = await _thumbnailFor(prepared);
      final previous = _newImagePath;
      final previousThumb = _imageThumbPath;
      setState(() {
        _newImagePath = prepared;
        _imageThumbPath = thumb;
        _emoji = '';
        _removeImage = false;
      });
      if (previous != null && previous != prepared) {
        unawaited(_deleteTemporaryImage(previous));
      }
      if (previousThumb != null && previousThumb != thumb) {
        unawaited(_deleteTemporaryImage(previousThumb));
      }
    } catch (error) {
      setState(() => _error = error.toString());
    } finally {
      setState(() => _prepareImage = false);
    }
  }

  void _removeImageNow() {
    final previous = _newImagePath;
    final previousThumb = _imageThumbPath;
    setState(() {
      _newImagePath = null;
      _imageThumbPath = null;
      _emoji = '';
      _removeImage = true;
    });
    if (previous != null) {
      unawaited(_deleteTemporaryImage(previous));
    }
    if (previousThumb != null) {
      unawaited(_deleteTemporaryImage(previousThumb));
    }
  }

  Future<void> _deleteTemporaryFile(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Future<void> _deleteTemporaryImage(String path) async {
    final file = File(path);
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
    final parent = file.parent;
    if (parent.path.contains('wordsprout_img')) {
      try {
        await parent.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Reads an image from the platform pasteboard, validates it, shows the crop
  /// preview and only then replaces the current form image.
  Future<void> _pasteScreenshot() async {
    if (_prepareImage) {
      return;
    }
    final clipboardPath = await PlatformService.readClipboardImage();
    if (!mounted) {
      return;
    }
    if (clipboardPath == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('剪贴板里没有图片或截图')));
      return;
    }
    await _importExternalImage(
      clipboardPath,
      crop: true,
      readError: '这张图片无法读取，请重新复制截图',
    );
  }

  /// Takes a photo with the system camera on Android, then runs the same
  /// crop/replace flow as a pasted screenshot (plan 4.4: 拍完进入现有裁剪).
  Future<void> _takePhoto() async {
    if (_prepareImage) {
      return;
    }
    if (PlatformService.capabilities['takePhoto'] != true) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('当前设备不支持拍照')));
      return;
    }
    final path = await PlatformService.takePhoto();
    if (!mounted) {
      return;
    }
    if (path == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('没有拍照，或无法打开系统相机')));
      return;
    }
    await _importExternalImage(path, crop: true, readError: '这张照片无法读取，请重新拍照');
  }

  /// Phone-only source chooser. Desktop keeps its existing inline actions.
  Future<void> _openImageSourceSheet() async {
    if (_prepareImage) {
      return;
    }
    final action = await ImageSourceSheet.show(context, busy: _prepareImage);
    if (action == null || !mounted) {
      return;
    }
    switch (action) {
      case ImageSourceAction.gallery:
        await _pickImage();
      case ImageSourceAction.camera:
        await _takePhoto();
      case ImageSourceAction.clipboard:
        await _pasteScreenshot();
      case ImageSourceAction.illustration:
        await _generateIllustration();
    }
  }

  /// Prepares a temporary file handed over by the platform (clipboard or
  /// camera), optionally crops it, and installs it into the form.
  Future<void> _importExternalImage(
    String sourcePath, {
    required bool crop,
    required String readError,
  }) async {
    if (_prepareImage) {
      await _deleteTemporaryImage(sourcePath);
      return;
    }
    setState(() {
      _prepareImage = true;
      _error = null;
    });
    String? prepared;
    String? nextPath;
    String? installed;
    try {
      try {
        prepared = await MediaService.prepareImage(sourcePath);
      } finally {
        await _deleteTemporaryImage(sourcePath);
      }
      nextPath = prepared;
      if (!mounted) {
        await _deleteTemporaryImage(prepared);
        return;
      }
      if (crop) {
        final cropped = await ImageCropDialog.show(
          context,
          sourcePath: prepared,
          readError: readError,
        );
        if (!mounted) {
          if (cropped != null) {
            await _deleteTemporaryImage(cropped);
          }
          await _deleteTemporaryImage(prepared);
          return;
        }
        if (cropped == null) {
          await _deleteTemporaryImage(prepared);
          return;
        }
        nextPath = cropped;
      }
      final chosen = nextPath;
      if (!mounted) {
        await _deleteTemporaryImage(chosen);
        return;
      }
      if (_hasImage) {
        final replace = await _confirmReplaceImage(
          '新截图会替换当前的图片或表情。取消时原图和已填写的字段都会保留。',
        );
        if (replace != true) {
          await _deleteTemporaryImage(chosen);
          return;
        }
      }
      if (!mounted) {
        await _deleteTemporaryImage(chosen);
        return;
      }
      final thumb = await _thumbnailFor(chosen);
      final previous = _newImagePath;
      final previousThumb = _imageThumbPath;
      setState(() {
        _newImagePath = chosen;
        _imageThumbPath = thumb;
        installed = chosen;
        _emoji = '';
        _removeImage = false;
      });
      if (previous != null && previous != chosen) {
        await _deleteTemporaryImage(previous);
      }
      if (previousThumb != null && previousThumb != thumb) {
        await _deleteTemporaryImage(previousThumb);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (installed == null) {
        final chosen = nextPath;
        if (chosen != null && chosen != prepared) {
          await _deleteTemporaryImage(chosen);
        }
        if (prepared != null) {
          await _deleteTemporaryImage(prepared);
        }
      }
      if (mounted) {
        setState(() => _prepareImage = false);
      }
    }
  }

  /// Shared confirm/cancel panel: bottom sheet on phones, the existing
  /// AlertDialog on desktop (so desktop tests and copy stay unchanged).
  Future<bool?> _confirmPanel({
    required String title,
    required String message,
    required String cancelLabel,
    required String confirmLabel,
  }) {
    if (!context.isCompact) {
      return showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(cancelLabel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(confirmLabel),
            ),
          ],
        ),
      );
    }
    return showSproutPanel<bool>(
      context: context,
      title: title,
      builder: (sheetContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  style: _panelButtonStyle,
                  onPressed: () => Navigator.of(sheetContext).pop(false),
                  child: Text(cancelLabel),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  style: _panelButtonStyle,
                  onPressed: () => Navigator.of(sheetContext).pop(true),
                  child: Text(confirmLabel),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<bool?> _confirmReplaceImage(String message) => _confirmPanel(
    title: '替换已有图片？',
    message: message,
    cancelLabel: '保留原图',
    confirmLabel: '替换',
  );

  /// One-button notice panel used by lookup failures and setup hints.
  Future<void> _showMessagePanel({
    required String title,
    required String message,
    required String buttonLabel,
  }) {
    if (!context.isCompact) {
      return showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(buttonLabel),
            ),
          ],
        ),
      );
    }
    return showSproutPanel<void>(
      context: context,
      title: title,
      builder: (sheetContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message),
          const SizedBox(height: 18),
          FilledButton(
            style: _panelButtonStyle,
            onPressed: () => Navigator.of(sheetContext).pop(),
            child: Text(buttonLabel),
          ),
        ],
      ),
    );
  }

  ButtonStyle get _panelButtonStyle => ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size.fromHeight(sproutMinTouch)),
  );

  Future<String?> _askIllustrationDescription(String term) {
    final meaning = _meaning.text.trim();
    if (!context.isCompact) {
      return showDialog<String>(
        context: context,
        builder: (_) => _IllustrationRequestDialog(
          term: term,
          meaning: meaning,
          initialDescription: _lastDescription,
        ),
      );
    }
    return showSproutPanel<String>(
      context: context,
      title: '生成配图',
      builder: (sheetContext) => _IllustrationRequestPanel(
        term: term,
        meaning: meaning,
        initialDescription: _lastDescription,
      ),
    );
  }

  Future<_LookupChoice?> _askLookupChoice(DictionaryLookup lookup) {
    final reverse = lookup.isReverse;
    final fillReading = _reading.text.trim().isEmpty;
    if (!context.isCompact) {
      return showDialog<_LookupChoice>(
        context: context,
        builder: (_) =>
            _LookupDialog(lookup: lookup, fillReadingByDefault: fillReading),
      );
    }
    return showSproutPanel<_LookupChoice>(
      context: context,
      title: reverse ? '反查：${lookup.query}' : '查词：${lookup.query}',
      builder: (sheetContext) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _LookupBody(
            lookup: lookup,
            fillReadingByDefault: fillReading,
            onChoose: (choice) => Navigator.of(sheetContext).pop(choice),
          ),
          const SizedBox(height: 8),
          TextButton(
            style: _panelButtonStyle,
            onPressed: () => Navigator.of(sheetContext).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Future<void> _openIllustrationSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            const ParentScreen(initialSection: ParentSection.illustration),
      ),
    );
  }

  Future<void> _showIllustrationSetupHelp(String message) async {
    if (!mounted) {
      return;
    }
    final go = await _confirmPanel(
      title: '还没有配置生成配图',
      message: '$message\n\n${PlatformService.illustrationKeyPrivacy}',
      cancelLabel: '稍后再说',
      confirmLabel: '去设置',
    );
    if (go == true && mounted) {
      await _openIllustrationSettings();
    }
  }

  /// Asks for an optional scene description, then starts the request without
  /// blocking the form: the user can keep typing while the picture renders.
  Future<void> _generateIllustration() async {
    if (_prepareImage || _generating) {
      return;
    }
    final term = _term.text.trim();
    if (term.isEmpty) {
      setState(() => _error = '先在「英语单词」里输入要配图的那个词');
      _termFocus.requestFocus();
      return;
    }
    setState(() => _error = null);
    final readiness = await _illustrationGenerator.readiness();
    if (!mounted) {
      return;
    }
    if (!readiness.ready) {
      setState(() => _error = readiness.message);
      await _showIllustrationSetupHelp(readiness.message);
      return;
    }
    final description = await _askIllustrationDescription(term);
    if (description == null || !mounted) {
      return;
    }
    _lastDescription = description;
    await _startGeneration(description);
  }

  Future<void> _startGeneration(String description) async {
    if (_generating) {
      return;
    }
    final term = _term.text.trim();
    final meaning = _meaning.text.trim();
    final token = ++_generationToken;
    _generationTimer?.cancel();
    setState(() {
      _generating = true;
      _generationError = null;
      _generationErrorKind = null;
      _generationElapsed = 0;
    });
    _generationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _generating) {
        setState(() => _generationElapsed++);
      }
    });
    try {
      final generated = await _illustrationGenerator.generate(
        IllustrationRequest(
          term: term,
          meaningZh: meaning,
          description: description,
        ),
      );
      if (!mounted || token != _generationToken) {
        await _deleteTemporaryImage(generated.path);
        return;
      }
      final previous = _generatedImagePath;
      setState(() {
        _generatedImagePath = generated.path;
        _generatedCaption = generated.meaningZh.isEmpty
            ? '按「${generated.term}」生成'
            : '按「${generated.term} · ${generated.meaningZh}」生成';
      });
      if (previous != null && previous != generated.path) {
        await _deleteTemporaryImage(previous);
      }
    } on IllustrationException catch (error) {
      if (!mounted || token != _generationToken || error.isCancelled) {
        return;
      }
      setState(() {
        _generationError = error.message;
        _generationErrorKind = error.kind;
      });
    } catch (error) {
      if (!mounted || token != _generationToken) {
        return;
      }
      setState(() {
        _generationError = '生成配图失败：$error';
        _generationErrorKind = IllustrationErrorKind.other;
      });
    } finally {
      if (mounted && token == _generationToken) {
        _generationTimer?.cancel();
        _generationTimer = null;
        setState(() => _generating = false);
      }
    }
  }

  Future<void> _cancelGeneration() async {
    _generationToken++;
    _generationTimer?.cancel();
    _generationTimer = null;
    if (mounted) {
      setState(() {
        _generating = false;
        _generationElapsed = 0;
      });
    }
    await _illustrationGenerator.cancel();
  }

  Future<void> _useGeneratedImage() async {
    final path = _generatedImagePath;
    if (path == null) {
      return;
    }
    if (_hasImage) {
      final replace = await _confirmReplaceImage(
        '生成的图片会替换当前的图片或表情。取消时原图和已填写的内容都会保留。',
      );
      if (replace != true || !mounted) {
        return;
      }
    }
    final previous = _newImagePath;
    final previousThumb = _imageThumbPath;
    setState(() {
      _newImagePath = path;
      // The 320px thumbnail is prepared in the background so "use this image"
      // stays instant; the draft simply omits it if the user saves first.
      _imageThumbPath = null;
      _generatedImagePath = null;
      _generationError = null;
      _emoji = '';
      _removeImage = false;
    });
    if (previous != null && previous != path) {
      await _deleteTemporaryImage(previous);
    }
    if (previousThumb != null) {
      await _deleteTemporaryImage(previousThumb);
    }
    unawaited(_refreshThumbnail(path));
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('已放入表单。点「保存」后才会替换卡片图片。')));
  }

  Future<void> _cropGeneratedImage() async {
    final path = _generatedImagePath;
    if (path == null || _generating) {
      return;
    }
    final cropped = await ImageCropDialog.show(
      context,
      sourcePath: path,
      title: '预览并裁剪生成的配图',
      hint: '拖动白色边角调整裁剪范围，拖动中间移动。取消时保留原图。',
      readError: '这张生成的图片无法读取，请重新生成',
    );
    if (cropped == null || !mounted) {
      return;
    }
    if (cropped == path) {
      return;
    }
    final previous = _generatedImagePath;
    setState(() => _generatedImagePath = cropped);
    if (previous != null && previous != cropped) {
      await _deleteTemporaryImage(previous);
    }
  }

  Future<void> _regenerateIllustration() async {
    if (_generating) {
      return;
    }
    final term = _term.text.trim();
    if (term.isEmpty) {
      setState(() => _error = '先在「英语单词」里输入要配图的那个词');
      _termFocus.requestFocus();
      return;
    }
    final description = await _askIllustrationDescription(term);
    if (description == null || !mounted) {
      return;
    }
    _lastDescription = description;
    await _startGeneration(description);
  }

  Future<void> _discardGeneratedImage() async {
    final path = _generatedImagePath;
    setState(() {
      _generatedImagePath = null;
      _generationError = null;
      _generationErrorKind = null;
    });
    if (path != null) {
      await _deleteTemporaryImage(path);
    }
  }

  Future<void> _toggleRecording() async {
    if (_recording) {
      _recordTimer?.cancel();
      final path = await PlatformService.stopRecording();
      setState(() {
        _recording = false;
        if (path != null) {
          _newAudioPath = path;
          _removeAudio = false;
        }
      });
      return;
    }
    final started = await PlatformService.startRecording();
    if (!started) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('无法开始录音。请在系统设置中允许词芽使用麦克风。')),
        );
      }
      return;
    }
    setState(() {
      _recording = true;
      _error = null;
    });
    _recordTimer = Timer(const Duration(seconds: 10), () {
      if (mounted && _recording) {
        _stopRecordingAutomatically();
      }
    });
  }

  Future<void> _stopRecordingAutomatically() async {
    _recordTimer?.cancel();
    final path = await PlatformService.stopRecording();
    if (!mounted) {
      return;
    }
    setState(() {
      _recording = false;
      if (path != null) {
        _newAudioPath = path;
        _removeAudio = false;
      }
    });
  }

  String? get _audioToPlay {
    if (_newAudioPath != null) {
      return _newAudioPath;
    }
    if (_removeAudio) {
      return null;
    }
    return _storedAudioPath;
  }

  Future<void> _lookup() async {
    final word = _term.text.trim();
    if (word.isEmpty) {
      setState(() => _error = '先输入要查的英文单词或中文');
      _termFocus.requestFocus();
      return;
    }
    setState(() {
      _lookupLoading = true;
      _error = null;
    });
    try {
      final lookup = AppScope.of(context).client.lookupWord(word);
      if (!mounted) {
        return;
      }
      setState(() => _lookupLoading = false);
      if (!lookup.available) {
        await _showLookupUnavailable(lookup);
        return;
      }
      if (lookup.entries.isEmpty) {
        await _showLookupMissing(lookup);
        return;
      }
      final choice = await _askLookupChoice(lookup);
      if (choice == null || !mounted) {
        return;
      }
      await _applyLookupChoice(choice);
    } on CoreException catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '查词失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _lookupLoading = false);
      }
    }
  }

  Future<void> _applyLookupChoice(_LookupChoice choice) async {
    final currentMeaning = _meaning.text.trim();
    if (currentMeaning.isNotEmpty && currentMeaning != choice.meaning) {
      final replace = await _confirmPanel(
        title: '替换已有释义？',
        message:
            '当前释义是「$currentMeaning」。\n'
            '要用「${choice.meaning}」替换吗？',
        cancelLabel: '保留',
        confirmLabel: '替换',
      );
      if (replace != true || !mounted) {
        return;
      }
    }
    final currentReading = _reading.text.trim();
    var replaceReading = choice.fillReading && choice.phonetic.isNotEmpty;
    if (replaceReading &&
        currentReading.isNotEmpty &&
        currentReading != choice.phonetic) {
      final confirmed = await _confirmPanel(
        title: '替换已有音标？',
        message:
            '当前音标是「$currentReading」。\n'
            '要用「${choice.phonetic}」替换吗？',
        cancelLabel: '保留',
        confirmLabel: '替换',
      );
      replaceReading = confirmed == true;
      if (!mounted) {
        return;
      }
    }
    setState(() {
      if (choice.word != null) {
        _term.text = choice.word!;
      }
      _meaning.text = choice.meaning;
      if (replaceReading) {
        _reading.text = choice.phonetic;
        _moreExpanded = true;
      }
    });
    if (replaceReading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _moreController.expand();
        }
      });
    }
  }

  Future<void> _showLookupUnavailable(DictionaryLookup lookup) {
    return _showMessagePanel(
      title: '词典暂时打不开',
      message:
          '${lookup.reason.isEmpty ? '找不到离线词典文件。' : lookup.reason}\n\n'
          '仍然可以照常手填释义或选择图片。',
      buttonLabel: '继续手填',
    );
  }

  Future<void> _showLookupMissing(DictionaryLookup lookup) {
    final reverse = lookup.isReverse;
    return _showMessagePanel(
      title: reverse ? '没有找到「${lookup.query}」对应的英文词' : '没有找到 `${lookup.query}`',
      message: reverse
          ? '可以换一个更常用的说法，或直接在「英语单词」里手填。'
          : '离线词典只做精确查词。可以试试原形、换一种拼写、输入中文反查，或直接手填。',
      buttonLabel: '好',
    );
  }

  CardDraft _cardDraft(String groupId) {
    final keepImage =
        _isEdit &&
        _existing!.imagePath != null &&
        _newImagePath == null &&
        _emoji.isEmpty &&
        !_removeImage;
    final keepAudio =
        _isEdit &&
        _existing!.audioPath != null &&
        _newAudioPath == null &&
        !_removeAudio;
    return CardDraft(
      groupId: groupId,
      term: _term.text.trim(),
      reading: _reading.text.trim(),
      meaningZh: _meaning.text.trim(),
      imageEmoji: _emoji,
      imageSourcePath: _newImagePath,
      imageThumbSourcePath: _imageThumbPath,
      audioSourcePath: _newAudioPath,
      keepExistingImage: keepImage,
      keepExistingAudio: keepAudio,
      example: _example.text.trim(),
      source: _source.text.trim(),
      note: _note.text.trim(),
    );
  }

  InboxDraftInput _inboxInput() {
    final stored = _savedDraft;
    final keepImage =
        _isDraft &&
        stored?.imageAbsolutePath != null &&
        _newImagePath == null &&
        _emoji.isEmpty &&
        !_removeImage;
    final keepAudio =
        _isDraft &&
        stored?.audioAbsolutePath != null &&
        _newAudioPath == null &&
        !_removeAudio;
    return InboxDraftInput(
      draftId: _isDraft ? stored?.id : null,
      groupId: _groupId,
      term: _term.text.trim(),
      reading: _reading.text.trim(),
      meaningZh: _meaning.text.trim(),
      imageEmoji: _emoji,
      imageSourcePath: _newImagePath,
      audioSourcePath: _newAudioPath,
      keepExistingImage: keepImage,
      keepExistingAudio: keepAudio,
      example: _example.text.trim(),
      source: _source.text.trim(),
      note: _note.text.trim(),
    );
  }

  /// Deletes the temporary copies handed to the core and forgets them so
  /// dispose() does not touch files that are now owned by the data directory.
  Future<void> _releaseTemporaryMedia() async {
    final image = _newImagePath;
    if (image != null && image != _storedImagePath) {
      await _deleteTemporaryImage(image);
    }
    final audio = _newAudioPath;
    if (audio != null) {
      await _deleteTemporaryFile(audio);
    }
  }

  Future<bool> _save({required bool another}) async {
    if (!_formKey.currentState!.validate()) {
      return false;
    }
    final groupId = widget.group?.id;
    if (groupId == null) {
      setState(() => _error = '请先选择分组，再保存卡片');
      return false;
    }
    if (_meaning.text.trim().isEmpty && !_hasImage) {
      setState(() => _error = '请填写中文释义，或选择一张图片/表情');
      return false;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final state = AppScope.of(context);
    final client = state.client;
    try {
      final draft = _cardDraft(groupId);
      final card = _isEdit
          ? client.updateCard(widget.profile.id, _existing!.id, draft)
          : client.addCard(widget.profile.id, draft);
      if (!mounted) {
        return true;
      }
      // Clean-up is best effort and must not delay the save result.
      unawaited(_releaseTemporaryMedia());
      if (!mounted) {
        return true;
      }
      await state.refreshAfterCardChange();
      if (!mounted) {
        return true;
      }
      if (another && !_isEdit) {
        _resetForm();
        setState(() {
          _saving = false;
          _error = null;
        });
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('已种下 `${card.term}`，继续记下一个。')));
        _termFocus.requestFocus();
        return false;
      }
      _popPage(CardEditResult.card(card));
      return true;
    } on CoreException catch (error) {
      if (error.isDuplicate) {
        final opened = await _handleDuplicate(error);
        if (opened != null && mounted) {
          _popPage(CardEditResult.card(opened));
          return true;
        }
      }
      setState(() => _error = error.toString());
    } catch (error) {
      setState(() => _error = error.toString());
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
    return false;
  }

  /// Persists the current form as an inbox draft. When [thenConvert] is true
  /// the draft is saved first (so an import of new media is durable) and then
  /// converted into a card; a failed conversion leaves the draft intact.
  Future<void> _saveDraft({bool thenConvert = false}) async {
    if (_saving) {
      return;
    }
    if (!_formKey.currentState!.validate()) {
      return;
    }
    if (thenConvert) {
      if (_groupId == null) {
        setState(() => _error = '请先选择目标分组，再保存为卡片');
        return;
      }
      if (_meaning.text.trim().isEmpty && !_hasImage) {
        setState(() => _error = '请填写中文释义，或选择一张图片/表情');
        return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final state = AppScope.of(context);
    final client = state.client;
    var persisted = false;
    try {
      final saved = client.saveInboxDraft(widget.profile.id, _inboxInput());
      persisted = true;
      if (!mounted) {
        return;
      }
      unawaited(_releaseTemporaryMedia());
      if (!mounted) {
        return;
      }
      setState(() {
        _savedDraft = saved;
        _newImagePath = null;
        _imageThumbPath = null;
        _newAudioPath = null;
        _removeImage = false;
        _removeAudio = false;
      });
      await state.refreshInbox();
      if (!mounted) {
        return;
      }
      if (!thenConvert) {
        _popPage(CardEditResult.savedDraft(saved));
        return;
      }
      final groupId = _groupId!;
      setState(() => _saving = true);
      final card = client.convertInboxDraft(
        widget.profile.id,
        saved.id,
        groupId,
      );
      if (!mounted) {
        return;
      }
      await state.refreshAfterCardChange();
      if (!mounted) {
        return;
      }
      _popPage(CardEditResult.card(card));
    } on CoreException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        if (error.isDuplicate && persisted) {
          _error = '目标分组里已经有「${_term.text.trim()}」了，草稿和媒体都还在收件箱，可以换个分组再试。';
        } else {
          _error = error.toString();
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = error.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  void _resetForm() {
    final generated = _generatedImagePath;
    final wasGenerating = _generating;
    _generationToken++;
    _generationTimer?.cancel();
    _generationTimer = null;
    if (wasGenerating) {
      unawaited(_illustrationGenerator.cancel());
    }
    _term.clear();
    _meaning.clear();
    _reading.clear();
    _example.clear();
    _source.clear();
    _note.clear();
    setState(() {
      _emoji = '';
      _newImagePath = null;
      _imageThumbPath = null;
      _removeImage = false;
      _newAudioPath = null;
      _removeAudio = false;
      _moreExpanded = false;
      _generating = false;
      _generatedImagePath = null;
      _generatedCaption = '';
      _generationError = null;
      _generationErrorKind = null;
      _generationElapsed = 0;
      _lastDescription = '';
    });
    if (generated != null) {
      unawaited(_deleteTemporaryImage(generated));
    }
  }

  Future<WordCard?> _handleDuplicate(CoreException error) async {
    if (error.detail.isEmpty) {
      return null;
    }
    final open = await _confirmPanel(
      title: '这个单词已经在分组里了',
      message: '${error.message}\n\n要打开已有那条吗？',
      cancelLabel: '留在这里',
      confirmLabel: '打开已有词',
    );
    if (open != true || !mounted) {
      return null;
    }
    return AppScope.of(context).client.getCard(widget.profile.id, error.detail);
  }

  String _snapshot() => <String>[
        _term.text,
        _meaning.text,
        _reading.text,
        _example.text,
        _source.text,
        _note.text,
        _emoji,
        _groupId ?? '',
        _newImagePath ?? '',
        _newAudioPath ?? '',
        _generatedImagePath ?? '',
        '$_removeImage',
        '$_removeAudio',
      ].join('\u0000');

  bool get _dirty => _initialSnapshot != null && _snapshot() != _initialSnapshot;

  /// Pops after letting PopScope's `canPop` update reach the route.
  void _popPage([CardEditResult? result]) {
    _allowPop = true;
    if (mounted) {
      setState(() {});
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop(result);
    });
  }

  Future<void> _confirmClose() async {
    if (_saving) {
      return;
    }
    if (!_dirty) {
      _popPage();
      return;
    }
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃这张卡？'),
        content: const Text('填写的内容还没有保存，返回后会丢失。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('放弃'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) {
      _popPage();
    }
  }

  @override
  Widget build(BuildContext context) {
    final existing = _existing;
    final compact = context.isCompact;
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) {
          _confirmClose();
        }
      },
      child: Scaffold(
      appBar: AppBar(
        leading: IconButton(
          onPressed: _saving ? null : _confirmClose,
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        title: Text(_isDraft ? '补全生词' : (_isEdit ? '编辑记忆' : '记一个')),
        actions: [
          // Phones use the sticky bottom save bar instead (plan 4.4).
          if (!_isDraft && !compact)
            Padding(
              padding: const EdgeInsets.only(right: 14),
              child: FilledButton(
                onPressed: _saving ? null : () => _save(another: false),
                child: const Text('保存'),
              ),
            ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: compact
              ? const EdgeInsets.fromLTRB(16, 8, 16, 28)
              : const EdgeInsets.fromLTRB(24, 8, 24, 40),
          keyboardDismissBehavior: compact
              ? ScrollViewKeyboardDismissBehavior.onDrag
              : ScrollViewKeyboardDismissBehavior.manual,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Form(
              key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_isDraft) ...[
                    _groupSelector(context),
                  ] else
                    Row(
                      children: [
                        const Icon(
                          Icons.folder_outlined,
                          size: 18,
                          color: SproutColors.inkSoft,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${widget.profile.name} › ${widget.group?.name ?? _groupLabel}',
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(height: 18),
                  if (compact)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _termField(),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: _lookupButton(),
                        ),
                      ],
                    )
                  else
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: _termField()),
                        const SizedBox(width: 12),
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: _lookupButton(),
                        ),
                      ],
                    ),
                  const SizedBox(height: 16),
                  TextFormField(
                    contextMenuBuilder: sproutTextSelectionMenu,
                    controller: _meaning,
                    maxLength: 500,
                    maxLines: 2,
                    minLines: 1,
                    decoration: const InputDecoration(
                      labelText: '中文释义',
                      hintText: '企鹅',
                      counterText: '',
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 18),
                  _imageSection(context),
                  const SizedBox(height: 18),
                  _audioSection(context),
                  const SizedBox(height: 18),
                  Theme(
                    data: Theme.of(context)
                        .copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      controller: _moreController,
                      initiallyExpanded: _moreExpanded,
                      tilePadding: EdgeInsets.zero,
                      childrenPadding: const EdgeInsets.only(top: 4),
                      title: Text(
                        '更多信息',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      subtitle: const Text('音标、例句、来源、备注都可以之后再补'),
                      onExpansionChanged: (value) =>
                          setState(() => _moreExpanded = value),
                      children: [
                        TextFormField(
                          contextMenuBuilder: sproutTextSelectionMenu,
                          controller: _reading,
                          maxLength: 100,
                          decoration: const InputDecoration(
                            labelText: '音标 / 读音提示',
                            hintText: "/ˈpeŋ.ɡwɪn/",
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          contextMenuBuilder: sproutTextSelectionMenu,
                          controller: _example,
                          maxLength: 500,
                          decoration: const InputDecoration(
                            labelText: '例句',
                            hintText: 'The penguin can swim.',
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          contextMenuBuilder: sproutTextSelectionMenu,
                          controller: _source,
                          maxLength: 200,
                          decoration: const InputDecoration(
                            labelText: '来源',
                            hintText: '绘本《...》 / 课本 Unit 3',
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextFormField(
                          contextMenuBuilder: sproutTextSelectionMenu,
                          controller: _note,
                          maxLength: 1000,
                          maxLines: 3,
                          decoration: const InputDecoration(
                            labelText: '备注',
                            hintText: '给家长或自己的提示',
                            counterText: '',
                            alignLabelWithHint: true,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 14),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFEFEA),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.info_outline_rounded,
                            color: SproutColors.coral,
                          ),
                          const SizedBox(width: 10),
                          Expanded(child: Text(_error!)),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  if (compact) ...[
                    // The primary save actions live in the sticky bar; keep
                    // only the secondary inbox action in the form.
                    if (!_isDraft && !_isEdit)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: _saving ? null : () => _saveDraft(),
                          icon: const Icon(Icons.inbox_rounded, size: 18),
                          label: const Text('存到收件箱'),
                        ),
                      ),
                  ] else
                    ..._desktopFormActions(existing),
                  const SizedBox(height: 10),
                  Text(
                    _isDraft
                        ? '草稿只要求一个英语单词。补上释义或图片、选好分组后，就能保存为卡片。'
                        : '发音和例句可以之后再补。先保存，再去完善。',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: compact && !keyboardVisible
          ? _compactSaveBar(context)
          : null,
      ),
    );
  }

  Widget _termField() {
    return TextFormField(
      contextMenuBuilder: sproutTextSelectionMenu,
      controller: _term,
      focusNode: _termFocus,
      maxLength: 100,
      textCapitalization: TextCapitalization.none,
      style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
      decoration: const InputDecoration(
        labelText: '英语单词',
        hintText: 'penguin，或输入中文反查',
        counterText: '',
      ),
      validator: (value) {
        if (value == null || value.trim().isEmpty) {
          return '请填写英语单词';
        }
        if (value.trim().contains(RegExp(r'\s'))) {
          return 'v1 一次只记一个单词，请不要包含空格';
        }
        return null;
      },
    );
  }

  Widget _lookupButton() {
    return OutlinedButton.icon(
      onPressed: _lookupLoading ? null : _lookup,
      icon: _lookupLoading
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.search_rounded, size: 18),
      label: const Text('查词'),
    );
  }

  /// Desktop-only action rows, unchanged from v1.5.
  List<Widget> _desktopFormActions(WordCard? existing) {
    if (_isDraft) {
      return [
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: _saving ? null : () => _saveDraft(),
                child: const Text('保存草稿'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: _saving ? null : () => _saveDraft(thenConvert: true),
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('保存为卡片'),
              ),
            ),
          ],
        ),
      ];
    }
    return [
      Row(
        children: [
          if (!_isEdit)
            Expanded(
              child: OutlinedButton(
                onPressed: _saving ? null : () => _save(another: true),
                child: const Text('保存，再记一个'),
              ),
            ),
          if (!_isEdit) const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              onPressed: _saving ? null : () => _save(another: false),
              child: _saving
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Text(existing == null ? '保存' : '保存修改'),
            ),
          ),
        ],
      ),
      if (!_isEdit) ...[
        const SizedBox(height: 6),
        Center(
          child: TextButton.icon(
            onPressed: _saving ? null : () => _saveDraft(),
            icon: const Icon(Icons.inbox_rounded, size: 18),
            label: const Text('存到收件箱'),
          ),
        ),
      ],
    ];
  }

  Widget _compactSaveBar(BuildContext context) {
    final buttonStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size.fromHeight(sproutMinTouch)),
    );
    final List<Widget> buttons;
    if (_isDraft) {
      buttons = [
        Expanded(
          child: OutlinedButton(
            style: buttonStyle,
            onPressed: _saving ? null : () => _saveDraft(),
            child: const Text('保存草稿'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: FilledButton(
            key: const Key('compact-save'),
            style: buttonStyle,
            onPressed: _saving ? null : () => _saveDraft(thenConvert: true),
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text('保存为卡片'),
          ),
        ),
      ];
    } else if (_isEdit) {
      buttons = [
        Expanded(
          child: FilledButton(
            key: const Key('compact-save'),
            style: buttonStyle,
            onPressed: _saving ? null : () => _save(another: false),
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text('保存修改'),
          ),
        ),
      ];
    } else {
      buttons = [
        Expanded(
          child: OutlinedButton(
            style: buttonStyle,
            onPressed: _saving ? null : () => _save(another: true),
            child: const Text('再记一个'),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: FilledButton(
            key: const Key('compact-save'),
            style: buttonStyle,
            onPressed: _saving ? null : () => _save(another: false),
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Text('保存'),
          ),
        ),
      ];
    }
    return Material(
      key: const Key('compact-save-bar'),
      color: SproutColors.surface,
      elevation: 8,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Row(children: buttons),
      ),
    );
  }

  Widget _groupSelector(BuildContext context) {
    return Row(
      children: [
        const Icon(
          Icons.folder_outlined,
          size: 18,
          color: SproutColors.inkSoft,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String?>(
              value: _groupId,
              isExpanded: true,
              hint: Text('${widget.profile.name} › 暂不选择分组'),
              items: [
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text('${widget.profile.name} › 暂不选择分组'),
                ),
                ..._groups.map(
                  (group) => DropdownMenuItem<String?>(
                    value: group.id,
                    child: Text('${widget.profile.name} › ${group.name}'),
                  ),
                ),
              ],
              onChanged: _saving
                  ? null
                  : (value) => setState(() => _groupId = value),
            ),
          ),
        ),
      ],
    );
  }

  Widget _imageSection(BuildContext context) {
    final preview = _previewImage;
    final hasStoredImage =
        _newImagePath == null &&
        _emoji.isEmpty &&
        !_removeImage &&
        _storedImagePath != null;
    final previewBox = ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: Container(
        width: 96,
        height: 96,
        color: SproutColors.leafWash,
        alignment: Alignment.center,
        child: _emoji.isNotEmpty
            ? Text(_emoji, style: const TextStyle(fontSize: 46))
            : preview != null
            ? Image.file(
                File(preview),
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => const Icon(
                  Icons.broken_image_outlined,
                  color: SproutColors.inkSoft,
                ),
              )
            : const Icon(Icons.image_outlined, color: SproutColors.inkSoft),
      ),
    );
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('图片或表情', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 4),
        Text(
          hasStoredImage
              ? (_storedImageMissing
                    ? '草稿的图片文件不见了，请重新选择一张。'
                    : '已经有了图片，可以保留、替换或移除。')
              : '图片和表情二选一。截图可以在保存前预览和裁剪。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ],
    );
    final status = _imageStatus(context);
    return SoftCard(
      padding: EdgeInsets.all(context.isCompact ? 14 : 18),
      child: context.isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    previewBox,
                    const SizedBox(width: 12),
                    Expanded(child: heading),
                  ],
                ),
                const SizedBox(height: 12),
                _compactImageActions(context, preview),
                ...status,
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                previewBox,
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      heading,
                      const SizedBox(height: 10),
                      _desktopImageActions(context, preview),
                      ...status,
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  /// Existing v1.5 desktop action row; unchanged apart from being extracted.
  Widget _desktopImageActions(BuildContext context, String? preview) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        OutlinedButton.icon(
          onPressed: _prepareImage ? null : _pickEmoji,
          icon: const Text('🙂'),
          label: Text(_emoji.isEmpty ? '选表情' : '换表情'),
        ),
        OutlinedButton.icon(
          onPressed: _prepareImage ? null : _pasteScreenshot,
          icon: const Icon(Icons.content_paste_rounded, size: 18),
          label: const Text('粘贴截图'),
        ),
        OutlinedButton.icon(
          onPressed: _prepareImage ? null : _pickImage,
          icon: const Icon(Icons.image_outlined, size: 18),
          label: Text(preview == null ? '从文件选择' : '换图片'),
        ),
        OutlinedButton.icon(
          onPressed: _prepareImage
              ? null
              : (_generating ? _cancelGeneration : _generateIllustration),
          icon: _generating
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.auto_awesome_rounded, size: 18),
          label: Text(_generating ? '取消生成' : '生成配图'),
        ),
        if (_hasImage || preview != null)
          TextButton(onPressed: _removeImageNow, child: const Text('移除')),
      ],
    );
  }

  /// Phone 2x2 action area: emoji, source sheet, illustration and remove.
  Widget _compactImageActions(BuildContext context, String? preview) {
    final disabled = _prepareImage;
    final actionStyle = OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      minimumSize: const Size.fromHeight(sproutMinTouch),
    );
    final emojiButton = OutlinedButton.icon(
      key: const Key('image-emoji-button'),
      style: actionStyle,
      onPressed: disabled ? null : _pickEmoji,
      icon: const Text('🙂'),
      label: Text(_emoji.isEmpty ? '选表情' : '换表情'),
    );
    final sourceButton = OutlinedButton.icon(
      key: const Key('image-source-button'),
      style: actionStyle,
      onPressed: disabled ? null : _openImageSourceSheet,
      icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
      label: Text(preview == null ? '选图片' : '换图片'),
    );
    final generateButton = OutlinedButton.icon(
      key: const Key('image-generate-button'),
      style: actionStyle,
      onPressed: disabled
          ? null
          : (_generating ? _cancelGeneration : _generateIllustration),
      icon: _generating
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.auto_awesome_rounded, size: 18),
      label: Text(_generating ? '取消生成' : '生成配图'),
    );
    final fourth = (_hasImage || preview != null)
        ? TextButton(
            key: const Key('image-remove-button'),
            style: TextButton.styleFrom(
              minimumSize: const Size.fromHeight(sproutMinTouch),
            ),
            onPressed: _removeImageNow,
            child: const Text('移除'),
          )
        : OutlinedButton.icon(
            style: actionStyle,
            onPressed: disabled ? null : _pasteScreenshot,
            icon: const Icon(Icons.content_paste_rounded, size: 18),
            label: const Text('粘贴截图'),
          );
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: emojiButton),
            const SizedBox(width: 8),
            Expanded(child: sourceButton),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(child: generateButton),
            const SizedBox(width: 8),
            Expanded(child: fourth),
          ],
        ),
      ],
    );
  }

  List<Widget> _imageStatus(BuildContext context) {
    return [
      if (_prepareImage) ...[
        const SizedBox(height: 8),
        const LinearProgressIndicator(minHeight: 2),
      ],
      if (_generating) ...[
        const SizedBox(height: 10),
        Row(
          children: [
            const Expanded(child: LinearProgressIndicator(minHeight: 3)),
            const SizedBox(width: 10),
            Text(
              '${_generationElapsed}s',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '正在生成配图…可以继续填写其他内容，完成后先给你预览。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ],
      if (_generationError != null) ...[
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFFFFEFEA),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.info_outline_rounded,
                    color: SproutColors.coral,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(_generationError!)),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '原图和已经填写的内容都还在，可以重试或继续手填。',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              if (_generationErrorKind == IllustrationErrorKind.notConfigured ||
                  _generationErrorKind == IllustrationErrorKind.auth)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _openIllustrationSettings,
                    icon: const Icon(Icons.settings_outlined, size: 18),
                    label: const Text('去设置生成配图'),
                  ),
                ),
            ],
          ),
        ),
      ],
      if (_generatedImagePath != null) _generatedPreview(context),
    ];
  }

  Widget _generatedPreview(BuildContext context) {
    final path = _generatedImagePath!;
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: SproutColors.leafWash,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.file(
                  File(path),
                  width: 132,
                  height: 132,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => Container(
                    width: 132,
                    height: 132,
                    color: SproutColors.surface,
                    alignment: Alignment.center,
                    child: const Icon(
                      Icons.broken_image_outlined,
                      color: SproutColors.inkSoft,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '生成结果预览',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      _generatedCaption,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '还不是卡片图片。点「使用此图」放进表单，保存后才会替换原卡图片，复习进度不变。',
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: _useGeneratedImage,
                icon: const Icon(Icons.check_rounded, size: 18),
                label: const Text('使用此图'),
              ),
              OutlinedButton.icon(
                onPressed: _cropGeneratedImage,
                icon: const Icon(Icons.crop_rounded, size: 18),
                label: const Text('裁剪'),
              ),
              OutlinedButton.icon(
                onPressed: _regenerateIllustration,
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('重新生成'),
              ),
              TextButton(
                onPressed: _discardGeneratedImage,
                child: const Text('放弃'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _audioSection(BuildContext context) {
    final hasAudio = _audioToPlay != null || _recording;
    final hasStoredAudio =
        _newAudioPath == null && !_removeAudio && _storedAudioPath != null;
    return SoftCard(
      padding: EdgeInsets.all(context.isCompact ? 14 : 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                _recording ? Icons.mic_rounded : Icons.mic_none_rounded,
                color: _recording ? SproutColors.coral : SproutColors.inkSoft,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '发音（可选）',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: _recording
                      ? const Color(0xFFFFE7DA)
                      : SproutColors.leafWash,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  _recording
                      ? '录音中…'
                      : hasAudio
                      ? '已录制'
                      : '未录音',
                  style: TextStyle(
                    fontSize: 12,
                    color: _recording
                        ? SproutColors.coral
                        : SproutColors.leafDark,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _toggleRecording,
                icon: Icon(
                  _recording ? Icons.stop_rounded : Icons.mic_rounded,
                  size: 18,
                ),
                label: Text(_recording ? '停止' : '录音'),
              ),
              if (_audioToPlay != null)
                OutlinedButton.icon(
                  onPressed: () => PlatformService.playAudio(_audioToPlay!),
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('试听'),
                ),
              if (hasAudio)
                TextButton(
                  onPressed: () {
                    _newAudioPath = null;
                    _removeAudio = true;
                    setState(() {});
                  },
                  child: const Text('移除'),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            hasStoredAudio && _storedAudioMissing
                ? '草稿的录音文件不见了，请重新录一段。'
                : '最长 10 秒。没有录音时，复习答案面会使用本机离线朗读（如果已开启）。',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

class _LookupChoice {
  const _LookupChoice({
    required this.meaning,
    this.word,
    this.phonetic = '',
    this.fillReading = false,
  });

  final String meaning;

  /// Set for a Chinese -> English reverse lookup: the English headword that
  /// replaces the Chinese query in the form's word field.
  final String? word;
  final String phonetic;
  final bool fillReading;
}

/// Desktop dictionary picker. The phone uses [_LookupBody] inside a bottom
/// sheet; both share one list implementation.
class _LookupDialog extends StatelessWidget {
  const _LookupDialog({
    required this.lookup,
    required this.fillReadingByDefault,
  });

  final DictionaryLookup lookup;
  final bool fillReadingByDefault;

  @override
  Widget build(BuildContext context) {
    final reverse = lookup.isReverse;
    return AlertDialog(
      title: Text(reverse ? '反查：${lookup.query}' : '查词：${lookup.query}'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: _LookupBody(
            lookup: lookup,
            fillReadingByDefault: fillReadingByDefault,
            onChoose: (choice) => Navigator.of(context).pop(choice),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

class _LookupBody extends StatefulWidget {
  const _LookupBody({
    required this.lookup,
    required this.fillReadingByDefault,
    required this.onChoose,
  });

  final DictionaryLookup lookup;
  final bool fillReadingByDefault;
  final ValueChanged<_LookupChoice> onChoose;

  @override
  State<_LookupBody> createState() => _LookupBodyState();
}

class _LookupBodyState extends State<_LookupBody> {
  late bool _fillReading = widget.fillReadingByDefault;

  @override
  Widget build(BuildContext context) {
    final entries = widget.lookup.entries;
    final reverse = widget.lookup.isReverse;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          reverse
              ? '选择一个英文单词和它的中文释义，单词、释义和音标会一起回填。'
              : '选择一条当前语境下的中文释义。回填后仍然可以编辑。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _fillReading,
          onChanged: (value) => setState(() => _fillReading = value),
          title: const Text('同时填入音标'),
          subtitle: const Text('没有音标的条目会保持原样'),
        ),
        const Divider(),
        for (final entry in entries) ...[
          Row(
            children: [
              Flexible(
                child: Text(
                  entry.word,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  entry.phonetic,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          for (final meaning in entry.meanings)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(meaning),
              trailing: const Text('用这个'),
              onTap: () => widget.onChoose(
                _LookupChoice(
                  meaning: meaning,
                  word: reverse ? entry.word : null,
                  phonetic: entry.phonetic,
                  fillReading: _fillReading,
                ),
              ),
            ),
          if (entry.meanings.isEmpty && entry.translation.isNotEmpty)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(entry.translation),
              trailing: const Text('用这个'),
              onTap: () => widget.onChoose(
                _LookupChoice(
                  meaning: entry.translation,
                  word: reverse ? entry.word : null,
                  phonetic: entry.phonetic,
                  fillReading: _fillReading,
                ),
              ),
            ),
          if (entry.definition.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                entry.definition,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          const Divider(),
        ],
      ],
    );
  }
}

/// Collects the optional scene description for one generated picture. It only
/// gathers the text and closes immediately; the request runs while the form
/// stays editable.
class _IllustrationRequestDialog extends StatefulWidget {
  const _IllustrationRequestDialog({
    required this.term,
    required this.meaning,
    required this.initialDescription,
  });

  final String term;
  final String meaning;
  final String initialDescription;

  @override
  State<_IllustrationRequestDialog> createState() =>
      _IllustrationRequestDialogState();
}

class _IllustrationRequestDialogState
    extends State<_IllustrationRequestDialog> {
  late final TextEditingController _description = TextEditingController(
    text: widget.initialDescription,
  );

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('生成配图'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.meaning.isEmpty
                  ? '按「${widget.term}」生成一张图。'
                  : '按「${widget.term} · ${widget.meaning}」生成一张图。',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (widget.meaning.isEmpty) ...[
              const SizedBox(height: 4),
              Text(
                '补上中文释义后，配图会更贴近你想表达的意思。',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              contextMenuBuilder: sproutTextSelectionMenu,
              key: const Key('illustration-description'),
              controller: _description,
              maxLength: 300,
              maxLines: 3,
              minLines: 1,
              decoration: const InputDecoration(
                labelText: '画面描述（可选）',
                hintText: '例如：一条安静的河岸，有柳树和小船',
                alignLabelWithHint: true,
              ),
            ),
            Text(
              '只发送这个单词、当前中文释义和上面的画面描述；不会发送备注、例句或档案信息。'
              '生成需要联网并消耗服务商额度，通常要几十秒，MiniMax 可能需要几分钟。',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_description.text.trim()),
          child: const Text('开始生成'),
        ),
      ],
    );
  }
}

/// Compact version of [_IllustrationRequestDialog]; rendered inside the
/// shared bottom-sheet panel so the description field clears the keyboard.
class _IllustrationRequestPanel extends StatefulWidget {
  const _IllustrationRequestPanel({
    required this.term,
    required this.meaning,
    required this.initialDescription,
  });

  final String term;
  final String meaning;
  final String initialDescription;

  @override
  State<_IllustrationRequestPanel> createState() =>
      _IllustrationRequestPanelState();
}

class _IllustrationRequestPanelState extends State<_IllustrationRequestPanel> {
  late final TextEditingController _description = TextEditingController(
    text: widget.initialDescription,
  );

  @override
  void dispose() {
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          widget.meaning.isEmpty
              ? '按「${widget.term}」生成一张图。'
              : '按「${widget.term} · ${widget.meaning}」生成一张图。',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (widget.meaning.isEmpty) ...[
          const SizedBox(height: 4),
          Text(
            '补上中文释义后，配图会更贴近你想表达的意思。',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
        const SizedBox(height: 12),
        TextField(
          contextMenuBuilder: sproutTextSelectionMenu,
          key: const Key('illustration-description'),
          controller: _description,
          maxLength: 300,
          maxLines: 3,
          minLines: 1,
          decoration: const InputDecoration(
            labelText: '画面描述（可选）',
            hintText: '例如：一条安静的河岸，有柳树和小船',
            alignLabelWithHint: true,
          ),
        ),
        Text(
          '只发送这个单词、当前中文释义和上面的画面描述；不会发送备注、例句或档案信息。'
          '生成需要联网并消耗服务商额度，通常要几十秒，MiniMax 可能需要几分钟。',
          style: Theme.of(context).textTheme.bodyMedium,
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                style: ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(
                    Size.fromHeight(sproutMinTouch),
                  ),
                ),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('取消'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                style: ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(
                    Size.fromHeight(sproutMinTouch),
                  ),
                ),
                onPressed: () =>
                    Navigator.of(context).pop(_description.text.trim()),
                child: const Text('开始生成'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
