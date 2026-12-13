// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/chat_reveal.dart';
import '../../state/chat_state.dart';
import '../theme/theme.dart';

/// 滑轨的几何:轨道、刻度、手柄、收起态竖条都以条带右缘往左 [axis] 为轴,
/// 展开与收起因此在同一条线上交接。
abstract final class HistoryRailMetrics {
  /// 滑轨条带宽。
  static const strip = 48.0;

  /// 轴线离右缘的距离。
  static const axis = 15.0;

  /// 轨道上下留白。
  static const inset = 8.0;

  /// 收起态竖条。
  static const pillWidth = 6.0;
  static const pillHeight = 88.0;
  static const pillThumb = 20.0;

  /// 收起时的触摸高度:竖条只有 6dp 宽,点不准。
  static const pillHit = 104.0;

  /// 展开轨道占对话区高度的比例:上下各留 13%(跟原型一致)。
  static const railFraction = 0.74;

  /// 固定配色(跟复刻原型一致,不随主题变)。
  static const pillTrack = Color(0xffe4e7eb);
  static const blue = Color(0xff3a7afe);
  static const railTrack = Color(0xffccd2dc);
  static const tick = Color(0xffcbd1da);
  static const thumbRing = Color(0xffbcd6ff);
}

/// 对话页右缘的历史滑轨。平时是一根小竖条;长按展开成滑轨,拖动在我发的消息
/// 之间选一条,松手跳到那条消息——[ChatReveal] 把那条提示送到列表顶部。
class HistoryRail extends ConsumerStatefulWidget {
  const HistoryRail({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<HistoryRail> createState() => _HistoryRailState();
}

class _HistoryRailState extends ConsumerState<HistoryRail> {
  final _axisKey = GlobalKey();

  bool _expanded = false;

  /// 选中的节点;null 跟着最新一条。
  int? _selected;

  /// 拖动中手指在轨道上的位置(0..1);松手才跳转。
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(chatProvider(widget.sessionId).select((s) => s.items));
    final nodes = <UserChatItem>[
      for (final item in items)
        if (item is UserChatItem && item.sourceKind == 'user') item,
    ];
    if (nodes.isEmpty) return const SizedBox.shrink();
    final count = nodes.length;
    final index = (_selected ?? count - 1).clamp(0, count - 1);
    final fraction = _drag ?? (count > 1 ? index / (count - 1) : 0.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight;
        final railHeight = height * HistoryRailMetrics.railFraction;
        final railTop = (height - railHeight) / 2;
        final hitTop = _expanded ? railTop : (height - HistoryRailMetrics.pillHit) / 2;
        final hitHeight = _expanded ? railHeight : HistoryRailMetrics.pillHit;
        return Stack(
          children: [
            // 轨道轴线:把手指位置换算成 0..1。收起时也在,长按第一下就算得准。
            Positioned(
              key: _axisKey,
              right: 0,
              top: railTop,
              width: HistoryRailMetrics.strip,
              height: railHeight,
              child: const SizedBox.expand(),
            ),
            TweenAnimationBuilder<double>(
              tween: Tween<double>(end: _expanded ? 1 : 0),
              duration: AppMotion.of(context, AppMotion.emphasized),
              curve: AppMotion.std,
              builder: (context, t, _) => Stack(
                children: [
                  // 滑轨从中心纵向张开:内容保持原样,只裁可见范围。
                  Positioned(
                    right: 0,
                    top: railTop + railHeight * (1 - t) / 2,
                    width: HistoryRailMetrics.strip,
                    height: railHeight * t,
                    child: ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.center,
                        minHeight: railHeight,
                        maxHeight: railHeight,
                        child: Opacity(
                          opacity: t.clamp(0.0, 1.0),
                          child: _Rail(count: count, fraction: fraction, height: railHeight),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    right: HistoryRailMetrics.axis - HistoryRailMetrics.pillWidth / 2,
                    top: (height - HistoryRailMetrics.pillHeight) / 2,
                    width: HistoryRailMetrics.pillWidth,
                    height: HistoryRailMetrics.pillHeight,
                    child: Opacity(opacity: (1 - t).clamp(0.0, 1.0), child: _Pill(fraction: fraction)),
                  ),
                  if (_expanded)
                    Positioned(
                      right: HistoryRailMetrics.strip + 4,
                      top: railTop + HistoryRailMetrics.inset + (railHeight - 2 * HistoryRailMetrics.inset) * fraction,
                      child: FractionalTranslation(
                        translation: const Offset(0, -0.5),
                        child: _RailBubble(index: index, total: count, title: _title(nodes[index])),
                      ),
                    ),
                ],
              ),
            ),
            Positioned(
              right: 0,
              top: hitTop,
              width: HistoryRailMetrics.strip,
              height: hitHeight,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onLongPressStart: (details) => setState(() {
                  _expanded = true;
                  _drag = _fractionAt(details.globalPosition);
                }),
                onLongPressMoveUpdate: (details) => setState(() => _drag = _fractionAt(details.globalPosition)),
                onLongPressEnd: (_) => _release(nodes),
                child: const SizedBox.expand(),
              ),
            ),
          ],
        );
      },
    );
  }

  double _fractionAt(Offset global) {
    final box = _axisKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || box.size.height <= 2 * HistoryRailMetrics.inset) return 0;
    final dy = box.globalToLocal(global).dy - HistoryRailMetrics.inset;
    return (dy / (box.size.height - 2 * HistoryRailMetrics.inset)).clamp(0.0, 1.0);
  }

  void _release(List<UserChatItem> nodes) {
    final count = nodes.length;
    final index = count <= 1 ? 0 : ((_drag ?? 0) * (count - 1)).round().clamp(0, count - 1);
    setState(() {
      _expanded = false;
      _drag = null;
      _selected = index;
    });
    ref.read(chatRevealProvider.notifier).reveal(widget.sessionId, promptSeq: nodes[index].seq, toTurn: true);
  }

  static String _title(UserChatItem node) => node.text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 展开的滑轨:轨道、等分刻度、手柄。
class _Rail extends StatelessWidget {
  const _Rail({required this.count, required this.fraction, required this.height});

  final int count;
  final double fraction;
  final double height;

  @override
  Widget build(BuildContext context) {
    final span = height - 2 * HistoryRailMetrics.inset;
    final axis = HistoryRailMetrics.axis;
    return Stack(
      children: [
        Positioned(
          right: axis - 1,
          top: HistoryRailMetrics.inset,
          width: 2,
          height: span,
          child: DecoratedBox(
            decoration: BoxDecoration(color: HistoryRailMetrics.railTrack, borderRadius: BorderRadius.circular(1)),
          ),
        ),
        for (var i = 0; i < count; i++)
          Positioned(
            right: axis - 3,
            top: HistoryRailMetrics.inset + span * (count > 1 ? i / (count - 1) : 0) - 3,
            width: 6,
            height: 6,
            child: DecoratedBox(decoration: BoxDecoration(color: HistoryRailMetrics.tick, shape: BoxShape.circle)),
          ),
        Positioned(
          right: axis - 10,
          top: HistoryRailMetrics.inset + span * fraction - 10,
          width: 20,
          height: 20,
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: HistoryRailMetrics.thumbRing, width: 2),
            ),
          ),
        ),
        Positioned(
          right: axis - 5,
          top: HistoryRailMetrics.inset + span * fraction - 5,
          width: 10,
          height: 10,
          child: DecoratedBox(decoration: BoxDecoration(color: HistoryRailMetrics.blue, shape: BoxShape.circle)),
        ),
      ],
    );
  }
}

/// 收起态竖条:一段蓝条标出当前选中的位置。
class _Pill extends StatelessWidget {
  const _Pill({required this.fraction});

  final double fraction;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(HistoryRailMetrics.pillWidth / 2);
    return Stack(
      children: [
        Positioned.fill(child: DecoratedBox(decoration: BoxDecoration(color: HistoryRailMetrics.pillTrack, borderRadius: radius))),
        Positioned(
          left: 0,
          right: 0,
          top: (HistoryRailMetrics.pillHeight - HistoryRailMetrics.pillThumb) * fraction,
          height: HistoryRailMetrics.pillThumb,
          child: DecoratedBox(decoration: BoxDecoration(color: HistoryRailMetrics.blue, borderRadius: radius)),
        ),
      ],
    );
  }
}

/// 拖动时跟着手柄的气泡。
class _RailBubble extends StatelessWidget {
  const _RailBubble({required this.index, required this.total, required this.title});

  final int index;
  final int total;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      constraints: const BoxConstraints(maxWidth: 240),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: const Color(0xffffffff),
        borderRadius: BorderRadius.circular(16),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 20, offset: const Offset(0, 6))],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                decoration: BoxDecoration(color: const Color(0xffe9f0ff), borderRadius: BorderRadius.circular(11)),
                child: Text(
                  'Q${index + 1} / $total',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: HistoryRailMetrics.blue,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text('松手定位', style: theme.textTheme.labelMedium?.copyWith(color: const Color(0xff9aa0a8))),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, color: const Color(0xff1a1d21)),
          ),
        ],
      ),
    );
  }
}
