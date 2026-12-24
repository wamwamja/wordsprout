import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/core_client.dart';
import '../models/models.dart';
import '../state/app_state.dart';
import '../theme/theme.dart';
import '../widgets/card_visual.dart';
import '../widgets/common.dart';
import '../widgets/layout.dart';
import '../widgets/review_history.dart';
import 'card_edit_screen.dart';
import 'dictation_screen.dart';

/// The filters/sort frozen when a detail sheet opens, so paging keeps the
/// order the learner saw (product design 12.5).
class _GardenQuery {
  const _GardenQuery({
    required this.profileId,
    this.groupId,
    this.search = '',
    this.stage,
    this.letter,
    this.sort = 'recent',
    this.archived = false,
    this.needsCare = false,
  });

  final String profileId;
  final String? groupId;
  final String search;
  final String? stage;
  final String? letter;
  final String sort;
  final bool archived;
  final bool needsCare;
}

class GardenScreen extends StatefulWidget {
  const GardenScreen({super.key, this.manage = false});

  final bool manage;

  @override
  State<GardenScreen> createState() => _GardenScreenState();
}

class _GardenScreenState extends State<GardenScreen> {
  final _searchController = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'garden-search');
  final _scrollController = ScrollController();
  final _restoreFocus = FocusNode(debugLabel: 'garden-restore');
  GlobalKey _restoreKey = GlobalKey();

  Timer? _debounce;
  List<WordCard> _cards = const [];
  GardenSummary? _summary;
  String? _groupId;
  String _search = '';
  String? _stage;
  String? _letter;
  String _sort = 'recent';
  bool _archived = false;
  bool _needsCare = false;
  bool _listView = false;
  bool _loading = false;
  bool _loadingMore = false;
  bool _dictationLoading = false;
  int _total = 0;
  int _scopeTotal = 0;
  Map<String, int> _letters = const {};
  String? _error;
  String? _pageError;
  int _queryRevision = 0;
  String? _restoreCardId;
  double _gridViewportWidth = 1100;
  static const _pageSize = 60;
  static const _listRowExtent = 76.0;
  static const _gridSpacing = 14.0;
  static const _gridMaxExtent = 190.0;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final state = AppScope.of(context);
      final profile = state.profile;
      final prefs = profile == null
          ? const GardenPrefs(listView: false, sort: 'recent')
          : state.gardenPrefs(profile.id, child: profile.isChild);
      setState(() {
        _groupId = state.group?.id;
        _listView = prefs.listView;
        _sort = prefs.sort;
      });
      _reload();
    });
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _debounce?.cancel();
    _scrollController.dispose();
    _searchController.dispose();
    _searchFocus.dispose();
    _restoreFocus.dispose();
    super.dispose();
  }

  bool _onHardwareKey(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.keyF &&
        HardwareKeyboard.instance.isMetaPressed &&
        ModalRoute.of(context)?.isCurrent == true) {
      _searchFocus.requestFocus();
      _searchController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _searchController.text.length,
      );
      return true;
    }
    return false;
  }

  _GardenQuery _query(String profileId) {
    return _GardenQuery(
      profileId: profileId,
      groupId: _groupId,
      search: _search,
      stage: _stage,
      letter: _letter,
      sort: _sort,
      archived: _archived,
      needsCare: _needsCare,
    );
  }

  void _onScroll() {
    if (!_scrollController.hasClients || _loadingMore || _pageError != null) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 400) {
      _loadMore();
    }
  }

  Future<GardenPage> _fetchPage(_GardenQuery query, int offset) async {
    final state = AppScope.of(context);
    return state.client.browseCards(
      query.profileId,
      groupId: query.groupId,
      search: query.search,
      stage: query.stage,
      letter: query.letter,
      includeArchived: query.archived,
      archivedOnly: query.archived,
      needsCare: query.needsCare,
      sort: query.sort,
      limit: _pageSize,
      offset: offset,
    );
  }

  Future<void> _reload() async {
    final state = AppScope.of(context);
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    final revision = ++_queryRevision;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
      _pageError = null;
    });
    try {
      final query = _query(profile.id);
      final summary = state.client.gardenSummary(profile.id, groupId: _groupId);
      final page = await _fetchPage(query, 0);
      if (!mounted || revision != _queryRevision) {
        return;
      }
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
      setState(() {
        _summary = summary;
        _cards = page.cards;
        _total = page.total;
        _scopeTotal = page.scopeTotal;
        _letters = page.letters;
        _loading = false;
        _loadingMore = false;
      });
    } catch (error) {
      if (mounted && revision == _queryRevision) {
        setState(() {
          _loading = false;
          _error = describeError(error);
        });
      }
    }
  }

  Future<void> _loadMore() async {
    final profile = AppScope.of(context).profile;
    if (profile == null ||
        _loadingMore ||
        _loading ||
        _cards.length >= _total) {
      return;
    }
    final revision = _queryRevision;
    setState(() {
      _loadingMore = true;
      _pageError = null;
    });
    try {
      final page = await _fetchPage(_query(profile.id), _cards.length);
      if (!mounted || revision != _queryRevision) {
        return;
      }
      final seen = _cards.map((card) => card.id).toSet();
      final appended = page.cards
          .where((card) => !seen.contains(card.id))
          .toList(growable: false);
      setState(() {
        _cards = [..._cards, ...appended];
        _total = page.total;
        _scopeTotal = page.scopeTotal;
        _letters = page.letters;
        _loadingMore = false;
      });
    } catch (error) {
      if (mounted && revision == _queryRevision) {
        setState(() {
          _loadingMore = false;
          _pageError = describeError(error);
        });
      }
    }
  }

  void _scheduleSearch(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) {
        return;
      }
      setState(() => _search = value.trim());
      _reload();
    });
  }

  Future<void> _pickGroup(String? groupId) async {
    setState(() => _groupId = groupId);
    await _reload();
  }

  void _setStage(String? stage) {
    setState(() => _stage = stage);
    _reload();
  }

  void _setLetter(String? letter) {
    if (_letter == letter) {
      return;
    }
    setState(() => _letter = letter);
    _reload();
  }

  void _clearFilters() {
    _debounce?.cancel();
    _searchController.clear();
    setState(() {
      _search = '';
      _stage = null;
      _letter = null;
      _needsCare = false;
    });
    _reload();
  }

  void _setSort(String sort) {
    final state = AppScope.of(context);
    final profile = state.profile;
    setState(() {
      _sort = sort;
      if (sort != 'term') {
        _letter = null;
      }
    });
    if (profile != null) {
      state.rememberGardenPrefs(
        profile.id,
        GardenPrefs(listView: _listView, sort: sort),
      );
    }
    _reload();
  }

  void _toggleView() {
    final state = AppScope.of(context);
    final profile = state.profile;
    setState(() => _listView = !_listView);
    if (profile != null) {
      state.rememberGardenPrefs(
        profile.id,
        GardenPrefs(listView: _listView, sort: _sort),
      );
    }
  }

  String? _groupNameFor(WordCard card) {
    final state = AppScope.of(context);
    for (final summary in state.groups) {
      if (summary.group.id == card.groupId) {
        return summary.group.name;
      }
    }
    return null;
  }

  Group? _groupById(AppState state, String? id) {
    if (id == null) {
      return null;
    }
    for (final summary in state.activeGroups) {
      if (summary.id == id) {
        return summary;
      }
    }
    return null;
  }

  Future<Group?> _chooseDictationGroup(AppState state) async {
    final current = _groupById(state, _groupId);
    if (current != null) {
      return current;
    }
    if (state.activeGroups.isEmpty) {
      return null;
    }
    return showDialog<Group>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('从哪一组听写？'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('现在看的是全部分组，先选一个分组再抽卡。'),
              const SizedBox(height: 12),
              for (final group in state.activeGroups)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(group.name),
                  onTap: () => Navigator.of(context).pop(group),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
  }

  Future<void> _startDictation() async {
    if (_dictationLoading) {
      return;
    }
    final state = AppScope.of(context);
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    if (state.activeGroups.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('先建一个分组，再开始听写')));
      return;
    }
    setState(() => _dictationLoading = true);
    try {
      final group = await _chooseDictationGroup(state);
      if (group == null || !mounted) {
        return;
      }
      final preview = state.client.dictation(profile.id, group.id, 0);
      if (!mounted) {
        return;
      }
      if (preview.availableCount == 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('这一组还没有可以听写的卡。先录音，或在家长区开启本机朗读。')),
        );
        return;
      }
      final defaultCount = preview.availableCount >= 5
          ? 5
          : preview.availableCount;
      final count = await showDialog<int>(
        context: context,
        builder: (_) => _DictationSetupDialog(
          available: preview.availableCount,
          initial: defaultCount,
          groupName: group.name,
        ),
      );
      if (count == null || !mounted) {
        return;
      }
      final plan = state.client.dictation(profile.id, group.id, count);
      if (!mounted) {
        return;
      }
      if (plan.cards.isEmpty) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('现在没有可以听写的卡了。')));
        return;
      }
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => DictationScreen(
            profile: profile,
            groupId: group.id,
            groupName: group.name,
            initialPlan: plan,
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(error))));
      }
    } finally {
      if (mounted) {
        setState(() => _dictationLoading = false);
      }
    }
  }

  Future<void> _openDetail(WordCard card) async {
    final state = AppScope.of(context);
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    // Tapping a card starts its recording, or the local voice when there is no
    // recording and system TTS is on (6.5 / 10.5). Paging inside the sheet
    // only plays when the learner presses the listen button.
    unawaited(
      playCardAudio(
        card,
        allowTts: profile.settings.systemTts,
        context: context,
      ),
    );
    if (!mounted) {
      return;
    }
    final index = _cards.indexWhere((item) => item.id == card.id);
    if (index < 0) {
      return;
    }
    final query = _query(profile.id);
    final revision = _queryRevision;
    final cards = List<WordCard>.of(_cards);
    final total = _total;
    var lastViewedCardId = card.id;
    Future<bool?>? sheetClosed;
    final changed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        sheetClosed ??= ModalRoute.of<bool>(context)?.completed;
        return CardDetailSheet(
          card: card,
          cards: cards,
          initialIndex: index,
          total: total,
          profile: profile,
          manage: widget.manage,
          groupNameFor: query.groupId == null ? _groupNameFor : null,
          fetchPage: (offset) => _fetchPage(query, offset),
          onPageLoaded: (cards, total) {
            if (!mounted || revision != _queryRevision) {
              return;
            }
            setState(() {
              _cards = cards;
              _total = total;
            });
          },
          onIndexChanged: (_, current) {
            lastViewedCardId = current.id;
          },
          onEdit: widget.manage
              ? (card) async {
                  Navigator.of(context).pop(false);
                  await _editCard(card);
                }
              : null,
        );
      },
    );
    await sheetClosed;
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (changed == true) {
      await _reload();
    }
    _scrollToCard(lastViewedCardId);
  }

  void _scrollToCard(String cardId) {
    if (!mounted) {
      return;
    }
    final index = _cards.indexWhere((card) => card.id == cardId);
    if (index < 0) {
      return;
    }
    setState(() {
      _restoreCardId = cardId;
      _restoreKey = GlobalKey();
    });
    final key = _restoreKey;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !_scrollController.hasClients) {
        return;
      }
      final position = _scrollController.position;
      double offset;
      if (_listView) {
        offset = index * _listRowExtent;
      } else {
        final compact = context.isCompact;
        final horizontalPadding = compact ? 32.0 : 52.0;
        final crossAxisExtent = (_gridViewportWidth - horizontalPadding).clamp(
          1.0,
          4000.0,
        );
        final columns = compact
            ? 2
            : (crossAxisExtent / (_gridMaxExtent + _gridSpacing)).ceil().clamp(
                1,
                50,
              );
        final tileWidth =
            (crossAxisExtent - _gridSpacing * (columns - 1)) / columns;
        final tileHeight = tileWidth / 0.86;
        offset = (index ~/ columns) * (tileHeight + _gridSpacing);
      }
      _scrollController.jumpTo(
        offset.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
      await WidgetsBinding.instance.endOfFrame;
      final targetContext = key.currentContext;
      if (mounted && targetContext != null && targetContext.mounted) {
        unawaited(Scrollable.ensureVisible(targetContext, alignment: 0.5));
        _restoreFocus.requestFocus();
      }
    });
  }

  Future<void> _editCard(WordCard card) async {
    final state = AppScope.of(context);
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    Group? group;
    for (final summary in state.groups) {
      if (summary.group.id == card.groupId) {
        group = summary.group;
        break;
      }
    }
    if (group == null || group.isArchived) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('这个分组已经归档，请先恢复分组')));
      }
      return;
    }
    final result = await Navigator.of(context).push<CardEditResult>(
      MaterialPageRoute(
        builder: (_) =>
            CardEditScreen(profile: profile, group: group!, existing: card),
      ),
    );
    if (!mounted || result == null) {
      return;
    }
    if (result.savedToInbox) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('已存到收件箱，可以稍后再补全。')));
      return;
    }
    if (result.card != null) {
      await _reload();
    }
  }

  /// Learner-side shortcut used by the empty state (7.5): record one word
  /// without going through the parent area.
  Future<void> _addCard() async {
    final state = AppScope.of(context);
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    Group? group = state.group;
    for (final candidate in state.activeGroups) {
      if (candidate.id == _groupId) {
        group = candidate;
        break;
      }
    }
    if (group == null && state.activeGroups.isNotEmpty) {
      group = state.activeGroups.first;
    }
    if (group == null) {
      return;
    }
    await Navigator.of(context).push<CardEditResult>(
      MaterialPageRoute(
        builder: (_) => CardEditScreen(profile: profile, group: group!),
      ),
    );
    if (!mounted) {
      return;
    }
    await _reload();
  }

  Future<void> _addManagedCard() async {
    final state = AppScope.of(context);
    final profile = state.profile;
    if (profile == null) {
      return;
    }
    Group? group = _groupById(state, _groupId) ?? state.group;
    group ??= state.activeGroups.isEmpty ? null : state.activeGroups.first;
    if (group == null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请先建一个学习分组')));
      return;
    }
    await Navigator.of(context).push<CardEditResult>(
      MaterialPageRoute(
        builder: (_) => CardEditScreen(profile: profile, group: group!),
      ),
    );
    if (!mounted) {
      return;
    }
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final headerColor = gardenHeaderColor(state.profile?.avatar ?? '🌱');
    return Scaffold(
      // 12.5: the profile wash is blended into an opaque header colour, so
      // the macOS system appearance cannot show through as a dark strip.
      backgroundColor: headerColor,
      appBar: _appBar(state, headerColor),
      body: Container(
        key: const ValueKey('garden-browse'),
        width: double.infinity,
        color: SproutColors.gardenCanvas,
        child: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: Column(
                children: [
                  if (context.isCompact)
                    _phoneToolbar(state)
                  else
                    _toolbar(state),
                  if (_sort == 'term') _letterIndex(),
                  const Divider(height: 1, color: SproutColors.border),
                  Expanded(child: _content(state)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Product design 12.5 (顶部布局优化): one title row above one toolbar row.
  /// The title row keeps the profile wash, the garden progress next to the
  /// title and the dictation entry at the far right. All three regions share
  /// the same 26 px gutter as the card area.
  PreferredSizeWidget _appBar(AppState state, Color headerColor) {
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    return AppBar(
      key: const ValueKey('garden-header'),
      backgroundColor: headerColor,
      foregroundColor: SproutColors.ink,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      automaticallyImplyLeading: false,
      leadingWidth: 0,
      titleSpacing: 0,
      toolbarHeight: _headerHeight,
      title: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: context.isCompact ? 16 : 26,
            ),
            child: Row(
              children: [
                if (canPop) ...[
                  IconButton(
                    tooltip: '返回',
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.arrow_back, size: 20),
                    padding: EdgeInsets.zero,
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints.tightFor(
                      width: 36,
                      height: 36,
                    ),
                  ),
                  const SizedBox(width: 2),
                ],
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          widget.manage
                              ? '内容管理'
                              : '${state.profile?.name ?? ''}的花园',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w700,
                            color: SproutColors.ink,
                          ),
                        ),
                      ),
                      if (_summary != null) ...[
                        const SizedBox(width: 16),
                        Flexible(
                          child: Text(
                            _summaryLabel(_summary!),
                            key: const ValueKey('garden-summary'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: SproutColors.inkSoft,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                if (widget.manage && !context.isCompact)
                  IconButton(
                    tooltip: '新增内容',
                    onPressed: _addManagedCard,
                    icon: const Icon(Icons.add_rounded),
                  )
                else if (!widget.manage)
                  _dictationButton(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static const _headerHeight = 56.0;

  String _summaryLabel(GardenSummary summary) {
    final parts = <String>[
      '🌿 ${summary.sproutingCount} 个在发芽',
      '🌼 ${summary.bloomingCount} 个开花',
      if (widget.manage) '💛 ${summary.needsCareCount} 个需要照顾',
    ];
    return parts.join(' · ');
  }

  Widget _dictationButton() {
    final style =
        FilledButton.styleFrom(
          backgroundColor: SproutColors.leafButton,
          foregroundColor: Colors.white,
          disabledBackgroundColor: SproutColors.leafButton,
          disabledForegroundColor: Colors.white,
          minimumSize: const Size(0, 40),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          textStyle: sproutControlTextStyle(
            const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
        ).copyWith(
          side: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.focused)) {
              return const BorderSide(color: Colors.white, width: 2);
            }
            return null;
          }),
        );
    return Tooltip(
      message: '随机听写',
      child: FilledButton.icon(
        onPressed: _dictationLoading ? null : _startDictation,
        style: style,
        icon: _dictationLoading
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.white,
                ),
              )
            : const Icon(
                Icons.headphones_rounded,
                size: 18,
                color: Colors.white,
              ),
        label: const Text('随机听写', style: TextStyle(color: Colors.white)),
      ),
    );
  }

  /// Product design 12.5: the toolbar is one row at the default 1180 width
  /// and splits into two rows below 950 px (the 920 minimum window) or when
  /// the text scale would push the stage filters off the row.
  Widget _toolbar(AppState state) {
    final textScale = MediaQuery.textScalerOf(context).scale(1);
    return LayoutBuilder(
      builder: (context, constraints) {
        // The layout builder sits inside the 1100 px content box, so its width
        // is the window width up to that cap. 950 matches the 12.5 breakpoint.
        // The manage view carries two extra filters and always uses the
        // wrapping toolbar so its search field never collapses.
        final compact =
            widget.manage || constraints.maxWidth < 950 || textScale > 1.2;
        return Padding(
          padding: const EdgeInsets.fromLTRB(26, 6, 26, 4),
          child: compact ? _compactToolbar(state) : _wideToolbar(state),
        );
      },
    );
  }

  Widget _wideToolbar(AppState state) {
    return Row(
      children: [
        Expanded(child: _searchField()),
        const SizedBox(width: 10),
        _groupControl(state),
        const SizedBox(width: 10),
        _sortControl(),
        const SizedBox(width: 10),
        _stageFilters(),
        const SizedBox(width: 12),
        _resultCount(state),
        const SizedBox(width: 2),
        _viewToggle(),
      ],
    );
  }

  Widget _compactToolbar(AppState state) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: _searchField()),
            const SizedBox(width: 10),
            _groupControl(state),
            const SizedBox(width: 10),
            _sortControl(),
            const SizedBox(width: 10),
            _viewToggle(),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(child: _stageFilters()),
            const SizedBox(width: 12),
            _resultCount(state),
          ],
        ),
      ],
    );
  }

  /// Plan 4.4 phone toolbar: the search field takes a full row of its own and
  /// group/sort/stage filters collapse into one bottom panel. The count and the
  /// list/grid toggle stay one tap away; manage actions live behind an
  /// overflow menu so the 360 dp row never has to squeeze them.
  Widget _phoneToolbar(AppState state) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 12, 4),
      child: Column(
        key: const ValueKey('garden-phone-toolbar'),
        children: [
          Row(children: [Expanded(child: _searchField())]),
          const SizedBox(height: 6),
          Row(
            children: [
              _filterButton(state),
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: _resultCount(state),
                ),
              ),
              _viewToggle(),
              if (widget.manage) _manageOverflowMenu(),
            ],
          ),
        ],
      ),
    );
  }

  Widget _filterButton(AppState state) {
    return OutlinedButton.icon(
      key: const ValueKey('garden-filter-button'),
      onPressed: () => _openFilters(state),
      icon: const Icon(Icons.tune_rounded, size: 18),
      label: const Text('筛选'),
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, sproutMinTouch),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        textStyle: sproutControlTextStyle(
          const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _manageOverflowMenu() {
    return PopupMenuButton<String>(
      key: const ValueKey('garden-manage-overflow'),
      tooltip: '管理操作',
      onSelected: (value) {
        if (value == 'add') {
          _addManagedCard();
        }
      },
      itemBuilder: (context) => const [
        PopupMenuItem<String>(
          value: 'add',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.add_rounded),
            title: Text('新增内容'),
          ),
        ),
      ],
      icon: const Icon(Icons.more_vert_rounded),
    );
  }

  Future<void> _openFilters(AppState state) async {
    await showSproutPanel<void>(
      context: context,
      title: '筛选与排序',
      builder: (panelContext) => _GardenFilterSheet(
        groups: state.activeGroups,
        groupId: _groupId,
        sort: _sort,
        stage: _stage,
        needsCare: _needsCare,
        archived: _archived,
        manage: widget.manage,
        onGroup: _pickGroup,
        onSort: _setSort,
        onStage: _setStage,
        onNeedsCare: (value) {
          setState(() => _needsCare = value);
          _reload();
        },
        onArchived: (value) {
          setState(() {
            _archived = value;
            if (value) {
              _needsCare = false;
            }
          });
          _reload();
        },
        onClear: _clearFilters,
      ),
    );
  }

  Widget _searchField() {
    return TextField(
      contextMenuBuilder: sproutTextSelectionMenu,
      controller: _searchController,
      focusNode: _searchFocus,
      onChanged: _scheduleSearch,
      style: const TextStyle(fontSize: 14, color: SproutColors.ink),
      decoration: InputDecoration(
        hintText: '搜索单词或中文释义',
        hintStyle: const TextStyle(fontSize: 14, color: SproutColors.inkSoft),
        prefixIcon: const Icon(Icons.search_rounded, size: 20),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 36,
          minHeight: 36,
        ),
        isDense: true,
        filled: true,
        fillColor: SproutColors.surface,
        contentPadding: const EdgeInsets.fromLTRB(0, 10, 12, 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: SproutColors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: SproutColors.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: SproutColors.leaf, width: 2),
        ),
        suffixIconConstraints: const BoxConstraints(
          minWidth: 32,
          minHeight: 32,
        ),
        suffixIcon: _search.isEmpty
            ? null
            : IconButton(
                tooltip: '清空搜索',
                onPressed: () {
                  _debounce?.cancel();
                  _searchController.clear();
                  setState(() => _search = '');
                  _reload();
                },
                icon: const Icon(Icons.close_rounded, size: 16),
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints.tightFor(
                  width: 32,
                  height: 32,
                ),
              ),
      ),
    );
  }

  /// The closed control truncates a long group name; the popup menu shows the
  /// full names (12.5 验收).
  Widget _groupControl(AppState state) {
    final selected = _groupById(state, _groupId);
    final label = selected?.name ?? '全部分组';
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 126),
      child: PopupMenuButton<String>(
        tooltip: '分组',
        initialValue: _groupId ?? '__all__',
        onSelected: (value) => _pickGroup(value == '__all__' ? null : value),
        itemBuilder: (context) => [
          const PopupMenuItem<String>(value: '__all__', child: Text('全部分组')),
          for (final group in state.activeGroups)
            PopupMenuItem<String>(value: group.id, child: Text(group.name)),
        ],
        child: _controlBox(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, color: SproutColors.ink),
                ),
              ),
              const SizedBox(width: 2),
              const Icon(
                Icons.arrow_drop_down_rounded,
                size: 18,
                color: SproutColors.inkSoft,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sortControl() {
    return PopupMenuButton<String>(
      tooltip: '排序',
      initialValue: _sort,
      onSelected: _setSort,
      itemBuilder: (context) => const [
        PopupMenuItem(value: 'recent', child: Text('最近添加')),
        PopupMenuItem(value: 'term', child: Text('字母顺序')),
        PopupMenuItem(value: 'due', child: Text('下次复习')),
      ],
      child: _controlBox(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.sort_rounded, size: 16),
            const SizedBox(width: 4),
            Text(
              _sortLabel(_sort),
              maxLines: 1,
              style: const TextStyle(fontSize: 14, color: SproutColors.ink),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controlBox({required Widget child}) {
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: SproutColors.surface,
        border: Border.all(color: SproutColors.border),
        borderRadius: BorderRadius.circular(10),
      ),
      child: child,
    );
  }

  Widget _viewToggle() {
    final touch = context.isCompact ? sproutMinTouch : 38.0;
    return IconButton(
      tooltip: _listView ? '图片网格' : '紧凑列表',
      onPressed: _toggleView,
      icon: Icon(_listView ? Icons.grid_view_rounded : Icons.view_list_rounded),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: BoxConstraints.tightFor(width: touch, height: touch),
    );
  }

  Widget _stageFilters() {
    final filtered =
        _search.isNotEmpty || _stage != null || _letter != null || _needsCare;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _filterChip('all', '全部', _stage == null, () => _setStage(null)),
        _filterChip('seed', '新芽', _stage == 'seed', () => _setStage('seed')),
        _filterChip(
          'sprout',
          '发芽',
          _stage == 'sprout',
          () => _setStage('sprout'),
        ),
        _filterChip('leaf', '长叶', _stage == 'leaf', () => _setStage('leaf')),
        _filterChip('bloom', '开花', _stage == 'bloom', () => _setStage('bloom')),
        if (widget.manage) ...[
          FilterChip(
            label: const Text('需要照顾'),
            selected: _needsCare,
            onSelected: (value) {
              setState(() => _needsCare = value);
              _reload();
            },
          ),
          FilterChip(
            label: const Text('已归档'),
            selected: _archived,
            onSelected: (value) {
              setState(() {
                _archived = value;
                _needsCare = false;
              });
              _reload();
            },
          ),
        ],
        if (filtered)
          TextButton.icon(
            onPressed: _clearFilters,
            icon: const Icon(Icons.filter_alt_off_rounded, size: 16),
            label: const Text('清除筛选'),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 32),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              visualDensity: VisualDensity.compact,
            ),
          ),
      ],
    );
  }

  /// 12.5: one card count in the toolbar. With a search or filter it reads
  /// "3 / 12 张": matches first, the unfiltered count of the group scope
  /// second. The previous result sentence stays available as a tooltip.
  Widget _resultCount(AppState state) {
    final filtered =
        _search.isNotEmpty || _stage != null || _letter != null || _needsCare;
    final text = filtered ? '$_total / $_scopeTotal 张' : '$_total 张';
    final details = <String>['找到 $_total 张'];
    if (_letter != null) {
      details.add('首字母 $_letter');
    }
    if (_groupId == null && state.activeGroups.length > 1) {
      details.add('全部分组');
    }
    return Tooltip(
      message: details.join(' · '),
      child: Semantics(
        liveRegion: true,
        excludeSemantics: true,
        label: details.join(' · '),
        child: Text(
          text,
          key: const ValueKey('garden-count'),
          maxLines: 1,
          style: const TextStyle(
            fontSize: 13,
            color: SproutColors.inkSoft,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  String _sortLabel(String sort) {
    switch (sort) {
      case 'term':
        return '字母顺序';
      case 'due':
        return '下次复习';
      default:
        return '最近添加';
    }
  }

  Widget _letterIndex() {
    const letters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ';
    return SizedBox(
      height: 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
        children: [
          _letterChip(null, '全部'),
          for (final letter in letters.split('')) _letterChip(letter, letter),
          _letterChip('#', '#'),
        ],
      ),
    );
  }

  Widget _letterChip(String? value, String label) {
    final count = value == null ? _total : (_letters[value] ?? 0);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
      child: _gardenChoiceChip(
        key: ValueKey<String>('garden-letter-${value ?? 'all'}'),
        label: label,
        selected: _letter == value,
        enabled: value == null || count > 0,
        tooltip: value == null ? '清除首字母筛选' : '$count 张',
        padding: const EdgeInsets.symmetric(horizontal: 4),
        onSelected: () => _setLetter(value),
      ),
    );
  }

  Widget _filterChip(
    String value,
    String label,
    bool selected,
    VoidCallback onTap,
  ) {
    return _gardenChoiceChip(
      key: ValueKey<String>('garden-stage-$value'),
      label: label,
      selected: selected,
      enabled: true,
      onSelected: onTap,
    );
  }

  /// Product design 12.5: the stage filters and the A-Z index share one style.
  /// Selected chips use the leaf wash, deep-leaf text and an explicit check
  /// mark; available chips sit on the rice-white card colour. Letters without
  /// results stay greyed out and disabled, but remain legible.
  Widget _gardenChoiceChip({
    required Key key,
    required String label,
    required bool selected,
    required bool enabled,
    required VoidCallback onSelected,
    EdgeInsetsGeometry? padding,
    String? tooltip,
  }) {
    final foreground = !enabled
        ? SproutColors.gardenDisabledInk
        : (selected ? SproutColors.gardenSelectedInk : SproutColors.ink);
    final chip = ChoiceChip(
      key: key,
      label: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (selected) ...[
            Icon(Icons.check_rounded, size: 15, color: foreground),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: foreground,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ],
      ),
      selected: selected,
      showCheckmark: false,
      onSelected: enabled ? (_) => onSelected() : null,
      backgroundColor: SproutColors.surface,
      selectedColor: SproutColors.leafWash,
      disabledColor: SproutColors.gardenDisabledFill,
      side: const BorderSide(color: SproutColors.border),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      padding: padding,
      visualDensity: VisualDensity.compact,
    );
    if (tooltip == null) {
      return chip;
    }
    return Tooltip(message: tooltip, child: chip);
  }

  Widget _content(AppState state) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Tooltip(
          message: _error!,
          child: FilledButton.tonal(
            onPressed: _reload,
            child: const Text('加载失败，重试'),
          ),
        ),
      );
    }
    if (_cards.isEmpty) {
      return _emptyState(state);
    }
    return Stack(
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            _gridViewportWidth = constraints.maxWidth;
            return _listView ? _list(state) : _grid(state);
          },
        ),
        if (_loadingMore)
          const Positioned(
            left: 0,
            right: 0,
            bottom: 18,
            child: Center(
              child: SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
            ),
          ),
        if (_pageError != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: 18,
            child: Center(
              child: Tooltip(
                message: _pageError!,
                child: FilledButton.tonal(
                  onPressed: _loadMore,
                  child: const Text('加载下一页失败，重试'),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _list(AppState state) {
    return ListView.builder(
      controller: _scrollController,
      padding: context.isCompact
          ? const EdgeInsets.fromLTRB(16, 10, 16, 28)
          : const EdgeInsets.fromLTRB(26, 10, 26, 30),
      itemExtent: _listRowExtent,
      itemCount: _cards.length,
      itemBuilder: (context, index) {
        final card = _cards[index];
        final focused = card.id == _restoreCardId;
        return _GardenListRow(
          key: focused ? _restoreKey : ValueKey<String>(card.id),
          card: card,
          groupName: _groupId == null ? _groupNameFor(card) : null,
          allowTts: state.profile?.settings.systemTts ?? false,
          focusNode: focused ? _restoreFocus : null,
          onTap: () => _openDetail(card),
        );
      },
    );
  }

  Widget _grid(AppState state) {
    final compact = context.isCompact;
    return GridView.builder(
      controller: _scrollController,
      padding: compact
          ? const EdgeInsets.fromLTRB(16, 10, 16, 28)
          : const EdgeInsets.fromLTRB(26, 10, 26, 30),
      gridDelegate: compact
          // Plan 4.4: two columns, about 150–180 dp wide on a 360–411 dp phone.
          ? const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              mainAxisSpacing: _gridSpacing,
              crossAxisSpacing: _gridSpacing,
              childAspectRatio: 0.86,
            )
          : const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: _gridMaxExtent,
              mainAxisSpacing: _gridSpacing,
              crossAxisSpacing: _gridSpacing,
              childAspectRatio: 0.86,
            ),
      itemCount: _cards.length,
      itemBuilder: (context, index) {
        final card = _cards[index];
        final focused = card.id == _restoreCardId;
        return _GardenTile(
          key: focused ? _restoreKey : ValueKey<String>(card.id),
          card: card,
          groupName: _groupId == null ? _groupNameFor(card) : null,
          focusNode: focused ? _restoreFocus : null,
          onTap: () => _openDetail(card),
        );
      },
    );
  }

  Widget _emptyState(AppState state) {
    final scopeEmpty = _scopeTotal == 0;
    if (!scopeEmpty) {
      return EmptyHint(
        emoji: '🔎',
        title: '没有找到匹配的内容',
        body: _search.isNotEmpty
            ? '没有找到匹配「$_search」的内容。可以换个词，或清除筛选。'
            : '当前筛选下没有卡片。清除筛选看看全部结果。',
        action: FilledButton.icon(
          onPressed: _clearFilters,
          icon: const Icon(Icons.filter_alt_off_rounded),
          label: const Text('清除筛选'),
        ),
      );
    }
    return EmptyHint(
      emoji: _archived ? '🗂️' : '🌱',
      title: _archived ? '还没有归档的内容' : '花园还是空的',
      body: _archived
          ? '归档的卡片会留在这里。'
          : (_groupId == null ? '去记下今天遇到的第一个单词吧。' : '这一组还没有卡片。去记下今天遇到的第一个单词吧。'),
      action: widget.manage
          ? (state.profile == null
                ? null
                : FilledButton.icon(
                    onPressed: _addManagedCard,
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('新增内容'),
                  ))
          : (_archived
                ? null
                : FilledButton.icon(
                    onPressed: _addCard,
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('记一个'),
                  )),
    );
  }
}

class _GardenTile extends StatelessWidget {
  const _GardenTile({
    super.key,
    required this.card,
    required this.groupName,
    required this.focusNode,
    required this.onTap,
  });

  final WordCard card;
  final String? groupName;
  final FocusNode? focusNode;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: SproutColors.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        focusNode: focusNode,
        focusColor: SproutColors.leafWash,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: SproutColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Center(
                  child: CardVisual(
                    card: card,
                    size: context.isCompact ? 104 : 120,
                    radius: 14,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                card.term,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: SproutColors.ink,
                ),
              ),
              const SizedBox(height: 2),
              Row(
                children: [
                  StageBadge(stage: card.stage, paused: card.paused),
                  const Spacer(),
                  if (card.paused)
                    const Icon(
                      Icons.pause_circle_outline_rounded,
                      size: 15,
                      color: SproutColors.inkSoft,
                    ),
                  if (!card.usable)
                    const Tooltip(
                      message: '暂时无法出题，请补图或补释义',
                      child: Icon(
                        Icons.error_outline_rounded,
                        size: 15,
                        color: SproutColors.coral,
                      ),
                    ),
                ],
              ),
              if (groupName != null && groupName!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    groupName!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: SproutColors.inkSoft,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GardenListRow extends StatelessWidget {
  const _GardenListRow({
    super.key,
    required this.card,
    required this.groupName,
    required this.allowTts,
    required this.focusNode,
    required this.onTap,
  });

  final WordCard card;
  final String? groupName;
  final bool allowTts;
  final FocusNode? focusNode;
  final VoidCallback onTap;

  bool get _hasAudio => card.audioAbsolutePath != null && !card.audioMissing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: SproutColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: SproutColors.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          focusNode: focusNode,
          focusColor: SproutColors.leafWash,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                CardVisual(card: card, size: 48, radius: 12),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              card.term,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (groupName != null && groupName!.isNotEmpty) ...[
                            const SizedBox(width: 8),
                            Flexible(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: SproutColors.leafWash,
                                  borderRadius: BorderRadius.circular(7),
                                ),
                                child: Text(
                                  groupName!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    color: SproutColors.inkSoft,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (card.meaningZh.isNotEmpty)
                        Text(
                          card.meaningZh,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                StageBadge(stage: card.stage, paused: card.paused),
                IconButton(
                  tooltip: '试听',
                  visualDensity: VisualDensity.compact,
                  onPressed: (_hasAudio || allowTts)
                      ? () => playCardAudio(
                          card,
                          allowTts: allowTts,
                          context: context,
                        )
                      : null,
                  icon: Icon(
                    Icons.volume_up_rounded,
                    size: 20,
                    color: (_hasAudio || allowTts)
                        ? SproutColors.leafDark
                        : SproutColors.borderStrong,
                  ),
                ),
                const Icon(
                  Icons.chevron_right_rounded,
                  color: SproutColors.inkSoft,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DictationSetupDialog extends StatefulWidget {
  const _DictationSetupDialog({
    required this.available,
    required this.initial,
    required this.groupName,
  });

  final int available;
  final int initial;
  final String groupName;

  @override
  State<_DictationSetupDialog> createState() => _DictationSetupDialogState();
}

class _DictationSetupDialogState extends State<_DictationSetupDialog> {
  late int _count = widget.initial < 1
      ? 1
      : (widget.initial > widget.available ? widget.available : widget.initial);

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('随机听写'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '从「${widget.groupName}」随机抽取 $_count 张，'
              '共 ${widget.available} 张可以听写。',
              style: Theme.of(context).textTheme.bodyLarge,
            ),
            const SizedBox(height: 8),
            Text(
              '只抽未归档、未暂停、有可用发音的卡。听写不改变复习进度。',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (widget.available > 1) ...[
              const SizedBox(height: 18),
              Slider(
                value: _count.toDouble(),
                min: 1,
                max: widget.available.toDouble(),
                divisions: widget.available - 1,
                label: '$_count 张',
                onChanged: (value) => setState(() => _count = value.round()),
              ),
              Center(
                child: Text(
                  '抽 $_count 张',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_count),
          child: const Text('开始听写'),
        ),
      ],
    );
  }
}

class CardDetailSheet extends StatefulWidget {
  const CardDetailSheet({
    super.key,
    required this.card,
    required this.profile,
    required this.manage,
    this.onEdit,
    this.cards = const [],
    this.initialIndex = 0,
    this.total = 1,
    this.fetchPage,
    this.onPageLoaded,
    this.onIndexChanged,
    this.groupNameFor,
  });

  final WordCard card;
  final Profile profile;
  final bool manage;
  final Future<void> Function(WordCard card)? onEdit;

  /// The result page frozen when the sheet opened. Empty means a single card.
  final List<WordCard> cards;
  final int initialIndex;

  /// Number of cards under the frozen filters; paging loads past the page.
  final int total;
  final Future<GardenPage> Function(int offset)? fetchPage;
  final void Function(List<WordCard> cards, int total)? onPageLoaded;
  final void Function(int index, WordCard card)? onIndexChanged;
  final String? Function(WordCard card)? groupNameFor;

  @override
  State<CardDetailSheet> createState() => _CardDetailSheetState();
}

class _CardDetailSheetState extends State<CardDetailSheet> {
  late final List<WordCard> _cards = widget.cards.isEmpty
      ? <WordCard>[widget.card]
      : List<WordCard>.of(widget.cards);
  late int _index = widget.initialIndex.clamp(0, _cards.length - 1);
  late int _total = widget.total < _cards.length ? _cards.length : widget.total;
  late WordCard _card = _cards[_index];
  bool _busy = false;
  bool _changed = false;
  bool _loadingMore = false;
  String? _pageError;

  CoreClient get _client => AppScope.of(context).client;

  @override
  void initState() {
    super.initState();
    if (_total < 1) {
      _total = 1;
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.browserBack) {
      _close();
      return KeyEventResult.handled;
    }
    if (_busy || _loadingMore) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      _go(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      _go(1);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _close() {
    Navigator.of(context).pop(_changed);
  }

  Future<void> _go(int delta) async {
    if (_busy) {
      return;
    }
    final target = _index + delta;
    if (target < 0) {
      return;
    }
    if (target >= _cards.length) {
      await _loadMore();
      if (!mounted || target >= _cards.length) {
        return;
      }
    }
    setState(() {
      _index = target;
      _card = _cards[target];
      _pageError = null;
    });
    widget.onIndexChanged?.call(_index, _card);
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _cards.length >= _total || widget.fetchPage == null) {
      return;
    }
    setState(() {
      _loadingMore = true;
      _pageError = null;
    });
    try {
      final page = await widget.fetchPage!(_cards.length);
      if (!mounted) {
        return;
      }
      final seen = _cards.map((card) => card.id).toSet();
      final appended = page.cards
          .where((card) => !seen.contains(card.id))
          .toList(growable: false);
      setState(() {
        _cards.addAll(appended);
        _total = page.total < _cards.length ? _cards.length : page.total;
        _loadingMore = false;
      });
      widget.onPageLoaded?.call(List<WordCard>.of(_cards), _total);
    } catch (error) {
      if (mounted) {
        setState(() {
          _loadingMore = false;
          _pageError = describeError(error);
        });
      }
    }
  }

  Future<void> _refresh() async {
    try {
      final card = _client.getCard(widget.profile.id, _card.id);
      if (mounted) {
        setState(() {
          _card = card;
          if (_index < _cards.length) {
            _cards[_index] = card;
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _act(
    Future<void> Function() action, {
    bool close = false,
  }) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      await action();
      _changed = true;
      if (close) {
        if (mounted) {
          Navigator.of(context).pop(true);
        }
        return;
      }
      await _refresh();
      if (mounted) {
        setState(() => _busy = false);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final card = _card;
    return SafeArea(
      child: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Padding(
          padding: EdgeInsets.fromLTRB(28, 0, 28, context.isCompact ? 16 : 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _pagerBar(),
              Flexible(
                child: SingleChildScrollView(child: _body(context, card)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pagerBar() {
    final compact = context.isCompact;
    final canPrevious = _index > 0 && !_busy && !_loadingMore;
    final canNext = _index + 1 < _total && !_busy && !_loadingMore;
    final touch = compact
        ? const BoxConstraints.tightFor(
            width: sproutMinTouch,
            height: sproutMinTouch,
          )
        : null;
    return Row(
      children: [
        IconButton(
          key: const ValueKey('garden-page-prev'),
          tooltip: '上一张',
          onPressed: canPrevious ? () => _go(-1) : null,
          icon: const Icon(Icons.chevron_left_rounded),
          iconSize: compact ? 28 : 24,
          constraints: touch,
        ),
        Text(
          '${_index + 1} / $_total',
          style: const TextStyle(
            fontSize: 14,
            color: SproutColors.inkSoft,
            fontWeight: FontWeight.w600,
          ),
        ),
        IconButton(
          key: const ValueKey('garden-page-next'),
          tooltip: '下一张',
          onPressed: canNext ? () => _go(1) : null,
          icon: const Icon(Icons.chevron_right_rounded),
          iconSize: compact ? 28 : 24,
          constraints: touch,
        ),
        if (_loadingMore)
          const Padding(
            padding: EdgeInsets.only(left: 8),
            child: SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        if (_pageError != null)
          TextButton(onPressed: () => _go(1), child: const Text('加载失败，重试')),
        const Spacer(),
        if (widget.manage && compact) _detailManageMenu(),
        IconButton(
          tooltip: '关闭',
          onPressed: _close,
          icon: const Icon(Icons.close_rounded),
          constraints: touch,
        ),
      ],
    );
  }

  /// Plan 4.4: on a phone the detail sheet keeps only paging plus one overflow
  /// menu, so the management actions never wrap into a wall of buttons.
  Widget _detailManageMenu() {
    final card = _card;
    return PopupMenuButton<String>(
      key: const ValueKey('garden-detail-overflow'),
      tooltip: '管理操作',
      icon: const Icon(Icons.more_vert_rounded),
      onSelected: (value) => _onManageAction(value),
      itemBuilder: (context) => [
        if (!card.isArchived) ...[
          const PopupMenuItem(value: 'edit', child: Text('编辑')),
          const PopupMenuItem(value: 'copy', child: Text('复制给家人')),
          PopupMenuItem(value: 'pause', child: Text(card.paused ? '继续' : '暂停')),
          const PopupMenuItem(value: 'reset', child: Text('重新开始')),
          const PopupMenuItem(value: 'archive', child: Text('归档')),
        ] else ...[
          const PopupMenuItem(value: 'restore', child: Text('恢复')),
          const PopupMenuItem(value: 'delete', child: Text('永久删除')),
        ],
        const PopupMenuItem(value: 'history', child: Text('复习历史')),
      ],
    );
  }

  Future<void> _onManageAction(String value) async {
    if (_busy) {
      return;
    }
    final card = _card;
    switch (value) {
      case 'edit':
        await widget.onEdit?.call(card);
        return;
      case 'copy':
        await _copyToFamily(card);
        return;
      case 'pause':
        await _act(() async {
          if (card.paused) {
            _client.resumeCard(widget.profile.id, card.id);
          } else {
            _client.pauseCard(widget.profile.id, card.id);
          }
        });
        return;
      case 'reset':
        await _confirm(
          title: '重新开始学习？',
          body: '会清除这条记忆的当前调度状态和遗忘计数，但保留历史评分和今天已消耗的额度。',
          confirm: '重新开始',
          action: () async {
            _client.resetCard(widget.profile.id, card.id);
          },
        );
        return;
      case 'archive':
        await _act(() async {
          _client.archiveCard(widget.profile.id, card.id);
        }, close: true);
        return;
      case 'restore':
        await _act(() async {
          _client.restoreCard(widget.profile.id, card.id);
        }, close: true);
        return;
      case 'delete':
        await _confirm(
          title: '永久删除这条记忆？',
          body: '会同时删除它的学习状态和评分历史，无法撤销。',
          confirm: '永久删除',
          danger: true,
          action: () async {
            _client.deleteCard(widget.profile.id, card.id);
          },
        );
        return;
      case 'history':
        await _showHistory(context, card);
        return;
    }
  }

  Widget _body(BuildContext context, WordCard card) {
    final groupName = widget.groupNameFor?.call(card);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CardVisual(
              card: card,
              size: context.isCompact ? 92 : 130,
              radius: context.isCompact ? 14 : 18,
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    card.term,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  if (card.reading.isNotEmpty)
                    Text(
                      card.reading,
                      style: const TextStyle(
                        color: SproutColors.inkSoft,
                        fontSize: 15,
                      ),
                    ),
                  if (groupName != null && groupName.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        '分组：$groupName',
                        style: const TextStyle(
                          color: SproutColors.inkSoft,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      StageBadge(stage: card.stage, paused: card.paused),
                      // "需要照顾" is a parent-side hint: the learner's
                      // garden must never label a card with it (6.5/8.7).
                      if (widget.manage && card.needsCare)
                        const Chip(
                          label: Text('需要照顾'),
                          avatar: Text('💛'),
                          visualDensity: VisualDensity.compact,
                        ),
                      if (card.isArchived)
                        const Chip(
                          label: Text('已归档'),
                          visualDensity: VisualDensity.compact,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (card.meaningZh.isNotEmpty)
          Text(
            card.meaningZh,
            style: const TextStyle(fontSize: 20, height: 1.4),
          ),
        if (card.example.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            '例句：${card.example}',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        ],
        if (card.source.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            '来源：${card.source}',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
        if (card.note.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            '备注：${card.note}',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
        const SizedBox(height: 12),
        AudioAction(card: card, allowTts: widget.profile.settings.systemTts),
        if (widget.manage && !context.isCompact) ...[
          const Divider(height: 28),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!card.isArchived)
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => widget.onEdit?.call(card),
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  label: const Text('编辑'),
                ),
              if (!card.isArchived)
                OutlinedButton.icon(
                  onPressed: _busy ? null : () => _copyToFamily(card),
                  icon: const Icon(Icons.people_outline_rounded, size: 18),
                  label: const Text('复制给家人'),
                ),
              if (!card.isArchived)
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _act(() async {
                          if (card.paused) {
                            _client.resumeCard(widget.profile.id, card.id);
                          } else {
                            _client.pauseCard(widget.profile.id, card.id);
                          }
                        }),
                  icon: Icon(
                    card.paused
                        ? Icons.play_circle_outline_rounded
                        : Icons.pause_circle_outline_rounded,
                    size: 18,
                  ),
                  label: Text(card.paused ? '继续' : '暂停'),
                ),
              if (!card.isArchived)
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _confirm(
                          title: '重新开始学习？',
                          body: '会清除这条记忆的当前调度状态和遗忘计数，但保留历史评分和今天已消耗的额度。',
                          confirm: '重新开始',
                          action: () async {
                            _client.resetCard(widget.profile.id, card.id);
                          },
                        ),
                  icon: const Icon(Icons.replay_rounded, size: 18),
                  label: const Text('重新开始'),
                ),
              if (!card.isArchived)
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _act(() async {
                          _client.archiveCard(widget.profile.id, card.id);
                        }, close: true),
                  icon: const Icon(Icons.archive_outlined, size: 18),
                  label: const Text('归档'),
                ),
              if (card.isArchived) ...[
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _act(() async {
                          _client.restoreCard(widget.profile.id, card.id);
                        }, close: true),
                  icon: const Icon(Icons.unarchive_outlined, size: 18),
                  label: const Text('恢复'),
                ),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _confirm(
                          title: '永久删除这条记忆？',
                          body: '会同时删除它的学习状态和评分历史，无法撤销。',
                          confirm: '永久删除',
                          danger: true,
                          action: () async {
                            _client.deleteCard(widget.profile.id, card.id);
                          },
                        ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('永久删除'),
                ),
              ],
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _showHistory(context, card),
                icon: const Icon(Icons.history_rounded, size: 18),
                label: const Text('复习历史'),
              ),
            ],
          ),
        ] else if (!widget.manage) ...[
          const SizedBox(height: 8),
          Text(
            widget.profile.isChild
                ? '想修改内容？请让家长进入家长区。'
                : '想修改内容？到「家长区 › 内容管理」里编辑。',
            style: const TextStyle(color: SproutColors.inkSoft, fontSize: 13),
          ),
        ],
      ],
    );
  }

  Future<void> _copyToFamily(WordCard card) async {
    if (_busy) {
      return;
    }
    final state = AppScope.of(context);
    var profiles = <Profile>[];
    try {
      profiles = _client
          .listProfiles()
          .map((summary) => summary.profile)
          .where(
            (profile) => profile.id != widget.profile.id && !profile.isArchived,
          )
          .toList();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(describeError(error))));
      }
      return;
    }
    if (profiles.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('还没有其他家人档案'),
          content: const Text('先在档案选择页新建另一个家人的档案，就可以把这张卡复制过去了。'),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('好'),
            ),
          ],
        ),
      );
      return;
    }
    var learningType = 'en_word';
    for (final summary in state.groups) {
      if (summary.group.id == card.groupId) {
        learningType = summary.group.learningType;
        break;
      }
    }
    final target = await showDialog<_CopyTarget>(
      context: context,
      builder: (context) => _CopyCardDialog(
        client: _client,
        profiles: profiles,
        learningType: learningType,
        term: card.term,
      ),
    );
    if (target == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final copied = _client.copyCard(
        widget.profile.id,
        card.id,
        targetProfileId: target.profile.id,
        targetGroupId: target.group.id,
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            '已复制「${copied.term}」到 ${target.profile.name} › ${target.group.name}',
          ),
        ),
      );
    } on CoreException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _busy = false);
      if (error.isDuplicate) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('目标分组里已经有这个词了'),
            content: Text(
              '目标分组里已经有「${card.term}」了，原卡保持不变。'
              '可以换一个分组再试。',
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('好'),
              ),
            ],
          ),
        );
      } else {
        messenger.showSnackBar(SnackBar(content: Text(error.message)));
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _busy = false);
      messenger.showSnackBar(SnackBar(content: Text(describeError(error))));
    }
  }

  Future<void> _confirm({
    required String title,
    required String body,
    required String confirm,
    required Future<void> Function() action,
    bool danger = false,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: danger
                ? FilledButton.styleFrom(backgroundColor: SproutColors.danger)
                : null,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(confirm),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _act(action, close: true);
    }
  }

  Future<void> _showHistory(BuildContext context, WordCard card) =>
      showReviewHistory(context, widget.profile, card.id, card.term);
}

class _CopyTarget {
  const _CopyTarget(this.profile, this.group);

  final Profile profile;
  final Group group;
}

class _CopyCardDialog extends StatefulWidget {
  const _CopyCardDialog({
    required this.client,
    required this.profiles,
    required this.learningType,
    required this.term,
  });

  final CoreClient client;
  final List<Profile> profiles;
  final String learningType;
  final String term;

  @override
  State<_CopyCardDialog> createState() => _CopyCardDialogState();
}

class _CopyCardDialogState extends State<_CopyCardDialog> {
  Profile? _profile;
  List<Group> _groups = const [];
  String? _groupId;
  bool _loading = false;
  String? _error;

  Future<void> _selectProfile(Profile profile) async {
    setState(() {
      _profile = profile;
      _groups = const [];
      _groupId = null;
      _loading = true;
      _error = null;
    });
    try {
      final groups = widget.client
          .listGroups(profile.id)
          .map((summary) => summary.group)
          .where(
            (group) =>
                !group.isArchived && group.learningType == widget.learningType,
          )
          .toList();
      if (!mounted) {
        return;
      }
      setState(() {
        _groups = groups;
        _loading = false;
        if (groups.length == 1) {
          _groupId = groups.first.id;
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = describeError(error);
        });
      }
    }
  }

  _CopyTarget? get _target {
    final profile = _profile;
    final groupId = _groupId;
    if (profile == null || groupId == null) {
      return null;
    }
    for (final group in _groups) {
      if (group.id == groupId) {
        return _CopyTarget(profile, group);
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final target = _target;
    return AlertDialog(
      title: const Text('复制给家人'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '把「${widget.term}」复制到另一个家人的档案。单词、释义、图片或表情、'
                '音标、录音、例句和来源会一起复制；个人备注和复习进度留在原档案。',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 14),
              Text('选择档案', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final profile in widget.profiles)
                    ChoiceChip(
                      label: Text('${profile.avatar} ${profile.name}'),
                      selected: _profile?.id == profile.id,
                      onSelected: (_) => _selectProfile(profile),
                    ),
                ],
              ),
              if (_profile != null) ...[
                const Divider(height: 22),
                Text('选择分组', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                if (_loading)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: LinearProgressIndicator(minHeight: 2),
                  )
                else if (_groups.isEmpty)
                  Text(
                    '这个档案还没有可用的分组。先去目标档案建一个同类型的未归档分组吧。',
                    style: Theme.of(context).textTheme.bodyMedium,
                  )
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final group in _groups)
                        ChoiceChip(
                          label: Text(group.name),
                          selected: _groupId == group.id,
                          onSelected: (_) =>
                              setState(() => _groupId = group.id),
                        ),
                    ],
                  ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: const TextStyle(color: SproutColors.danger),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: target == null
              ? null
              : () => Navigator.of(context).pop(target),
          child: const Text('复制'),
        ),
      ],
    );
  }
}

/// Phone filter panel (plan 4.4). The desktop keeps the inline group/sort/stage
/// controls; on a 360 dp row they collapse into this bottom sheet instead.
class _GardenFilterSheet extends StatefulWidget {
  const _GardenFilterSheet({
    required this.groups,
    required this.groupId,
    required this.sort,
    required this.stage,
    required this.needsCare,
    required this.archived,
    required this.manage,
    required this.onGroup,
    required this.onSort,
    required this.onStage,
    required this.onNeedsCare,
    required this.onArchived,
    required this.onClear,
  });

  final List<Group> groups;
  final String? groupId;
  final String sort;
  final String? stage;
  final bool needsCare;
  final bool archived;
  final bool manage;
  final Future<void> Function(String? groupId) onGroup;
  final void Function(String sort) onSort;
  final void Function(String? stage) onStage;
  final void Function(bool value) onNeedsCare;
  final void Function(bool value) onArchived;
  final VoidCallback onClear;

  @override
  State<_GardenFilterSheet> createState() => _GardenFilterSheetState();
}

class _GardenFilterSheetState extends State<_GardenFilterSheet> {
  late String? _groupId = widget.groupId;
  late String _sort = widget.sort;
  late String? _stage = widget.stage;
  late bool _needsCare = widget.needsCare;
  late bool _archived = widget.archived;

  @override
  Widget build(BuildContext context) {
    final titleStyle = Theme.of(context).textTheme.titleMedium;
    return Column(
      key: const ValueKey('garden-filter-sheet'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('分组', style: titleStyle),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: const Text('全部分组'),
              selected: _groupId == null,
              onSelected: (_) async {
                setState(() => _groupId = null);
                await widget.onGroup(null);
              },
            ),
            for (final group in widget.groups)
              ChoiceChip(
                label: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 220),
                  child: Text(
                    group.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                selected: _groupId == group.id,
                onSelected: (_) async {
                  setState(() => _groupId = group.id);
                  await widget.onGroup(group.id);
                },
              ),
          ],
        ),
        const SizedBox(height: 18),
        Text('排序', style: titleStyle),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in const [
              ('recent', '最近添加'),
              ('term', '字母顺序'),
              ('due', '下次复习'),
            ])
              ChoiceChip(
                label: Text(option.$2),
                selected: _sort == option.$1,
                onSelected: (_) {
                  setState(() => _sort = option.$1);
                  widget.onSort(option.$1);
                },
              ),
          ],
        ),
        const SizedBox(height: 18),
        Text('学习阶段', style: titleStyle),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final option in const [
              (null, '全部'),
              ('seed', '新芽'),
              ('sprout', '发芽'),
              ('leaf', '长叶'),
              ('bloom', '开花'),
            ])
              ChoiceChip(
                label: Text(option.$2),
                selected: _stage == option.$1,
                onSelected: (_) {
                  setState(() => _stage = option.$1);
                  widget.onStage(option.$1);
                },
              ),
          ],
        ),
        if (widget.manage) ...[
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('需要照顾'),
            value: _needsCare,
            onChanged: (value) {
              setState(() {
                _needsCare = value;
                if (value) {
                  _archived = false;
                }
              });
              widget.onNeedsCare(value);
              if (value) {
                widget.onArchived(false);
              }
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('已归档'),
            value: _archived,
            onChanged: (value) {
              setState(() {
                _archived = value;
                if (value) {
                  _needsCare = false;
                }
              });
              widget.onArchived(value);
            },
          ),
        ],
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: () {
            widget.onClear();
            setState(() {
              _stage = null;
              _needsCare = false;
            });
          },
          icon: const Icon(Icons.filter_alt_off_rounded, size: 18),
          label: const Text('清除筛选'),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: sproutMinTouch,
          child: FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('完成'),
          ),
        ),
      ],
    );
  }
}
