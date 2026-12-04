# クーポンの自動発行のきまり
class Dashboard::CouponRulesController < Dashboard::ResourceController
  manages CouponRule, title: "クーポンの自動発行", order: { trigger_min_total: :desc },
    description: "会計の金額が条件を満たすと、次回使える1回きりのクーポンを作ってレシートに印字します（QRコード付き）。" \
                 "いくつか当てはまるときは、条件の金額がいちばん高いものを使います。通信できない会計では発行しません。",
    columns: { "名称" => :name, "条件" => ->(r, v) { "#{v.yen(r.trigger_min_total)}以上のお会計" },
               "割引" => ->(r, v) { r.discount_percent? ? "#{r.discount_value}%" : v.yen(r.discount_value) },
               "使える日数" => ->(r, _) { "#{r.valid_days}日" }, "期間" => ->(r, _) { "#{r.starts_on} 〜 #{r.ends_on}" },
               "発行" => ->(r, _) { "#{r.issued_count}枚" }, "状態" => ->(r, v) { v.badge(r.active ? "有効" : "停止", r.active) } },
    fields: [ field(:name, "名称（レシートに印字）", required: true, maxlength: 40),
              field(:trigger_min_total, "いくら以上の会計で発行するか", :number, min: 0, required: true),
              field(:discount_type, "割引の種類", :select, choices: [ [ "金額", "amount" ], [ "パーセント", "percent" ] ]),
              field(:discount_value, "割引額 / 割引率", :number, min: 1, required: true),
              field(:min_total, "クーポンを使える最低金額", :number, min: 0),
              field(:valid_days, "発行した日から何日使えるか", :number, min: 1, max: 365, required: true),
              field(:starts_on, "発行を始める日", :date), field(:ends_on, "発行を終える日", :date), field(:active, "有効", :checkbox) ]
end
