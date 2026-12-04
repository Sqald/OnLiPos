/// レジのお金に過不足があるときの警告。数え直すか、このまま進めるかを選んでもらう。
library;

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/common.dart';

/// [diff]（数えた金額 − あるはずの金額）が 0 でなければ警告を出す。
/// 進めてよければ true（過不足が無いとき・分からないときも true）
Future<bool> confirmCashDifference(BuildContext context, int? diff) async {
  if (diff == null || diff == 0) return true;
  final kind = diff > 0 ? '多い' : '少ない';
  return confirm(
    context,
    title: '過不足があります',
    message:
        'あるはずの金額より ${yen(diff.abs())} $kindです。\n'
        '金種の数え間違い・入力の誤りがないか、もう一度確かめてください。',
    okLabel: 'このまま進める',
    cancelLabel: 'もう一度数える',
    danger: true,
  );
}
