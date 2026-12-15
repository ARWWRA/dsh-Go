// 用户消息气泡下面的插件动作行：`message.actions` 里标了 `inline` 的那几项。
// 长按菜单照旧给出全部动作；这里只是把标了 inline 的摊到气泡下方，
// 点按走同一条 runNativeAction，scope 带上这条消息的 seq。

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../plugins/native/native_state.dart';
import '../../../state/chat_state.dart';
import '../../theme/app_icons.dart';
import 'native_taps.dart';

/// [seq] 这条用户消息下方的行内动作；没有插件或没声明 inline 时为空。
List<Widget> nativeMessageInlineActions(BuildContext context, {required int seq, required String text}) {
  final scope = NativeComposerScope.of(context);
  final sessionId = scope?.host.sessionId;
  if (scope == null || sessionId == null) return const [];
  final ref = scope.ref;
  final plugins = ref.read(nativeMessageActionsProvider);
  if (plugins.isEmpty) return const [];
  final target = DshGoScope(sessionId: sessionId, messageId: '$seq');
  return [
    for (final plugin in plugins)
      for (final action in plugin.messageActions)
        if (action.inline)
          _InlineAction(
            icon: action.icon ?? AppIcons.plugin,
            label: action.label,
            onTap: () {
              // 消息行的 context 可能已经重建过；宿主自己的 context 才稳。
              final host = scope.host.context;
              if (host == null || !host.mounted) return;
              unawaited(runNativeAction(host, ref, action, scope: target, message: text, composer: scope.host));
            },
          ),
  ];
}

class _InlineAction extends StatelessWidget {
  const _InlineAction({required this.icon, required this.label, required this.onTap});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: 14),
      label: Text(label),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 32),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        textStyle: const TextStyle(fontSize: 12),
      ),
    );
  }
}
