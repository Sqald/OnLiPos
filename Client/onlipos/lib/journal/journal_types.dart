/// ジャーナルの記録の種類
library;

import 'package:material_ui/material_ui.dart';

class JournalTypes {
  static const labels = {
    'sale': '売上',
    'refund': '返品',
    'void': '取消',
    'receipt_issue': '領収書',
    'register_open': 'レジ開設',
    'cash_check': 'レジ金の点検',
    'cash_pickup': '途中回収',
    'cash_movement': '入出金',
    'register_close': 'レジ精算',
  };

  static const movementKinds = {
    'replenishment': '釣銭補充',
    'misc_in': '雑入金',
    'misc_out': '雑出金',
    'pickup': '途中回収',
  };

  static String label(Object? type) => labels[type] ?? '$type';

  static (IconData, Color) icon(Object? type) => switch (type) {
    'sale' => (Icons.shopping_cart, const Color(0xFF1D5FD1)),
    'refund' => (Icons.replay, Colors.orange),
    'void' => (Icons.cancel_outlined, Colors.red),
    'receipt_issue' => (Icons.receipt_outlined, Colors.indigo),
    'register_open' => (Icons.lock_open, Colors.green),
    'cash_check' => (Icons.fact_check, Colors.teal),
    'cash_pickup' => (Icons.move_to_inbox, const Color(0xFFE65100)),
    'cash_movement' => (Icons.swap_vert, Colors.brown),
    'register_close' => (Icons.lock, Colors.red),
    _ => (Icons.article, Colors.grey),
  };
}
