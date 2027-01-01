import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/app_theme.dart';
import '../data/prompt_library.dart';
import '../data/prompt_stats.dart';
import '../data/usage_counter.dart';
import '../diag/diag_log.dart';
import '../i18n/app_strings.dart';
import 'clip_editor.dart';
import 'editor_page.dart';
import 'prompt_runner_page.dart';
import 'saved_page.dart';
import 'review_card.dart';
import 'settings_page.dart';

/// 首页：提示词库。
class LibraryPage extends StatefulWidget {
  final PromptLibrary library;

  const LibraryPage({super.key, required this.library});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  int _tabIndex = 0;
  int _titleIndex = 0;
  int _titleTaps = 0;
  DateTime? _titleTapAt;

  /// 当前界面文案语言（跟随 App 语言设置）。
  String get _lang => AppStrings.resolve(widget.library.settings.language);

  String _t(String key, [Map<String, String>? params]) =>
      AppStrings.text(_lang, key, params);

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _tabController.addListener(() {
      if (mounted && _tabController.index != _tabIndex) {
        if (_tabController.index == 1) UsageCounter.bump('edit_page');
        setState(() => _tabIndex = _tabController.index);
      }
    });
    // Title swaps only after the page settles, so it never overlaps
    // the outgoing page mid-swipe.
    _tabController.animation!.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted &&
          _titleIndex != _tabController.index) {
        setState(() => _titleIndex = _tabController.index);
      }
    });
    DiagLog.instance.log('library_open', {'count': widget.library.items.length});
    widget.library.addListener(_refresh);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) DiagLog.instance.log('library_build_ok');
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    widget.library.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _create() async {
    DiagLog.instance.log('tap_new');
    UsageCounter.bump('new_script');
    final result = await Navigator.of(context).push<PromptItem>(
      MaterialPageRoute(
        builder: (_) => EditorPage(library: widget.library),
      ),
    );
    if (result != null && mounted) {
      await widget.library.upsert(result);
    }
  }

  Future<void> _edit(PromptItem item) async {
    final result = await Navigator.of(context).push<PromptItem>(
      MaterialPageRoute(
        builder: (_) => EditorPage(library: widget.library, item: item),
      ),
    );
    if (result != null && mounted) {
      await widget.library.upsert(result);
    }
  }

  Future<void> _start(PromptItem item, {bool fromEditor = false}) async {
    DiagLog.instance.log('tap_card', {'itemId': item.id});
    DiagLog.instance.log('library_tap', {'itemId': item.id});
    DiagLog.instance.log('prompt_tap', {'itemId': item.id});
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) =>
            PromptRunnerPage(library: widget.library, item: item, fromEditor: fromEditor),
      ),
    );
    if (mounted) {
      DiagLog.instance
          .log('runner_push_result', {'itemId': item.id, 'pushed': true});
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsPage(library: widget.library),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _showItemMenu(PromptItem item) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.homeCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_outlined, color: AppColors.homeText),
              title: Text(_t('edit'), style: const TextStyle(color: AppColors.homeText)),
              onTap: () {
                Navigator.of(context).pop();
                _edit(item);
              },
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline, color: AppColors.danger),
              title: Text(_t('delete'), style: const TextStyle(color: AppColors.danger)),
              onTap: () {
                Navigator.of(context).pop();
                _confirmDelete(item);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDelete(PromptItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.homeCard,
        title: Text(_t('deletePromptTitle'), style: const TextStyle(fontSize: 17, color: AppColors.homeText)),
        content: Text(_t('deletePromptContent', {'t': item.title}), style: const TextStyle(color: AppColors.homeTextSecondary)),
        actions: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.homeText),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(_t('cancel')),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.homeText),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(_t('delete'), style: const TextStyle(color: AppColors.danger)),
          ),
        ],
      ),
    );
    if (ok == true) await widget.library.delete(item.id);
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.library.items;

    return Scaffold(
      backgroundColor: Colors.transparent,
      floatingActionButton: _tabIndex == 0
          ? DecoratedBox(
              decoration: AppGlass.selected,
              child: FloatingActionButton.extended(
                shape: const StadiumBorder(),
                elevation: 0, highlightElevation: 0,
              onPressed: _create,
              backgroundColor: Colors.transparent,
              foregroundColor: const Color(0xFF1C1C1E),
              icon: const Icon(Icons.add),
              label: Text(_t('newPrompt'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              ),
            )
          : null,
      body: AnimatedBuilder(
        animation: _tabController.animation!,
        builder: (context, child) {
          // Gradient axis rotates around the center per tab
          // (90 -> 60 -> 30 degrees), interpolated with the swipe.
          const palettes = [
            [Color(0xFFB2E6D4), Color(0xFFF0F2E2), Color(0xFFFCDEC9)],
            [Color(0xFFC4EAD9), Color(0xFFF3F0E0), Color(0xFFFBD8C4)],
            [Color(0xFFD8EEDD), Color(0xFFF6EEDF), Color(0xFFFAD2BE)],
          ];
          const dirs = [Offset(0.0, 1.0), Offset(0.5, 0.866), Offset(0.866, 0.5)];
          final v = _tabController.animation!.value.clamp(0.0, 2.0);
          final i = v.floor().clamp(0, 1);
          final t = v - i;
          final dir = Offset.lerp(dirs[i], dirs[i + 1], t)!;
          return Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment(-dir.dx, -dir.dy),
                end: Alignment(dir.dx, dir.dy),
                colors: [
                  for (var k = 0; k < 3; k++)
                    Color.lerp(palettes[i][k], palettes[i + 1][k], t)!,
                ],
              ),
            ),
            child: child,
          );
        },
        child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    // 左上角标题连点7下进开发者页面（中文，调试用天数）。
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () {
                        final now = DateTime.now();
                        if (_titleTapAt == null ||
                            now.difference(_titleTapAt!) > const Duration(seconds: 2)) {
                          _titleTaps = 0;
                        }
                        _titleTapAt = now;
                        if (++_titleTaps >= 7) {
                          _titleTaps = 0;
                          Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => const _DevPage(),
                          ));
                        }
                      },
                      child: Text(
                    _t(const ['libraryTitle','editTab','savedTab'][_titleIndex]),
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w700,
                        color: AppColors.homeText,
                      ),
                      ),
                    ),
                  ),
                  // 皇冠订阅按钮：设置旁边，已订阅用户也显示，点开订阅页。
                  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS)
                    DecoratedBox(
                    decoration: AppGlass.circle,
                    child: IconButton(
                      style: AppColors.toolStyle.copyWith(
                        side: const WidgetStatePropertyAll(BorderSide.none),
                        backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
                        foregroundColor: const WidgetStatePropertyAll(Color(0xFFF59E0B)),
                      ),
                      onPressed: () => const MethodChannel('selfie_prompt/intro')
                          .invokeMethod<void>('plans', _lang),
                      icon: const Icon(Icons.workspace_premium),
                      tooltip: _t('proMembership'),
                    ),
                    ),
                  const SizedBox(width: 10),
                  DecoratedBox(
                    decoration: AppGlass.circle,
                    child: IconButton(
                      style: AppColors.toolStyle.copyWith(
                        side: const WidgetStatePropertyAll(BorderSide.none),
                        backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
                      foregroundColor: const WidgetStatePropertyAll(AppColors.homeText),
                    ),
                  onPressed: _openSettings,
                  icon: const Icon(Icons.settings_outlined),
                    tooltip: _t('settings'),
                    ),
                  ),
                ],
              ),
            ),
            Container(
              margin: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              padding: const EdgeInsets.all(4),
              decoration: AppGlass.pill,
              child: TabBar(
                controller: _tabController,
                dividerColor: Colors.transparent,
                indicatorSize: TabBarIndicatorSize.tab,
                indicator: AppGlass.selected,
                labelStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                splashBorderRadius: BorderRadius.circular(30),
                labelColor: AppColors.homeText,
                unselectedLabelColor: AppColors.homeTextSecondary,
              tabs: [
                Tab(text: _t('libraryTitle')),
                Tab(text: _t('editTab')),
                Tab(text: _t('savedTab')),
              ],
              ),
            ),
            Expanded(
              child: TabBarView(
                controller: _tabController,
                children: [
                  CustomScrollView(
                    slivers: [
                      SliverToBoxAdapter(child: ReviewCard(lang: _lang)),
                      if (items.isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: _EmptyState(
                            lang: _lang,
                            onRestore: () => widget.library.restoreSample(),
                          ),
                        )
                      else
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
                          sliver: SliverList.separated(
                            itemCount: items.length,
                            separatorBuilder: (_, __) => const SizedBox(height: 10),
                            itemBuilder: (context, index) {
                              final item = items[index];
                              return _PromptCard(
                                item: item, lang: _lang,
                                onTap: () => _start(item),
                                onMenu: () => _showItemMenu(item),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                  ClipHome(
                    setting: widget.library.settings.language,
                    onRecord: () => _start(PromptItem(id:'', title:'', text:''), fromEditor:true),
                    onSaved: (kind) {
                      _tabController.animateTo(2);
                      Navigator.of(context).push(MaterialPageRoute(
                        builder: (_) => SavedFolderPage(kind: kind, library: widget.library),
                      ));
                    },
                  ),
                  SavedPage(key: ValueKey(_titleIndex == 2), library: widget.library),
                ],
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _PromptCard extends StatelessWidget {
  final PromptItem item;
  final String lang;
  final VoidCallback onTap;
  final VoidCallback onMenu;

  const _PromptCard({
    required this.item,
    required this.lang,
    required this.onTap,
    required this.onMenu,
  });

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        onLongPress: onMenu,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: AppGlass.card(16),
                child: const Icon(Icons.record_voice_over_outlined,
                    color: AppColors.homeText, size: 22),
              ),
              const SizedBox(width: 10),
              const SizedBox(height: 56, child: VerticalDivider(width: 1, color: Color(0x1F626267))),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: AppColors.homeText,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      item.preview,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.homeTextTertiary,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      PromptStats.measure(item.text, lang).label(lang),
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppColors.homeTextSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onMenu,
                icon: const Icon(Icons.more_horiz, size: 20),
                color: AppColors.homeTextSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final String lang;
  final VoidCallback onRestore;

  const _EmptyState({required this.lang, required this.onRestore});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.article_outlined, size: 48, color: AppColors.homeTextTertiary),
            const SizedBox(height: 16),
            Text(
              AppStrings.text(lang, 'noPrompts'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: AppColors.homeText),
            ),
            const SizedBox(height: 8),
            Text(
              AppStrings.text(lang, 'noPromptsHint'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 13, color: AppColors.homeTextSecondary),
            ),
            const SizedBox(height: 20),
            OutlinedButton(
              onPressed: onRestore,
              style: OutlinedButton.styleFrom(
                backgroundColor: AppColors.lightControl,
                foregroundColor: AppColors.homeText,
                side: BorderSide.none,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(22),
                ),
              ),
              child: Text(AppStrings.text(lang, 'useSample')),
            ),
          ],
        ),
      ),
    );
  }
}


/// 开发者页面（中文）：左上角标题连点7下进入，调试用天数。
class _DevPage extends StatefulWidget {
  const _DevPage();
  @override
  State<_DevPage> createState() => _DevPageState();
}

class _DevPageState extends State<_DevPage> {
  static const _channel = MethodChannel('selfie_prompt/intro');
  double? _days;
  bool? _member;
  String? _productLog;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final info = await _channel.invokeMapMethod<String, dynamic>('devInfo');
      if (!mounted || info == null) return;
      setState(() {
        _days = (info['days'] as num).toDouble();
        _member = info['member'] == true;
        _productLog = info['productLog'] as String?;
      });
    } catch (_) {}
  }

  Future<void> _set(double days) async {
    await _channel.invokeMethod<void>('devSetDays', days);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final days = _days;
    return Scaffold(
      appBar: AppBar(title: const Text('开发者')),
      body: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(days == null
                ? '试用天数：读取中…'
                : '已用天数：${days.toStringAsFixed(2)} 天（满7天无叉付费墙）'),
            const SizedBox(height: 8),
            Text('会员状态：${_member == null ? '读取中…' : _member! ? '会员（不弹墙）' : '非会员（冷启动弹墙）'}'),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: () => _set(0),
              child: const Text('天数归零（从头算7天）'),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: () => _set(7),
              child: const Text('天数打满（满7天，无叉墙）'),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(child: OutlinedButton(
                onPressed: days == null ? null : () => _set((days - 1).clamp(0, 999)),
                child: const Text('减1天'),
              )),
              const SizedBox(width: 12),
              Expanded(child: OutlinedButton(
                onPressed: days == null ? null : () => _set(days + 1),
                child: const Text('加1天'),
              )),
            ]),
            const SizedBox(height: 16),
            const Text('改完杀掉 App 冷启动看付费墙。'),
            const SizedBox(height: 24),
            const Text('向苹果要产品记录（最新在上）：',
                style: TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            Expanded(child: SingleChildScrollView(
              child: Text(_productLog ?? '读取中…',
                  style: const TextStyle(fontSize: 12)),
            )),
          ],
        ),
      ),
    );
  }
}
