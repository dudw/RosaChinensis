import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';

import '../../app.dart';
import '../../core/di/injection.dart';
import '../../core/i18n/format.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/skeleton.dart';
import '../../data/current_user.dart';
import '../../data/repositories/record_repository.dart';
import '../../l10n/app_localizations.dart';
import '../../prediction/cycle_math.dart' as cycle;
import '../track/track_page.dart';

/// 日历页：垂直无限滚动月份视图。
///
/// - 上下滑动可浏览任意月份（基准月 +- 120 年范围），无月份数量限制。
/// - 进入时本月显示在屏幕最下方，上滑可看以前/未来的月份。
/// - 标题栏显示中心月份，点击弹出「选择年月」对话框跳转（可选范围到当月为止）；
///   "回到今天" 一键回到本月（同样置底）。
/// - 今天蓝框高亮，经期/预测/排卵标记着色；点击某一天打开该日期跟踪页。
/// - 标记数据按需加载：滑到哪个月份就加载其 ±1 个月范围，避免一次取太多。
class CalendarPage extends StatefulWidget {
  const CalendarPage({super.key});

  @override
  State<CalendarPage> createState() => _CalendarPageState();
}

enum _Mark { period, predictedPeriod, ovulation, window, blank }

class _DayMark {
  const _DayMark({this.mark = _Mark.blank, this.flow, this.hasSex = false});
  final _Mark mark;
  final int? flow;
  final bool hasSex;
}

/// 以某个基准月为 index 0，可表示 ±[kMonthRange] 个月的月份序号。
const int kMonthRange = 144; // 前后各 12 年，共 24 年

class _CalendarPageState extends State<CalendarPage> {
  DateTime? _selected;
  /// index 0 对应的基准月（通常是本月首日）。
  late final DateTime _anchorMonth;

  /// 平均每个月份块高度估算（标题 + 周首 + 日历格 + padding），
  /// 仅用于 ScrollController 初始定位，实际高度由 [_monthBlockHeight] 计算。
  static const double _kAvgMonthHeight = 390.0;

  /// 当前屏幕宽度下每个月份块的实际高度（统一按 6 行日期格计算）。
  /// 由 [build] 每帧写入，供 itemExtent 与滚动定位共用。
  double _monthHeightPx = _kAvgMonthHeight;

  /// 月份块高度 = 标题 48 + 周首行 20 + 6 行日期格。
  /// 日期格宽度 = (屏宽 - 左右各 12) / 7，高度由 childAspectRatio 1.1 决定。
  static double _monthBlockHeight(double viewportWidth) {
    final cellWidth = (viewportWidth - 24) / 7;
    final cellHeight = cellWidth / 1.1;
    return 68 + cellHeight * 6;
  }

  /// ScrollController 初始 offset 设在本月（index 0）顶部附近，
  /// 首帧后再用 [_jumpToBottom] 把本月定位到屏幕底部（见 [_initialJump]）。
  final ScrollController _scroll = ScrollController(
    initialScrollOffset: kMonthRange * _kAvgMonthHeight,
  );

  late Future<_MarkSet> _marks;
  _MarkSet? _marksCache;

  /// 最近一次数据加载覆盖的月份范围（含）。
  int _loadedFromIndex = -9999;
  int _loadedToIndex = -9999;

  /// 节流定时器：滚动时延迟刷新标题/数据。
  Timer? _scrollDebounce;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _anchorMonth = DateTime(now.year, now.month, 1);
    _selected = cycle.dateOnly(now);
    _marks = _loadRange(-1, 1);
    AppSettingsController.instance.addListener(_onSettingsChanged);
    _scroll.addListener(_onScroll);

    // 进入后把本月定位到屏幕底部（若 ListView 尚未挂载会逐帧重试）。
    _initialJump();
  }

  void _initialJump() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToBottom(0));
  }

  @override
  void dispose() {
    AppSettingsController.instance.removeListener(_onSettingsChanged);
    _scroll.removeListener(_onScroll);
    _scrollDebounce?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onSettingsChanged() {
    _marksCache = null;
    setState(() => _marks = _loadVisibleRange());
  }

  /// 由月份 index 转为该月首日 DateTime。
  DateTime _monthAt(int index) => DateTime(
        _anchorMonth.year,
        _anchorMonth.month + index,
        1,
      );

  /// 由 DateTime 转为月份 index。
  int _indexOf(DateTime month) {
    final years = month.year - _anchorMonth.year;
    final months = month.month - _anchorMonth.month;
    return years * 12 + months;
  }

  Future<_MarkSet> _loadRange(int fromIndex, int toIndex) async {
    final userId = await getIt<CurrentUser>().id();
    final repo = getIt<RecordRepository>();
    final from = _monthAt(fromIndex);
    final to = DateTime(
      _monthAt(toIndex + 1).year,
      _monthAt(toIndex + 1).month,
      0,
    );

    final days = await repo.periodDaysByRange(userId, from: from, to: to);
    final preds = await repo.predictionsByRange(userId, from: from, to: to);
    final sexRows = await repo.sexByRange(userId, from: from, to: to);
    final sexDates = sexRows.map((s) => cycle.dateOnly(s.date)).toSet();

    final byDate = <DateTime, _DayMark>{};
    for (final d in days) {
      final key = cycle.dateOnly(d.date);
      if (d.isPeriod) {
        byDate[key] = _DayMark(mark: _Mark.period, flow: d.flowLevel, hasSex: sexDates.contains(key));
      }
    }
    final periodDates = days.where((d) => d.isPeriod).map((d) => cycle.dateOnly(d.date)).toSet();

    // 易孕期（teal 区间）：从 windowStart 到 windowEnd 的完整连续区间，
    // 而不是只标记起止两个端点。
    final windowStarts = preds
        .where((p) => p.predictedEvent == 'windowStart')
        .map((p) => cycle.dateOnly(p.predictedDate))
        .toList()
      ..sort();
    final windowEnds = preds
        .where((p) => p.predictedEvent == 'windowEnd')
        .map((p) => cycle.dateOnly(p.predictedDate))
        .toList()
      ..sort();
    for (var i = 0;
        i < windowStarts.length && i < windowEnds.length;
        i++) {
      final s = windowStarts[i];
      final e = windowEnds[i];
      if (e.isBefore(s)) continue;
      var d = s;
      while (!d.isAfter(e)) {
        final key = cycle.dateOnly(d);
        if (!periodDates.contains(key)) {
          byDate.putIfAbsent(
            key,
            () => _DayMark(mark: _Mark.window, hasSex: sexDates.contains(key)),
          );
        }
        d = d.add(const Duration(days: 1));
      }
    }

    // 单点标记：ovulation（琥珀）和 nextPeriod（浅红），
    // 优先级高于 window，覆盖同日期的 teal。
    for (final p in preds) {
      final key = cycle.dateOnly(p.predictedDate);
      if (periodDates.contains(key)) continue;
      final existing = byDate[key];
      final _Mark? mark = switch (p.predictedEvent) {
        'ovulation' => _Mark.ovulation,
        'nextPeriod' => _Mark.predictedPeriod,
        _ => null,
      };
      if (mark == null) continue;
      if (existing == null || existing.mark == _Mark.window) {
        byDate[key] = _DayMark(mark: mark, hasSex: sexDates.contains(key));
      }
    }

    for (final sd in sexDates) {
      byDate.putIfAbsent(sd, () => _DayMark(hasSex: true));
    }

    _loadedFromIndex = fromIndex;
    _loadedToIndex = toIndex;
    return _MarkSet(marks: byDate);
  }

  Future<_MarkSet> _loadVisibleRange() async {
    // 基于 ScrollController 的位置估算当前可见 index 范围。
    // 每个 _MonthBlock 高度不固定，这里保守地以 ±3 个月为缓冲。
    final center = _currentCenterIndex();
    return _loadRange(center - 3, center + 3);
  }

  /// 估算 ScrollController 当前中心对应的月份 index。
  int _currentCenterIndex() {
    if (!_scroll.hasClients) return 0;
    // 粗略估算：假设屏幕中心处的 item 为 center index。
    // 实际每个月高度不同，但滚动时会触发 debounce 重新加载，误差可接受。
    final offset = _scroll.offset;
    final viewportCenter = offset + _scroll.position.viewportDimension / 2;
    final estimatedIndex = (viewportCenter / _monthHeightPx).round() - kMonthRange;
    return estimatedIndex.clamp(-kMonthRange, kMonthRange);
  }

  void _onScroll() {
    _scrollDebounce?.cancel();
    _scrollDebounce = Timer(const Duration(milliseconds: 120), () {
      if (!mounted) return;
      final center = _currentCenterIndex();
      // 若已加载范围不再覆盖中心 ±2 个月，则重新加载
      if (center - 2 < _loadedFromIndex || center + 2 > _loadedToIndex) {
        setState(() {
          _marks = _loadRange(center - 3, center + 3);
        });
      } else {
        // 仅刷新 AppBar 标题
        setState(() {});
      }
    });
  }

  /// 让指定月份显示在屏幕底部（若目标位置超出列表末尾则 clamp 到最底，
  /// 此时该月会落在列表顶部附近）。
  /// [animate] 为 true 时平滑滚动；否则直接跳转。
  Future<void> _jumpToBottom(int index, {bool animate = false}) async {
    if (!_scroll.hasClients) {
      // ListView 尚未挂载（可能在加载 loading 态），下帧重试。
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _jumpToBottom(index, animate: animate),
      );
      return;
    }
    final vh = _scroll.position.viewportDimension;
    // 让 index 月的块底边刚好贴住屏幕底部。
    final targetOffset =
        (index + kMonthRange) * _monthHeightPx + _monthHeightPx - vh;
    final max = _scroll.position.maxScrollExtent;
    final clamped = targetOffset.clamp(0.0, max).toDouble();
    if (animate) {
      await _scroll.animateTo(
        clamped,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scroll.jumpTo(clamped);
    }
  }

  /// 弹出「选择年月」对话框，选中年月后滚到该月（置底）。
  /// 有追踪记录的月份会在格子上以小圆点标记。
  Future<void> _pickMonth() async {
    final now = DateTime.now();
    final maxMonth = DateTime(now.year, now.month, 1);
    final minYear = _MonthPickerDialog._kMonthPickerMinYear;
    // 加载全部记录日期，折叠成「年份-月份」集合作为标记。
    final userId = await getIt<CurrentUser>().id();
    final repo = getIt<RecordRepository>();
    final recordDates = await repo.datesWithRecords(
      userId,
      from: DateTime(minYear, 1, 1),
      to: maxMonth,
    );
    final markedMonths = recordDates
        .map((d) => '${d.year}-${d.month}')
        .toSet();
    if (!mounted) return;

    final target = await showDialog<DateTime>(
      context: context,
      builder: (_) => _MonthPickerDialog(
        initial: _monthAt(_currentCenterIndex()),
        maxMonth: maxMonth,
        markedMonths: markedMonths,
      ),
    );
    if (target == null || !mounted) return;
    _jumpToBottom(
      _indexOf(DateTime(target.year, target.month, 1)),
      animate: true,
    );
  }

  Future<void> _openDay(DateTime day) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TrackPage(initialDate: day),
        fullscreenDialog: true,
      ),
    );
    if (!mounted) return;
    setState(() => _selected = day);
    // 强制刷新一次可见范围的数据（记录可能刚改过）
    setState(() => _marks = _loadVisibleRange());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // 每月块高度随屏宽变化，必须与 itemExtent、滚动定位共用同一数值。
    final monthHeight = _monthBlockHeight(MediaQuery.sizeOf(context).width);
    _monthHeightPx = monthHeight;
    final centerIndex = _currentCenterIndex();
    final centerMonth = _monthAt(centerIndex);

    return Scaffold(
      appBar: AppBar(
        title: InkWell(
          onTap: _pickMonth,
          borderRadius: BorderRadius.circular(AppRadius.xs),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  DateFormat.yMMMM(dateLocale(context)).format(centerMonth),
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(width: 4),
                const Icon(Icons.arrow_drop_down, size: 20),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.today),
            tooltip: l10n.backToToday,
            onPressed: () => _jumpToBottom(0, animate: true),
          ),
        ],
      ),
      body: FutureBuilder<_MarkSet>(
        future: _marks,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done && _marksCache == null) {
            return const _CalendarSkeleton();
          }
          final set = snap.data ?? _marksCache;
          if (set == null) {
            return const _CalendarSkeleton();
          }
          _marksCache = set;

          return Column(
            children: [
              Expanded(
                child: RefreshIndicator(
                  onRefresh: () async {
                    _loadedFromIndex = -9999;
                    setState(() => _marks = _loadVisibleRange());
                  },
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemExtent: monthHeight,
                    itemCount: kMonthRange * 2 + 1,
                    itemBuilder: (context, i) {
                      final index = i - kMonthRange;
                      if (index < -kMonthRange || index > kMonthRange) {
                        return const SizedBox.shrink();
                      }
                      return SizedBox(
                        height: monthHeight,
                        child: _MonthBlock(
                          month: _monthAt(index),
                          marks: set.marks,
                          selected: _selected,
                          onSelect: _openDay,
                        ),
                      );
                    },
                  ),
                ),
              ),
              const _LegendBar(),
            ],
          );
        },
      ),
    );
  }
}

class _MarkSet {
  const _MarkSet({required this.marks});
  final Map<DateTime, _DayMark> marks;
}

/// 日历首次加载骨架：标题条 + 周首 + 6 行日期格。
class _CalendarSkeleton extends StatelessWidget {
  const _CalendarSkeleton();

  @override
  Widget build(BuildContext context) {
    return SkeletonPulse(
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: Column(
          children: [
            const SkeletonBox(
              width: 132,
              height: 24,
              radius: AppRadius.xs,
            ),
            const SizedBox(height: 22),
            Row(
              children: [
                for (var i = 0; i < 7; i++)
                  const Expanded(
                    child: Center(child: SkeletonBox(width: 14, height: 10)),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            for (var row = 0; row < 6; row++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    for (var i = 0; i < 7; i++)
                      const Expanded(
                        child: Center(
                          child: SkeletonBox(height: 36, radius: AppRadius.s),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _MonthBlock extends StatelessWidget {
  const _MonthBlock({
    required this.month,
    required this.marks,
    required this.selected,
    required this.onSelect,
  });
  final DateTime month;
  final Map<DateTime, _DayMark> marks;
  final DateTime? selected;
  final ValueChanged<DateTime> onSelect;

  @override
  Widget build(BuildContext context) {
    final first = DateTime(month.year, month.month, 1);
    final daysInMonth = DateTime(month.year, month.month + 1, 0).day;
    final leading = (first.weekday - 1 + 7) % 7;

    final cells = <DateTime?>[];
    for (var i = 0; i < leading; i++) {
      cells.add(null);
    }
    for (var d = 1; d <= daysInMonth; d++) {
      cells.add(DateTime(month.year, month.month, d));
    }
    // 各月 4~6 行不等，统一补齐到 6 行（42 格）占位，
    // 让每个月块高度一致，itemExtent 与滚动定位才能对齐。
    while (cells.length < 42) {
      cells.add(null);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 48,
            child: Center(
              child: Text(
                DateFormat.yMMMM(dateLocale(context)).format(month),
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: AppColors.brand,
                    ),
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(height: 20, child: _WeekdayHeader()),
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 7,
            childAspectRatio: 1.1,
            padding: EdgeInsets.zero,
            children: [
              for (final date in cells)
                _DayCell(
                  date: date,
                  mark: date != null ? marks[cycle.dateOnly(date)] : null,
                  isToday: date != null && cycle.dateOnly(DateTime.now()) == cycle.dateOnly(date),
                  selected: date != null && selected != null && cycle.dateOnly(selected!) == cycle.dateOnly(date),
                  onTap: date != null ? () => onSelect(date) : null,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _WeekdayHeader extends StatelessWidget {
  const _WeekdayHeader();

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final labels = weekdayShortLabels(context);
    return Row(
      children: [
        for (final l in labels)
          Expanded(
            child: Center(
              child: Text(l,
                  style: t.textTheme.labelMedium
                      ?.copyWith(color: t.colorScheme.outline)),
            ),
          ),
      ],
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.date,
    required this.mark,
    required this.isToday,
    required this.selected,
    required this.onTap,
  });

  final DateTime? date;
  final _DayMark? mark;
  final bool isToday;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    if (date == null) return const SizedBox.shrink();
    final t = Theme.of(context);
    final brightness = t.brightness;
    final m = mark?.mark ?? _Mark.blank;

    Color bg = Colors.transparent;
    Color fg = t.colorScheme.onSurface;
    BoxBorder? border;

    switch (m) {
      case _Mark.period:
        bg = AppColors.danger;
        fg = brightness.onBlock(AppColors.danger);
      case _Mark.predictedPeriod:
        bg = brightness.softBg(AppColors.danger);
        fg = AppColors.danger;
      case _Mark.ovulation:
        bg = brightness.softBg(AppColors.amber, lightAlpha: 0.65, darkAlpha: 0.8);
        fg = brightness.onBlock(AppColors.amber);
      case _Mark.window:
        bg = brightness.softBg(AppColors.teal);
        fg = AppColors.teal;
      case _Mark.blank:
        break;
    }

    if (selected) {
      // 选中日期：非经期用 brand 实心填充（与跟踪页周条一致）；
      // 经期保留红色底（不丢语义），改用白色内描边标识选中。
      if (m == _Mark.period) {
        border = Border.all(color: Colors.white, width: 2);
      } else {
        bg = AppColors.brand;
        fg = Colors.white;
        border = null;
      }
    } else if (isToday) {
      // 今天：仅描边 + 浅底，与「选中」的实心态区分开。
      if (m == _Mark.blank) {
        bg = brightness.softBg(AppColors.brand);
        fg = AppColors.brand;
      }
      border = Border.all(color: AppColors.brand, width: 1.6);
    }

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.s),
      child: Container(
        margin: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppRadius.s),
          border: border,
        ),
        alignment: Alignment.center,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              '${date!.day}',
              style: TextStyle(
                color: fg,
                fontWeight: isToday || selected || m == _Mark.period
                    ? FontWeight.w700
                    : null,
              ),
            ),
            if (m == _Mark.period && mark?.flow != null)
              Icon(
                Icons.water_drop,
                size: 10,
                color: fg.withValues(alpha: 0.9),
              )
            else if (mark?.hasSex == true)
              Container(
                width: 6,
                height: 6,
                margin: const EdgeInsets.only(top: 2),
                decoration: BoxDecoration(
                  color: m == _Mark.blank ? AppColors.teal : fg.withValues(alpha: 0.9),
                  shape: BoxShape.circle,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 日历底部颜色图例：说明各颜色块代表的周期阶段。
class _LegendBar extends StatelessWidget {
  const _LegendBar();

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final labels = [
      _LegendItem(color: AppColors.danger, label: l10n.legendPeriod),
      _LegendItem(
        color: t.brightness.softBg(AppColors.danger),
        label: l10n.legendPredictedPeriod,
      ),
      _LegendItem(color: AppColors.teal, label: l10n.legendFertileWindow),
      _LegendItem(
        color: t.brightness.softBg(AppColors.amber,
            lightAlpha: 0.65, darkAlpha: 0.8),
        label: l10n.legendOvulation,
      ),
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: t.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppRadius.l),
        ),
        border: Border(
          top: BorderSide(color: t.colorScheme.outlineVariant),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: labels,
      ),
    );
  }
}

class _LegendItem extends StatelessWidget {
  const _LegendItem({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          margin: const EdgeInsets.only(right: 6),
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
          ),
        ),
        Text(
          label,
          style: t.textTheme.bodySmall,
        ),
      ],
    );
  }
}

/// 「选择年月」对话框：年份用左右箭头切换，下方 1~12 月宫格点选。
/// 可选范围下限为 [_kMonthPickerMinYear]，上限为 [maxMonth]（即当月），
/// 超过当月的月份禁用。有追踪记录的月份在格子右上角画小圆点。
class _MonthPickerDialog extends StatefulWidget {
  const _MonthPickerDialog({
    required this.initial,
    required this.maxMonth,
    this.markedMonths = const {},
  });

  /// 年份可选下限。
  static const int _kMonthPickerMinYear = 2000;

  /// 当前中心月，用作初始年份与高亮。
  final DateTime initial;

  /// 可选的最大月份（当月）。
  final DateTime maxMonth;

  /// 有追踪记录的月份集合，元素格式 `yyyy-M`（如 `2026-9`）。
  final Set<String> markedMonths;

  @override
  State<_MonthPickerDialog> createState() => _MonthPickerDialogState();
}

class _MonthPickerDialogState extends State<_MonthPickerDialog> {
  // 年份可选下限（与 widget 静态常量保持一致）。
  static const int _minYear = _MonthPickerDialog._kMonthPickerMinYear;

  late int _year;

  @override
  void initState() {
    super.initState();
    _year = widget.initial.year.clamp(_minYear, widget.maxMonth.year);
  }

  void _changeYear(int delta) {
    setState(() {
      _year = (_year + delta).clamp(_minYear, widget.maxMonth.year);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final locale = dateLocale(context);
    final canPrev = _year > _minYear;
    final canNext = _year < widget.maxMonth.year;
    final isMaxYear = _year >= widget.maxMonth.year;

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      title: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            onPressed: canPrev ? () => _changeYear(-1) : null,
          ),
          Expanded(
            child: Center(
              child: Text(
                '$_year',
                style: t.textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            onPressed: canNext ? () => _changeYear(1) : null,
          ),
        ],
      ),
      content: SizedBox(
        width: 320,
        child: GridView.count(
          shrinkWrap: true,
          crossAxisCount: 3,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          childAspectRatio: 1.7,
          physics: const NeverScrollableScrollPhysics(),
          children: [
            for (var m = 1; m <= 12; m++)
              _monthCell(locale, DateTime(_year, m, 1), isMaxYear),
          ],
        ),
      ),
    );
  }

  Widget _monthCell(String locale, DateTime month, bool isMaxYear) {
    final t = Theme.of(context);
    final enabled = !month.isAfter(widget.maxMonth);
    final isSelected = month.year == widget.initial.year &&
        month.month == widget.initial.month &&
        enabled;
    final hasRecord =
        widget.markedMonths.contains('${month.year}-${month.month}');
    final bg = isSelected
        ? AppColors.brand
        : enabled
            ? t.colorScheme.surfaceContainerHighest
            : t.colorScheme.surfaceContainerHighest
                .withValues(alpha: 0.35);
    final fg = isSelected
        ? Colors.white
        : enabled
            ? t.colorScheme.onSurface
            : t.colorScheme.outline.withValues(alpha: 0.5);
    // 有记录标记点的颜色：选中格用白，启用格用品牌色，禁用格淡化。
    final dotColor = isSelected
        ? Colors.white
        : enabled
            ? AppColors.brand
            : t.colorScheme.outline.withValues(alpha: 0.5);

    return InkWell(
      onTap: enabled
          ? () => Navigator.of(context).pop(month)
          : null,
      borderRadius: BorderRadius.circular(AppRadius.s),
      child: Container(
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppRadius.s),
          boxShadow: isSelected
              ? AppShadows.accent(t.brightness, AppColors.brand)
              : null,
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Text(
              DateFormat('MMM', locale).format(month),
              style: TextStyle(
                color: fg,
                fontWeight:
                    isSelected || (isMaxYear && month.month == widget.maxMonth.month)
                        ? FontWeight.w700
                        : null,
              ),
            ),
            // 右上角小圆点：标记该月有追踪记录（常用提示点样式）。
            if (hasRecord)
              Positioned(
                top: 5,
                right: 5,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                    boxShadow: isSelected
                        ? [BoxShadow(color: Colors.black26, blurRadius: 2)]
                        : null,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

