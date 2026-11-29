/// 精算前のレジの営業再開。アプリやPCの再起動・途中のログアウトのあと、
/// 釣銭準備金を入力し直さずにメニューへ戻る（前日の精算忘れもここから精算できる）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/menu/menu_top_view.dart';
import 'package:onlipos/ui/app_session.dart';
import 'package:onlipos/ui/common.dart';

/// サーバーが返した精算前のレジ（register_session）で営業を再開するか確認し、
/// 再開するならメニューへ進む。再開した場合だけ true を返す。
Future<bool> resumeOpenRegister(
  BuildContext context, {
  required Object? registerSession,
  required int employeeId,
  required String employeeName,
  required List<String> permissions,
}) async {
  if (registerSession is! Map) return false;
  final date = DateTime.tryParse('${registerSession['business_date']}');
  if (date == null) return false;

  final navigator = Navigator.of(context);
  final ok = await confirm(
    context,
    title: 'レジは開設済みです',
    message:
        '営業日 ${date.year}/${date.month}/${date.day} のレジ精算が済んでいません。\n'
        'このまま営業を続けますか？\n\n'
        '閉店する場合も、営業を続けてから「レジ精算」を行ってください。',
    okLabel: '営業を続ける',
  );
  if (!ok || !navigator.mounted) return false;

  AppSession.instance.startBusiness(operatorName: employeeName, date: date);
  navigator.pushReplacement(
    MaterialPageRoute<void>(
      builder: (_) => MenuTopView(
        employeeId: employeeId,
        employeeName: employeeName,
        permissions: permissions,
      ),
    ),
  );
  return true;
}
