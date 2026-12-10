import 'dart:math' as math;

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
import '../../prediction/prediction_service.dart';
import '../settings/cycle_personalization_page.dart';

/// 今日页：大圆环进度指示器 + 下次经期大字 + 可能的受孕日入口。
class TodayPage extends StatefulWidget {
  const TodayPage({super.key});

  @override
  State<TodayPage> createState() => _TodayPageState();
}

class _TodayPageState extends State<TodayPage> {
  late Future<_TodayState> _state;

  /// 当前选中的圆环锚点（null = 今日态）。提升到页面层，
  /// 使圆环下方的说明区域能跟随选中日期显示对应说明。
  _DayAnchor? _selected;

  @override
  void initState() {
    super.initState();
    _state = _load();
    AppSettingsController.instance.addListener(_onSettingsChanged);
  }

  @override
  void dispose() {
    AppSettingsController.instance.removeListener(_onSettingsChanged);
    super.dispose();
  }

  void _onSettingsChanged() => _refresh();

  Future<_TodayState> _load() async {
    final userId = await getIt<CurrentUser>().id();
    final info = await getIt<PredictionService>().todayInfo(userId);
    final repo = getIt<RecordRepository>();
    final starts = await repo.periodStarts(userId);
    final settings = await CycleSettings.load();
    final now = cycle.dateOnly(DateTime.now());
    final latestPeriodStart = starts.isNotEmpty ? starts.last : now;
    final periodDay = starts.isNotEmpty
        ? now.difference(starts.last).inDays + 1
        : 1;
    // 周期长度 = nextPeriodStart - latestPeriodStart（核心推导值）
    final cycleLength = info.nextPeriodStart
        .difference(latestPeriodStart)
        .inDays
        .clamp(15, 40);
    // 经期弧长度 = 从最近经期首日起"连续标记为经期"的天数。
    // 只画用户实际标记的日子；无任何标记时为 0（红色弧消失），
    // 不再回退默认 5，以免未记录的"今天"被标红。
    int periodLength;
    try {
      final confirmed = await repo.periodDaysByRange(
        userId,
        from: latestPeriodStart,
        to: latestPeriodStart.add(const Duration(days: 14)),
      );
      // 计算从 latestPeriodStart 起连续的 period day 数量
      var count = 0;
      var cursor = latestPeriodStart;
      for (final pd in confirmed) {
        if (pd.date == cursor) {
          count++;
          cursor = cursor.add(const Duration(days: 1));
        } else if (pd.date.isAfter(cursor)) {
          break; // 中间有间断，停
        }
      }
      periodLength = count;
    } catch (_) {
      periodLength = 0;
    }
    return _TodayState(
      info: info,
      periodDay: periodDay,
      showFertile: settings.showFertile,
      showOvulation: settings.showOvulation,
      latestPeriodStart: latestPeriodStart,
      cycleLength: cycleLength,
      periodLength: periodLength,
    );
  }

  void _refresh() {
    setState(() {
      _state = _load();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.currentCycleTitle)),
      body: FutureBuilder<_TodayState>(
        future: _state,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const _TodaySkeleton();
          }
          if (snap.hasError || snap.data == null) {
            return Center(
                child: Text(l10n.loadFailed(''), textAlign: TextAlign.center));
          }
          final s = snap.data!;
          return RefreshIndicator(
            onRefresh: () async => _refresh(),
            child: SingleChildScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  const SizedBox(height: 4),
                  Text(
                    DateFormat.MMMMEEEEd(dateLocale(context))
                        .format(DateTime.now()),
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.outline,
                        ),
                  ),
                  const SizedBox(height: 12),
                  Center(child: _Ring(
                    info: s.info,
                    periodDay: s.periodDay,
                    latestPeriodStart: s.latestPeriodStart,
                    cycleLength: s.cycleLength,
                    periodLength: s.periodLength,
                    showFertileIndicator: s.showFertile || s.showOvulation,
                    selected: _selected,
                    onSelectedChanged: (a) =>
                        setState(() => _selected = a),
                  )),
                  const SizedBox(height: 28),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(54),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(AppRadius.xl),
                      ),
                    ),
                    onPressed: () => RootShell.switchTo(2),
                    icon: const Icon(Icons.add),
                    label: Text(
                      l10n.howAreYouToday,
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                  const SizedBox(height: 16),
                  // 周期摘要：下次经期 / 周期长度 / 本次经期天数。
                  _CycleSummaryBar(
                    info: s.info,
                    cycleLength: s.cycleLength,
                    periodDays: s.periodLength,
                  ),
                  const SizedBox(height: 14),
                  // 选中某天时：在按钮下方显示该天的阶段说明；未选中显示今日阶段提示
                  if (_selected != null)
                    _SelectedDayCard(
                      info: s.info,
                      anchor: _selected!,
                      cycleLength: s.cycleLength,
                      onBack: () => setState(() => _selected = null),
                    )
                  else if (s.info.phase != TodayPhase.period)
                    _PhaseHint(info: s.info),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _TodayState {
  const _TodayState({
    required this.info,
    required this.periodDay,
    required this.showFertile,
    required this.showOvulation,
    required this.latestPeriodStart,
    required this.cycleLength,
    required this.periodLength,
  });

  final TodayInfo info;
  final int periodDay;
  final bool showFertile;
  final bool showOvulation;

  /// 数据库里最近一次经期首日（周期锚点）。
  final DateTime latestPeriodStart;

  /// 周期长度（从预测服务反推，15-40 天）。
  final int cycleLength;

  /// 已确认标记为经期的天数（无标记为 0）。
  final int periodLength;
}

/// 圆环上一个可点击的未来预测日锚点。
class _DayAnchor {
  const _DayAnchor({
    required this.date,
    required this.phase,
    required this.ratio,
  });

  final DateTime date;
  final TodayPhase phase;

  /// 在圆环上的位置比例 [0,1)。
  final double ratio;
}

/// 大圆环进度指示器——可交互：
/// - 一圈 gray dots 表示未来 ~40 天的预测锚点
/// - 点击任意锚点，中心日期/主文案/进度弧跳到该锚点状态
/// - 点中空白处或选中"今天"点时恢复今日态
class _Ring extends StatefulWidget {
  const _Ring({
    required this.info,
    required this.periodDay,
    required this.latestPeriodStart,
    required this.cycleLength,
    required this.periodLength,
    required this.showFertileIndicator,
    required this.selected,
    required this.onSelectedChanged,
  });

  final TodayInfo info;
  final int periodDay;

  /// 周期锚点（最近一次经期首日，数据库确认）。
  final DateTime latestPeriodStart;

  /// 完整周期长度（nextPeriodStart - latestPeriodStart）。
  final int cycleLength;

  /// 已确认标记为经期的天数（无标记为 0，则红色弧不绘制）。
  final int periodLength;

  final bool showFertileIndicator;

  /// 当前选中的锚点（null = 今日态），由页面层持有（受控组件）。
  final _DayAnchor? selected;

  /// 选中变化回调（null = 回到今日态）。
  final ValueChanged<_DayAnchor?> onSelectedChanged;

  @override
  State<_Ring> createState() => _RingState();
}

class _RingState extends State<_Ring> {
  /// 当前选中的锚点（null = 今日态），由页面层持有。
  _DayAnchor? get _selected => widget.selected;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final locale = dateLocale(context);
    final now = cycle.dateOnly(DateTime.now());
    final info = widget.info;

    // ----- 周期基准 -----
    // origin = 数据库确认的最近经期首日，是整个圆环的唯一锚点。
    final origin = cycle.dateOnly(widget.latestPeriodStart);
    final cycleLength = widget.cycleLength;
    final periodLength = widget.periodLength;

    // 基于完整周期推算锚点。
    final anchors = _buildFutureAnchors(
      now,
      info,
      origin,
      cycleLength,
      periodLength,
    );

    // 当前显示目标（选中锚点 或 今日）— 只影响中心文案和天数圆圈
    final displayDate = _selected?.date ?? now;
    final displayPhase = _selected?.phase ?? info.phase;
    // color + progress 始终跟随今日，保持圆环"本来的颜色"不变
    final color = _phaseColor(info.phase);
    final track = t.colorScheme.outlineVariant.withValues(alpha: 0.35);

    // 进度 = 今日在当前周期中的日数 / 周期长度（始终今日）
    final daysFromOrigin = now.difference(origin).inDays;
    final progress =
        (daysFromOrigin % cycleLength).clamp(0, cycleLength) / cycleLength;

    double ratioOf(DateTime d) {
      final days = d.difference(origin).inDays;
      final mod = days % cycleLength;
      return ((mod + cycleLength) % cycleLength) / cycleLength;
    }

    final fertileStartRatio = ratioOf(info.fertileStart);
    final fertileEndRatio = ratioOf(info.fertileEnd);
    final ovulationRatio = ratioOf(info.ovulation);
    final nextPeriodRatio = ratioOf(info.nextPeriodStart);

    // 中心主文案（拆成 title + date 两行）
    final isDisplayingToday = _selected == null;
    // dayN 必须基于 displayDate（选中日期 或 今日），而不是硬编码今日
    final displayDaysFromOrigin = displayDate.difference(origin).inDays;
    final dayN =
        ((displayDaysFromOrigin % cycleLength) + cycleLength) % cycleLength + 1;
    String title;
    String? bigDate; // 下一行超大日期（null = 只用 title）
    if (isDisplayingToday && info.phase == TodayPhase.period) {
      title = l10n.periodDayN(widget.periodDay);
      bigDate = null;
    } else if (displayPhase == TodayPhase.predictedPeriod) {
      title = l10n.yourNextPeriodIs;
      bigDate = DateFormat.MMMd(locale).format(
        displayDate.difference(origin).inDays < 0
            ? info.nextPeriodStart
            : origin.add(
                Duration(
                  days:
                      ((displayDate.difference(origin).inDays ~/ cycleLength) +
                          1) *
                      cycleLength,
                ),
              ),
      );
    } else if (displayPhase == TodayPhase.ovulation) {
      title = l10n.daysUntilNextPeriod;
      bigDate = l10n.daysCount(
          info.nextPeriodStart.difference(displayDate).inDays);
    } else if (displayPhase == TodayPhase.fertileWindow) {
      title = l10n.possibleFertileDays;
      bigDate = DateFormat.MMMd(locale).format(info.ovulation);
    } else if (displayPhase == TodayPhase.period) {
      title = l10n.periodDayN(dayN);
      bigDate = null;
    } else {
      final daysToNext = info.nextPeriodStart.difference(displayDate).inDays;
      if (daysToNext > 0) {
        title = l10n.daysUntilNextPeriod;
        bigDate = l10n.daysCount(daysToNext);
      } else {
        title = l10n.yourNextPeriodIs;
        bigDate = DateFormat.MMMd(locale).format(info.nextPeriodStart);
      }
    }

    final weekdayLabel = DateFormat.MMMEd(locale).format(displayDate);

    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.maxWidth * 0.85;

        // 天数圆圈跟随：选中态 → 选中的 anchor ratio；今日态 → 进度弧 progress
        final dayNRatio = _selected != null
            ? ratioOf(_selected!.date)
            : progress;
        const stroke = 44.0; // 和天数小圆圈直径相同
        final ringRadius = (size / 2) - stroke / 2;
        final dayNAngle = -math.pi / 2 + dayNRatio * 2 * math.pi;
        final dayNLeft = size / 2 + ringRadius * math.cos(dayNAngle) - 22;
        final dayNTop = size / 2 + ringRadius * math.sin(dayNAngle) - 22;

        return SizedBox(
          width: size,
          height: size,
          child: Stack(
            alignment: Alignment.center,
            children: [
              SizedBox.expand(
                child: CustomPaint(
                  painter: _RingPainter(
                    progress: progress,
                    color: color,
                    track: track,
                    // 经期弧只画到"已标记的最后一天"，并让弧停在标记日与次日之间，
                    // 避免圆头/取整让弧面多延伸到次日（如只记 4~7 号时擦到 8 号）。
                    periodRatio: periodLength <= 0
                        ? 0.0
                        : ((periodLength - 0.5) / cycleLength).clamp(0.0, 1.0),
                    fertileStartRatio: fertileStartRatio,
                    fertileEndRatio: fertileEndRatio,
                    ovulationRatio: ovulationRatio,
                    nextPeriodRatio: nextPeriodRatio,
                    showFertileBand: widget.showFertileIndicator,
                    anchors: anchors,
                    selectedRatio: _selected != null
                        ? ratioOf(_selected!.date)
                        : null,
                  ),
                ),
              ),
              // 中心日期 + 主文案（title + bigDate 两行） + 受孕日入口
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    weekdayLabel,
                    style: t.textTheme.bodyMedium?.copyWith(
                      color: t.colorScheme.outline,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: bigDate == null
                        ? t.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: color,
                          )
                        : t.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            color: color,
                          ),
                  ),
                  if (bigDate != null) ...[
                    const SizedBox(height: 4),
                    ShaderMask(
                      shaderCallback: (rect) => LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          color,
                          Color.lerp(color, Colors.black, 0.18) ?? color,
                        ],
                      ).createShader(rect),
                      blendMode: BlendMode.srcIn,
                      child: Text(
                        bigDate,
                        textAlign: TextAlign.center,
                        style: t.textTheme.displaySmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  // 今日始终显示阶段标签；其他日期提示返回今日
                  if (isDisplayingToday) _PhaseChip(info: info),
                  if (!isDisplayingToday)
                    Text(
                      l10n.backToTodayHint,
                      style: t.textTheme.bodySmall?.copyWith(
                        color: t.colorScheme.outline,
                      ),
                    ),
                ],
              ),
              // 天数圆圈：跟随当前选中的 anchor 或今日进度点
              Positioned(
                left: dayNLeft,
                top: dayNTop,
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: t.colorScheme.surface,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: t.colorScheme.outlineVariant,
                      width: 1,
                    ),
                    boxShadow: AppShadows.dot(t.brightness),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '$dayN',
                        style: t.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        l10n.dayUnitShort,
                        style: t.textTheme.labelSmall?.copyWith(height: 1),
                      ),
                    ],
                  ),
                ),
              ),
              // Hit test 层（最上层）：Positioned.fill + GestureDetector
              // 点击圆环带内的位置命中最近的 anchor。
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTapUp: (details) {
                    final localX = details.localPosition.dx;
                    final localY = details.localPosition.dy;
                    final center = Offset(size / 2, size / 2);
                    final distToCenter = math.sqrt(
                      (localX - center.dx) * (localX - center.dx) +
                          (localY - center.dy) * (localY - center.dy),
                    );

                    // 只响应圆环带内的点击（0.25r ~ 0.70r）
                    if (distToCenter < size * 0.25 ||
                        distToCenter > size * 0.95) {
                      widget.onSelectedChanged(null);
                      return;
                    }

                    // 按点击角度映射到最近的一天：锚点虽画在圆环内侧，
                    // 点击内侧或外侧色带都能选中同一角度的日期。
                    final angle = math.atan2(
                      localY - center.dy,
                      localX - center.dx,
                    );
                    var ratio = (angle + math.pi / 2) / (2 * math.pi);
                    ratio = (ratio % 1 + 1) % 1;

                    _DayAnchor? best;
                    var bestDelta = double.infinity;
                    for (final a in anchors) {
                      var d = (a.ratio - ratio).abs();
                      if (d > 0.5) d = 1 - d;
                      if (d < bestDelta) {
                        bestDelta = d;
                        best = a;
                      }
                    }

                    // 半天以内的角度偏差都算命中所属的那一天。
                    final hit = best != null &&
                        bestDelta <= 0.5 / anchors.length;
                    if (hit) {
                      if (cycle.dateOnly(best.date) == now) {
                        widget.onSelectedChanged(null);
                      } else {
                        widget.onSelectedChanged(best);
                      }
                    } else {
                      widget.onSelectedChanged(null);
                    }
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 根据 TodayInfo + 完整周期推算锚点列表。
  /// 锚点在圆环上**每天一个**：ratio 按 cycleLength 等分，每个 ratio 对应周期中的确切一天。
  /// 这样锚点在圆环上的密度 = 日历日密度，点击点 = 某一天，phase 由 _phaseOfDate 自动推算。
  List<_DayAnchor> _buildFutureAnchors(
    DateTime now,
    TodayInfo info,
    DateTime origin,
    int cycleLength,
    int periodLength,
  ) {
    final anchors = <_DayAnchor>[];

    // 每天一个锚点：ratio = i / cycleLength，i ∈ [0, cycleLength)
    for (var i = 0; i < cycleLength; i++) {
      final r = i / cycleLength;
      final date = origin.add(Duration(days: i));
      final phase = _phaseOfDate(
        date,
        info,
        origin,
        cycleLength,
        periodLength,
        now,
      );
      anchors.add(_DayAnchor(date: date, phase: phase, ratio: r));
    }

    return anchors;
  }

  /// 基于完整周期推算某一天的 phase。
  /// 优先级：已确认经期 > 排卵日 > 易孕期 > 预测经期 > normal。
  TodayPhase _phaseOfDate(
    DateTime d,
    TodayInfo info,
    DateTime origin,
    int cycleLength,
    int periodLength,
    DateTime now,
  ) {
    final df = cycle.dateOnly(d);
    final daysFromOrigin = df.difference(origin).inDays;
    if (daysFromOrigin < 0) return TodayPhase.normal;

    final dayInCycle = daysFromOrigin % cycleLength;

    // 1) 经期段：dayInCycle ∈ [0, periodLength)
    if (dayInCycle < periodLength) {
      final cycleIndex = daysFromOrigin ~/ cycleLength;
      final isCurrentCycle = cycleIndex == 0;
      if (isCurrentCycle && !df.isAfter(now)) {
        return TodayPhase.period; // 已确认
      }
      return TodayPhase.predictedPeriod;
    }

    // 2) 排卵日：用 TodayInfo.ovulation 在周期中的偏移，推算任意周期
    final ovulationOffset = cycle
        .dateOnly(info.ovulation)
        .difference(origin)
        .inDays;
    final ovDayInCycle =
        ((ovulationOffset % cycleLength) + cycleLength) % cycleLength;
    if (dayInCycle == ovDayInCycle) {
      return TodayPhase.ovulation;
    }

    // 3) 易孕期：用 fertileStart/fertileEnd 在周期中的偏移
    final fsOffset = cycle
        .dateOnly(info.fertileStart)
        .difference(origin)
        .inDays;
    final feOffset = cycle.dateOnly(info.fertileEnd).difference(origin).inDays;
    final fsDay = ((fsOffset % cycleLength) + cycleLength) % cycleLength;
    final feDay = ((feOffset % cycleLength) + cycleLength) % cycleLength;

    if (fsDay <= feDay) {
      if (dayInCycle >= fsDay && dayInCycle <= feDay) {
        return TodayPhase.fertileWindow;
      }
    } else {
      // 跨周期边界
      if (dayInCycle >= fsDay || dayInCycle <= feDay) {
        return TodayPhase.fertileWindow;
      }
    }

    return TodayPhase.normal;
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.progress,
    required this.color,
    required this.track,
    required this.periodRatio,
    required this.fertileStartRatio,
    required this.fertileEndRatio,
    required this.ovulationRatio,
    required this.nextPeriodRatio,
    required this.showFertileBand,
    required this.anchors,
    required this.selectedRatio,
  });

  final double progress;
  final Color color;
  final Color track;
  final double periodRatio;
  final double fertileStartRatio;
  final double fertileEndRatio;
  final double ovulationRatio;
  final double nextPeriodRatio;
  final bool showFertileBand;

  /// 圆环上要画的未来预测日锚点。
  final List<_DayAnchor> anchors;

  /// 当前选中锚点在圆环上的比例 [0,1)，null 表示今日态无选中。
  final double? selectedRatio;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide / 2;
    const stroke = 44.0;
    const dotRadius = 4.5;
    final ring = Rect.fromCircle(center: center, radius: radius - stroke / 2);
    const startAngle = -math.pi / 2;

    // 锚点 / 关键标记统一画在圆环内侧（靠圆心一侧），不再压在色带中心线上。
    final markerRadius = radius - stroke - dotRadius - 2;

    final trackPaint = Paint()
      ..color = track
      ..strokeWidth = stroke
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;

    // 1) 底色圈
    canvas.drawCircle(center, radius - stroke / 2, trackPaint);

    // 1.5) 经期弧段（danger 渐变红，固定位置 0 ~ periodRatio）
    if (periodRatio > 0) {
      // 圆头会在弧段两端各向外延伸半个线宽（约一个锚点间距），
      // 末端会盖住下一天、始端会盖住上一天的锚点；
      // 两端各收回一个圆头弧度，让圆头外缘正好落在原区间端点，不再越界。
      final capAngle = (stroke / 2) / (ring.width / 2);
      final sweep = math.max(0.0, periodRatio * 2 * math.pi - 2 * capAngle);
      final periodPaint = Paint()
        ..shader = AppGradients.period.createShader(ring)
        ..strokeWidth = stroke
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;
      canvas.drawArc(
        ring,
        startAngle + capAngle,
        sweep,
        false,
        periodPaint,
      );
    }

    if (showFertileBand) {
      // 2) 受孕期弧段（teal 半透明底色，宽一点让它看起来是在底下）
      final fertilePaint = Paint()
        ..color = AppColors.teal.withValues(alpha: 0.35)
        ..strokeWidth = stroke + 2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round;

      void drawArcSegment(double fromRatio, double toRatio) {
        if (toRatio <= fromRatio) return;
        canvas.drawArc(
          ring,
          startAngle + fromRatio * 2 * math.pi,
          (toRatio - fromRatio) * 2 * math.pi,
          false,
          fertilePaint,
        );
      }

      if (fertileStartRatio <= fertileEndRatio) {
        drawArcSegment(fertileStartRatio, fertileEndRatio);
      } else {
        drawArcSegment(fertileStartRatio, 1.0);
        drawArcSegment(0.0, fertileEndRatio);
      }
    }

    // 3) 普通日进度弧已取消绘制（原先用普通日颜色/紫色描绘，与灰色轨道色差明显）。
    //    现在普通日不额外上色，圆弧与底色轨道融为一体；今天的进度位置
    //    仍由天数圆圈（跟随 progress）与锚点表达，不再依赖这段弧。
    //    （color / progress 参数保留：shouldRepaint 仍以它们判断是否重绘。）

    // 4) 均匀分布的可点击锚点：默认灰色小圆点（phase 由 arc + 关键标记点表达）；
    //    经期日期（红色弧段上的已确认经期日）改用圆角矩形标记，
    //    与其余日期的圆点区分开，读起来更像"日期格子"。
    for (final a in anchors) {
      final ratio = a.ratio;
      final isSelected =
          selectedRatio != null && (ratio - selectedRatio!).abs() < 0.01;

      // 统一灰色 phase 独立表达
      final dotColor = isSelected ? AppColors.brand : const Color(0xFFBDBDBD);

      final angle = ratio * 2 * math.pi + startAngle;
      final dotR = isSelected ? dotRadius + 2 : dotRadius - 1;
      final dx = center.dx + markerRadius * math.cos(angle);
      final dy = center.dy + markerRadius * math.sin(angle);

      final markerPaint = Paint()
        ..color = dotColor
        ..style = PaintingStyle.fill;

      if (a.phase == TodayPhase.period) {
        // 经期日期：圆角矩形（比圆点略大，更醒目）。
        final side = dotR * 2 + 3;
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset(dx, dy),
              width: side,
              height: side,
            ),
            const Radius.circular(3),
          ),
          markerPaint,
        );
      } else {
        canvas.drawCircle(Offset(dx, dy), dotR, markerPaint);
      }

      if (isSelected) {
        // 柔光外圈（品牌色半透明，模拟发光）
        canvas.drawCircle(
          Offset(dx, dy),
          dotR + 6,
          Paint()
            ..color = AppColors.brand.withValues(alpha: 0.20)
            ..style = PaintingStyle.fill,
        );
        // 白色描边强化选中态
        canvas.drawCircle(
          Offset(dx, dy),
          dotR + 2.5,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.8,
        );
      }
    }

    // 5) 关键标记点（排卵日 / 下次经期）
    if (showFertileBand) {
      _drawAngleDot(
        canvas,
        center,
        radius,
        startAngle + ovulationRatio * 2 * math.pi,
        AppColors.amber,
        dotRadius,
      );
      _drawAngleDot(
        canvas,
        center,
        radius,
        startAngle + nextPeriodRatio * 2 * math.pi,
        AppColors.danger,
        dotRadius + 1.5,
      );
    }
  }

  void _drawAngleDot(
    Canvas canvas,
    Offset center,
    double ringRadius,
    double angle,
    Color color,
    double dotR,
  ) {
    const stroke = 44.0;
    // 与锚点一致：画在圆环内侧，并让点外缘与色带内缘留 2px 间距。
    final markerRadius = ringRadius - stroke - dotR - 2;
    final dx = center.dx + markerRadius * math.cos(angle);
    final dy = center.dy + markerRadius * math.sin(angle);
    // 柔光外圈
    canvas.drawCircle(
      Offset(dx, dy),
      dotR + 4,
      Paint()
        ..color = color.withValues(alpha: 0.25)
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(
      Offset(dx, dy),
      dotR,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill,
    );
    canvas.drawCircle(
      Offset(dx, dy),
      dotR + 1.5,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _RingPainter oldDelegate) =>
      progress != oldDelegate.progress ||
      color != oldDelegate.color ||
      track != oldDelegate.track ||
      periodRatio != oldDelegate.periodRatio ||
      fertileStartRatio != oldDelegate.fertileStartRatio ||
      fertileEndRatio != oldDelegate.fertileEndRatio ||
      ovulationRatio != oldDelegate.ovulationRatio ||
      nextPeriodRatio != oldDelegate.nextPeriodRatio ||
      showFertileBand != oldDelegate.showFertileBand ||
      anchors != oldDelegate.anchors ||
      selectedRatio != oldDelegate.selectedRatio;
}

/// 周期摘要条：下次经期 / 周期长度 / 本次经期天数。
class _CycleSummaryBar extends StatelessWidget {
  const _CycleSummaryBar({
    required this.info,
    required this.cycleLength,
    required this.periodDays,
  });

  final TodayInfo info;
  final int cycleLength;
  final int periodDays;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final next =
        DateFormat.MMMd(dateLocale(context)).format(info.nextPeriodStart);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        color: t.cardTheme.color,
        borderRadius: BorderRadius.circular(AppRadius.l),
        border: Border.all(
          color: t.brightness == Brightness.dark
              ? Colors.white.withValues(alpha: 0.07)
              : Colors.black.withValues(alpha: 0.05),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _SummaryCell(
              label: l10n.summaryNextPeriod,
              value: next,
              color: AppColors.danger,
            ),
          ),
          _SummaryDivider(color: t.colorScheme.outlineVariant),
          Expanded(
            child: _SummaryCell(
              label: l10n.summaryCycleLength,
              value: '$cycleLength',
              unit: l10n.dayUnit,
              color: AppColors.brand,
            ),
          ),
          _SummaryDivider(color: t.colorScheme.outlineVariant),
          Expanded(
            child: _SummaryCell(
              label: l10n.summaryPeriodDays,
              value: periodDays > 0 ? '$periodDays' : '—',
              unit: periodDays > 0 ? l10n.dayUnit : null,
              color: AppColors.teal,
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryDivider extends StatelessWidget {
  const _SummaryDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        width: 1,
        height: 28,
        color: color.withValues(alpha: 0.6),
      );
}

class _SummaryCell extends StatelessWidget {
  const _SummaryCell({
    required this.label,
    required this.value,
    required this.color,
    this.unit,
  });

  final String label;
  final String value;
  final String? unit;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: t.textTheme.bodySmall?.copyWith(color: t.colorScheme.outline),
        ),
        const SizedBox(height: 4),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              value,
              style: t.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
            if (unit != null) ...[
              const SizedBox(width: 2),
              Text(
                unit!,
                style: t.textTheme.labelSmall
                    ?.copyWith(color: t.colorScheme.outline),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _PhaseChip extends StatelessWidget {
  const _PhaseChip({required this.info});

  final TodayInfo info;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final color = _phaseColor(info.phase);
    final borderAlpha = t.brightness == Brightness.dark ? 0.7 : 0.5;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.s),
        border: Border.all(color: color.withValues(alpha: borderAlpha)),
      ),
      child: Text(
        info.isPredicted ? l10n.predictedChip : l10n.confirmedChip,
        style: t.textTheme.labelMedium?.copyWith(color: color),
      ),
    );
  }
}

class _PhaseHint extends StatelessWidget {
  const _PhaseHint({required this.info});

  final TodayInfo info;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final color = _phaseColor(info.phase);
    final bgAlpha = t.brightness == Brightness.dark ? 0.2 : 0.08;
    final now = cycle.dateOnly(DateTime.now());
    final daysToOvulation = now.difference(info.ovulation).inDays;
    final subtitle = switch (info.phase) {
      TodayPhase.predictedPeriod =>
        l10n.predictedPeriodSubtitle(info.confidenceRangeDays),
      TodayPhase.ovulation => l10n.ovulationSubtitle,
      TodayPhase.fertileWindow => daysToOvulation == 0
          ? l10n.fertileWindowSubtitleToday
          : l10n.fertileWindowSubtitleInDays(-daysToOvulation),
      TodayPhase.normal =>
        l10n.normalSubtitle(info.nextPeriodStart.difference(now).inDays),
      TodayPhase.period => '',
    };
    return Container(
      decoration: BoxDecoration(
        color: color.withValues(alpha: bgAlpha),
        borderRadius: BorderRadius.circular(AppRadius.l),
        border: Border.all(
          color: color.withValues(
            alpha: t.brightness == Brightness.dark ? 0.35 : 0.18,
          ),
        ),
      ),
      padding: const EdgeInsets.all(14),
      child: Row(
        children: [
          Icon(Icons.insights_outlined, color: color),
          const SizedBox(width: 12),
          Expanded(child: Text(subtitle, style: t.textTheme.bodyMedium)),
        ],
      ),
    );
  }
}

/// 选中某天时，显示在圆环下方（按钮之下）的阶段说明卡片。
/// 与截图风格一致：阶段色文字 + 多行解释说明，附「回到今日」入口。
class _SelectedDayCard extends StatelessWidget {
  const _SelectedDayCard({
    required this.info,
    required this.anchor,
    required this.cycleLength,
    required this.onBack,
  });

  final TodayInfo info;
  final _DayAnchor anchor;
  final int cycleLength;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final l10n = AppLocalizations.of(context);
    final color = _phaseColor(anchor.phase);
    final df = DateFormat.MMMd(dateLocale(context));
    final dayN = (anchor.ratio * cycleLength + 1).round();
    final description = _phaseDescription(
      l10n,
      info,
      anchor.phase,
      anchor.date,
      dayN,
    );
    final bgAlpha = t.brightness == Brightness.dark ? 0.2 : 0.08;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: bgAlpha),
        borderRadius: BorderRadius.circular(AppRadius.l),
        border: Border.all(
          color: color.withValues(
            alpha: t.brightness == Brightness.dark ? 0.35 : 0.18,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                _phaseIcon(anchor.phase),
                color: color,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  df.format(anchor.date),
                  style: t.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: color,
                  ),
                ),
              ),
              InkWell(
                onTap: onBack,
                borderRadius: BorderRadius.circular(AppRadius.s),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: Text(
                    l10n.backToTodayHint,
                    style: t.textTheme.labelSmall?.copyWith(
                      color: t.colorScheme.outline,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            description,
            style: t.textTheme.bodyMedium?.copyWith(
              color: color,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

IconData _phaseIcon(TodayPhase phase) => switch (phase) {
  TodayPhase.period => Icons.water_drop,
  TodayPhase.predictedPeriod => Icons.event_available,
  TodayPhase.ovulation => Icons.brightness_5,
  TodayPhase.fertileWindow => Icons.auto_awesome,
  TodayPhase.normal => Icons.calendar_today,
};

Color _phaseColor(TodayPhase phase) => switch (phase) {
  TodayPhase.period => AppColors.danger,
  TodayPhase.predictedPeriod => AppColors.danger.withValues(alpha: 0.7),
  TodayPhase.ovulation => AppColors.amber,
  TodayPhase.fertileWindow => AppColors.teal,
  // 普通日 = 中性灰（与未选中锚点的灰色一致），不再用品牌紫，
  // 也让「经期结束→今天」的进度弧在普通日时显示为灰色。
  TodayPhase.normal => const Color(0xFFBDBDBD),
};

/// 点击某天时，该天阶段标题下方显示的说明文字。
/// 普通日返回灰色占位说明；受孕日按距排卵天数分「今天/还有 n 天」。
String _phaseDescription(
  AppLocalizations l10n,
  TodayInfo info,
  TodayPhase phase,
  DateTime displayDate,
  int dayN,
) {
  switch (phase) {
    case TodayPhase.period:
      return l10n.phaseDescPeriod(dayN);
    case TodayPhase.predictedPeriod:
      return l10n.phaseDescPredictedPeriod;
    case TodayPhase.ovulation:
      return l10n.phaseDescOvulation;
    case TodayPhase.fertileWindow:
      final daysToOvulation = info.ovulation.difference(displayDate).inDays;
      return daysToOvulation <= 0
          ? l10n.phaseDescFertileWindowToday
          : l10n.phaseDescFertileWindowInDays(daysToOvulation);
    case TodayPhase.normal:
      final daysToNext =
          info.nextPeriodStart.difference(displayDate).inDays;
      return l10n.phaseDescNormal(daysToNext < 0 ? 0 : daysToNext);
  }
}

/// 今日页首屏骨架：圆环 + 主按钮 + 提示卡的占位。
/// 与真实布局同尺寸，加载完成后不产生跳动。
class _TodaySkeleton extends StatelessWidget {
  const _TodaySkeleton();

  @override
  Widget build(BuildContext context) {
    return SkeletonPulse(
      child: SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 52, 20, 24),
        child: Column(
          children: [
            FractionallySizedBox(
              widthFactor: 0.85,
              child: AspectRatio(
                aspectRatio: 1,
                child: const SkeletonBox(shape: BoxShape.circle),
              ),
            ),
            const SizedBox(height: 28),
            const SkeletonBox(height: 54, radius: AppRadius.xl),
            const SizedBox(height: 16),
            const SkeletonBox(height: 62, radius: AppRadius.l),
          ],
        ),
      ),
    );
  }
}
