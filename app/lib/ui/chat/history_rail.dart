// SPDX-FileCopyrightText: 2026 CikeSeven
// SPDX-License-Identifier: MIT
// See THIRD_PARTY_NOTICES.md.

import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/chat_reveal.dart';
import '../../state/chat_state.dart';

/// 聊天列表把当前滚动位置写到这里(0..1 连续像素比)。蓝条显示时再量化到
/// "我发的消息"等分点:只在跨过一条我的消息时才跳一格,不随像素连续抖。
/// 用普通 Map 而不是 Riverpod provider:chat_screen 的 ScrollNotification 回调是
/// 一个闭包,写这里最直接,不需要跨 widget 树建立 provider 依赖。
final Map<String, ValueNotifier<double>> _scrollProgress = {};

ValueNotifier<double> railScrollProgress(String sessionId) =>
    _scrollProgress.putIfAbsent(sessionId, () => ValueNotifier<double>(1));

/// 对话页右缘的历史滑轨。平时是一枚小玻璃胶囊;按下即变形为圆头长轨,
/// 拖动在我发的消息之间选一条,松手把那条提示顶到对话顶部。
///
/// 几何与配色跟复刻原型(滑轨UI预览.html)一一对应:胶囊 7×60 在 71.2% 高处,
/// 展开成 20×210 圆头轨,轨道上蓝下灰双段、最多 10 个等分点,玻璃气泡。
abstract final class HistoryRailMetrics {
  /// 轨道中心在对话区的纵向位置。
  static const centerFraction = 0.712;

  /// 收起态胶囊。
  static const capWidth = 7.0;
  static const capHeight = 60.0;
  static const capRadius = 3.5;

  /// 展开态长轨。
  static const railWidth = 20.0;
  static const railHeight = 210.0;
  static const railRadius = 10.0;

  /// 变形时长。
  static const morph = Duration(milliseconds: 180);

  /// 轨道端点留白。
  static const inset = 12.0;

  /// 圆点范围(相对长轨顶部)。
  static const dotFirst = 10.4;
  static const dotLast = 198.0;
  static const dotMax = 10;

  /// 触摸热区。
  static const hotWidth = 31.0;
  static const hotHeight = 230.0;
}

/// 明暗两套配色,对应 HTML 里的 :root / body[data-ds-dark-theme] .lchr-app。
class _Palette {
  final Color primary, seg, bar, lineUp, lineDown, dotUp, dotDown;
  final Color halo, card, cardLine, onSurface, onVar;
  final Color pill, pillText;
  final Color railFill, railRing;

  const _Palette({
    required this.primary,
    required this.seg,
    required this.bar,
    required this.lineUp,
    required this.lineDown,
    required this.dotUp,
    required this.dotDown,
    required this.halo,
    required this.card,
    required this.cardLine,
    required this.onSurface,
    required this.onVar,
    required this.pill,
    required this.pillText,
    required this.railFill,
    required this.railRing,
  });

  factory _Palette.of(BuildContext context) {
    final dark = Theme.of(context).colorScheme.brightness == Brightness.dark;
    return dark
        ? const _Palette(
            primary: Color(0xff267AF5),
            seg: Color(0xff2973E5),
            bar: Color(0xff303137),
            lineUp: Color(0xff2F599E),
            lineDown: Color(0xff343C49),
            dotUp: Color(0xff9DB4DC),
            dotDown: Color(0xff5F6672),
            halo: Color(0xb30a0d12),
            card: Color(0xff1E1F27),
            cardLine: Color(0x1fffffff),
            onSurface: Color(0xffF0F2FA),
            onVar: Color(0xffADAEB9),
            pill: Color(0xff1F3453),
            pillText: Color(0xff4D9BFF),
            railFill: Color(0x94303137),
            railRing: Color(0x29ffffff),
          )
        : const _Palette(
            primary: Color(0xff267AF5),
            seg: Color(0xff2973E5),
            bar: Color(0xffDCDFE4),
            lineUp: Color(0xff5B8DEF),
            lineDown: Color(0xffB9C0CC),
            dotUp: Color(0xff3E6FD0),
            dotDown: Color(0xff8A93A3),
            halo: Color(0x29141e32),
            card: Color(0xffffffff),
            cardLine: Color(0x1a141e32),
            onSurface: Color(0xff1A1D21),
            onVar: Color(0xff6B7280),
            pill: Color(0xffE4EEFF),
            pillText: Color(0xff1E5FD0),
            railFill: Color(0x8cffffff),
            railRing: Color(0x24141e32),
          );
  }
}

class HistoryRail extends ConsumerStatefulWidget {
  const HistoryRail({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<HistoryRail> createState() => _HistoryRailState();
}

class _HistoryRailState extends ConsumerState<HistoryRail> {
  int? _selected;
  double? _drag;
  double? _liveFrac;
  int? _liveIndex;
  bool _dragging = false;
  bool _moved = false;
  double _startY = 0;
  double _cy = 0; // layout 给的轨道中心纵坐标,事件里直接复用
  final _axisKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final items = ref.watch(chatProvider(widget.sessionId).select((s) => s.items));
    final nodes = <UserChatItem>[
      for (final item in items)
        if (item is UserChatItem && item.sourceKind == 'user') item,
    ];
    if (nodes.isEmpty) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final cy = constraints.maxHeight * HistoryRailMetrics.centerFraction;
        _cy = cy;
        return ValueListenableBuilder<double>(
          valueListenable: railScrollProgress(widget.sessionId),
          builder: (context, progress, _) {
            final count = nodes.length;
            final shown = _liveIndex ?? _selected ?? count - 1;
            final index = shown.clamp(0, count - 1);
            // 长轨仍用原始 progress(保持原样);短轨内部另做平滑,两者互不干扰。
            final fraction = _dragging ? (_drag ?? 0) : progress;
            // 短轨滑块连续跟随对话滚动:对话滑多少,它动多少(不量化、不迟滞)。
            // 长轨 fraction 保持原样。
            final pillFraction = progress;
            final railTop = cy - HistoryRailMetrics.railHeight / 2;
            return Stack(
              children: [
                // 变形中的轨道:按下即展开,松手收回。尺寸/圆角一起插值,端帽首尾相接。
                // 必须 Positioned 到右缘:Stack 里非定位的子节点会跑到左上角。
                // 外层固定成展开态尺寸并居中,两态共用同一条轴心和同一个中心点:
                // 收起态比长轨窄,直接贴右缘会偏右 6.5dp,纵向也会随高度变化跳动。
                Positioned(
                  key: _axisKey,
                  right: 16,
                  top: cy - HistoryRailMetrics.railHeight / 2,
                  width: HistoryRailMetrics.railWidth,
                  height: HistoryRailMetrics.railHeight,
                  child: Center(
                    child: AnimatedContainer(
                      duration: HistoryRailMetrics.morph,
                      curve: Curves.easeOut,
                      width: _dragging ? HistoryRailMetrics.railWidth : HistoryRailMetrics.capWidth,
                      height: _dragging ? HistoryRailMetrics.railHeight : HistoryRailMetrics.capHeight,
                      alignment: Alignment.center,
                      child: _Rail(
                        count: count,
                        fraction: fraction,
                        pillFraction: pillFraction,
                        dragging: _dragging,
                        liveIndex: _liveIndex,
                      ),
                    ),
                  ),
                ),
                // 气泡:拖动时显示,中心跟着滑钮。
                if (_dragging && _liveIndex != null)
                  Positioned(
                    right: 44,
                    top: railTop + 12 + (HistoryRailMetrics.railHeight - 24) * (_drag ?? 0) - 45,
                    child: IgnorePointer(
                      child: _Bubble(index: index, total: count, title: _title(nodes[index])),
                    ),
                  ),
                // 触摸热区:始终在 71.2%,按下/拖动/松手都在这里。
                // 必须用 Listener 的原始指针事件:GestureDetector 的 onPan 走手势竞技,
                // 按住展开会被别的手势判赢而 onPanCancel,表现为"闪一下就收回"。
                Positioned(
                  // 热区中心对准轨道轴心(距右缘 16+railWidth/2 = 26),不贴死右缘。
                  right: 16 + HistoryRailMetrics.railWidth / 2 - HistoryRailMetrics.hotWidth / 2,
                  top: cy - HistoryRailMetrics.hotHeight / 2,
                  width: HistoryRailMetrics.hotWidth,
                  height: HistoryRailMetrics.hotHeight,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (e) => _begin(e.position, nodes),
                    onPointerMove: (e) => _move(e.position, nodes),
                    onPointerUp: (e) => _end(nodes),
                    onPointerCancel: (e) => _end(nodes),
                    child: const SizedBox.expand(),
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

  /// 按长轨几何算题号(稳定,不因展开补间跳号)。globalY 为屏幕坐标。
  int _longIndex(double globalY, int count) {
    final box = _axisKey.currentContext?.findRenderObject() as RenderBox?;
    final centerScreen = box != null && box.hasSize
        ? box.localToGlobal(Offset(box.size.width / 2, box.size.height / 2)).dy
        : globalY;
    const longH = HistoryRailMetrics.railHeight;
    final top = centerScreen - longH / 2 + HistoryRailMetrics.inset;
    final span = longH - 2 * HistoryRailMetrics.inset;
    final f = (globalY - top) / span;
    return (f.clamp(0.0, 1.0) * (count - 1)).round().clamp(0, count - 1);
  }

  /// 滑钮比例:按手指相对轨道中心的位置。globalY 是屏幕坐标,_cy 是轨道中心在
  /// 这个 widget 局部坐标里的位置——两者差一个固定偏移,由首个 onPanDown 标定。
  double _fraction(double globalY, double cy) {
    final box = _axisKey.currentContext?.findRenderObject() as RenderBox?;
    // 轨道中心的屏幕纵坐标:用带 key 的占位盒 localToGlobal 得到,避免硬编码偏移。
    double centerScreen;
    if (box != null && box.hasSize) {
      centerScreen = box.localToGlobal(Offset(box.size.width / 2, box.size.height / 2)).dy;
    } else {
      centerScreen = cy;
    }
    final h = _dragging ? HistoryRailMetrics.railHeight : HistoryRailMetrics.capHeight;
    final top = centerScreen - h / 2 + HistoryRailMetrics.inset;
    final span = h - 2 * HistoryRailMetrics.inset;
    return ((globalY - top) / span).clamp(0.0, 1.0);
  }

  void _begin(Offset global, List<UserChatItem> nodes) {
    setState(() {
      _dragging = true;
      _moved = false;
      _startY = global.dy;
    });
    _updateFrom(global, nodes);
  }

  void _move(Offset global, List<UserChatItem> nodes) {
    if (!_dragging) return;
    if ((global.dy - _startY).abs() > 4) _moved = true;
    _updateFrom(global, nodes);
  }

  void _updateFrom(Offset global, List<UserChatItem> nodes) {
    final count = nodes.length;
    setState(() {
      _liveFrac = _fraction(global.dy, _cy);
      _liveIndex = count <= 1 ? 0 : _longIndex(global.dy, count);
      _drag = _liveFrac;
    });
  }

  void _end(List<UserChatItem> nodes) {
    if (!_dragging) return;
    final picked = _moved ? _liveIndex : null;
    setState(() {
      _dragging = false;
      if (picked != null) _selected = picked.clamp(0, nodes.length - 1);
      _liveIndex = null;
      _liveFrac = null;
      _drag = null;
      _moved = false;
    });
    if (picked != null) {
      ref.read(chatRevealProvider.notifier).reveal(widget.sessionId, promptSeq: nodes[picked].seq, toTurn: true);
    }
  }

  static String _title(UserChatItem node) => node.text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 轨道:收起态是一枚胶囊,展开态是上蓝下灰的双段圆头轨 + 等分圆点 + 滑钮。
/// 半透明叠加会变亮,所以端帽与中间矩形必须由同一 r 推导、互不重叠。
class _Rail extends StatelessWidget {
  const _Rail({required this.count, required this.fraction, required this.pillFraction, required this.dragging, required this.liveIndex});

  final int count;
  final double? fraction;
  final double pillFraction;
  final bool dragging;
  final int? liveIndex;

  @override
  Widget build(BuildContext context) {
    final p = _Palette.of(context);
    final r = dragging ? HistoryRailMetrics.railRadius : HistoryRailMetrics.capRadius;
    final f = fraction ?? 0;
    return CustomPaint(
      painter: _RailPainter(
        p: p,
        radius: r,
        fraction: f,
        pillFraction: pillFraction,
        dragging: dragging,
        count: count,
      ),
      child: const SizedBox.expand(),
    );
  }
}

class _RailPainter extends CustomPainter {
  _RailPainter({
    required this.p,
    required this.radius,
    required this.fraction,
    required this.pillFraction,
    required this.dragging,
    required this.count,
  });

  final _Palette p;
  final double radius, fraction, pillFraction;
  final bool dragging;
  final int count;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final r = math.min(radius, size.shortestSide / 2);
    // 胶囊本体:圆角矩形 + 半透明填充 + 描边。
    final bg = RRect.fromRectAndRadius(rect, Radius.circular(r));
    canvas.drawRRect(bg, Paint()..color = p.railFill);
    canvas.drawRRect(bg, Paint()..color = p.railRing..style = PaintingStyle.stroke..strokeWidth = 1);

    if (!dragging) {
      // 收起态:胶囊中间一段细蓝条标位置(3.7×12,圆角2)。
      // 跟 JS 一致:inset=10,span=高-20,蓝条中心沿 span 移动。
      const thumbW = 3.7;
      const thumbH = 12.0;
      const inset = 10.0;
      final span = size.height - inset * 2;
      final cyBar = inset + span * pillFraction;
      final x = (size.width - thumbW) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, cyBar - thumbH / 2, thumbW, thumbH), const Radius.circular(2)),
        Paint()..color = p.seg,
      );
      return;
    }

    // 展开态:上蓝下灰双段线,端点内缩 12。
    final inset = HistoryRailMetrics.inset;
    final x = size.width / 2;
    final top = inset;
    final bottom = size.height - inset;
    final split = top + (bottom - top) * fraction;
    final lineW = 1.2;
    if (split > top) {
      canvas.drawLine(Offset(x, top), Offset(x, split), Paint()..color = p.lineUp..strokeWidth = lineW);
    }
    if (split < bottom) {
      canvas.drawLine(Offset(x, split), Offset(x, bottom), Paint()..color = p.lineDown..strokeWidth = lineW);
    }

    // 圆点:最多 10 个,从 dotFirst 到 dotLast 等分。
    final dots = math.min(count, HistoryRailMetrics.dotMax);
    final dFirst = HistoryRailMetrics.dotFirst;
    final dLast = math.min(HistoryRailMetrics.dotLast, size.height - inset);
    for (var i = 0; i < dots; i++) {
      final dy = dots > 1 ? dFirst + i * (dLast - dFirst) / (dots - 1) : dFirst;
      final up = dy <= split;
      canvas.drawCircle(Offset(x, dy), 1, Paint()..color = up ? p.dotUp : p.dotDown);
    }

    // 滑钮:蓝点 + 光晕。
    final knobY = top + (bottom - top) * fraction;
    canvas.drawCircle(Offset(x, knobY), 6, Paint()..color = p.halo);
    canvas.drawCircle(Offset(x, knobY), 2.15, Paint()..color = p.primary);
  }

  @override
  bool shouldRepaint(covariant _RailPainter old) =>
      old.radius != radius || old.fraction != fraction || old.pillFraction != pillFraction ||
      old.dragging != dragging || old.count != count || old.p.primary != p.primary;
}

/// 玻璃气泡:240×90,18 圆角,Q 药丸 + 松手定位 + 标题两行。
class _Bubble extends StatelessWidget {
  const _Bubble({required this.index, required this.total, required this.title});

  final int index, total;
  final String title;

  @override
  Widget build(BuildContext context) {
    final p = _Palette.of(context);
    return SizedBox(
      width: 240,
      height: 90,
      child: Stack(
        children: [
          // 玻璃底:blur(10px) saturate(140%) + 半透明填充 + 1px 描边 + 柔和投影。
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                child: Container(
                  decoration: BoxDecoration(
                    color: p.railFill,
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(color: p.railRing),
                    boxShadow: [BoxShadow(color: const Color(0x22000000), blurRadius: 12, offset: const Offset(0, 4))],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 19, vertical: 13),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                      decoration: BoxDecoration(color: p.pill, borderRadius: BorderRadius.circular(6)),
                      child: Text(
                        'Q${index + 1} / $total',
                        style: TextStyle(color: p.pillText, fontSize: 10.5, fontWeight: FontWeight.w700, height: 1.35),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('松手定位', style: TextStyle(color: p.onVar, fontSize: 10.5)),
                  ],
                ),
                const SizedBox(height: 7),
                SizedBox(
                  height: 36,
                  child: Text(
                    title,
                    style: TextStyle(color: p.onSurface, fontSize: 12, height: 1.5, fontWeight: FontWeight.w400),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
