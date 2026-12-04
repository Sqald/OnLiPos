# 端末の一括設定（OnLiPosOS の Wi-Fi・802.1X・VPN・客用表示）。店舗や端末に割り当てると、
# 端末は次の同期で自動で設定し、結果を知らせる
class Dashboard::DeviceProfilesController < Dashboard::ResourceController
  requires_role read: "manager", write: "owner"

  SECRET_HINT = "保存した値は表示しません。変えないときは空欄のままにしてください。".freeze

  manages DeviceProfile, title: "端末の一括設定", order: { name: :asc },
    description: "OnLiPosOS の端末の Wi-Fi（WPA2・802.1X）、有線の 802.1X、VPN（WireGuard）、客用表示をまとめて配ります。" \
                 "店舗に割り当てるとその店舗の端末すべてに、端末に割り当てるとその端末だけに届きます（端末の割り当てが優先）。" \
                 "端末は次の同期のときに設定し、結果はこの一覧と「POS端末」に出ます。",
    columns: {
      "名前" => :name,
      "Wi-Fi" => ->(r, _) { r.wifi_ssid.present? ? "#{r.wifi_ssid}（#{ { 'open' => 'パスワードなし', 'psk' => 'WPA2/WPA3', 'eap' => '802.1X' }[r.wifi_security] }）" : "-" },
      "有線 802.1X" => ->(r, _) { r.wired_8021x ? "使う" : "-" },
      "VPN" => ->(r, _) { r.vpn_enabled ? "WireGuard" : "-" },
      "割り当て" => ->(r, _) { [ r.stores.map(&:name).join("・").presence, ("端末#{r.pos_tokens.size}台" if r.pos_tokens.any?) ].compact.join(" / ").presence || "なし" },
      "反映" => ->(r, v) {
        terminals = PosToken.where(id: r.pos_tokens.select(:id)).or(PosToken.where(store_id: r.stores.select(:id), device_profile_id: nil)).to_a
        done = terminals.count { |t| t.device_profile_version == r.version && t.device_profile_error.nil? }
        failed = terminals.count(&:device_profile_error)
        text = "#{done} / #{terminals.size} 台"
        failed.positive? ? v.badge("#{text}（失敗 #{failed}）", false) : text
      }
    },
    fields: [
      field(:name, "名前", required: true, maxlength: 40),
      field(:wifi_ssid, "Wi-Fi の名前（SSID）", maxlength: 32, hint: "空欄なら Wi-Fi は設定しません。"),
      field(:wifi_security, "Wi-Fi の認証", :select, choices: [ [ "パスワード（WPA2/WPA3）", "psk" ], [ "802.1X（ユーザー名とパスワード）", "eap" ], [ "なし", "open" ] ]),
      field(:wifi_password, "Wi-Fi のパスワード", :password, maxlength: 63, hint: SECRET_HINT),
      field(:wifi_hidden, "SSID を隠しているネットワーク", :checkbox),
      field(:wired_8021x, "有線 LAN も 802.1X で認証する", :checkbox),
      field(:eap_method, "802.1X の方式", :select, choices: [ [ "PEAP（MSCHAPv2）", "peap" ], [ "TTLS（PAP）", "ttls" ] ]),
      field(:eap_identity, "802.1X のユーザー名", maxlength: 100),
      field(:eap_password, "802.1X のパスワード", :password, maxlength: 200, hint: SECRET_HINT),
      field(:eap_anonymous_identity, "匿名 ID（使うときだけ）", maxlength: 100),
      field(:eap_domain, "サーバー証明書のドメイン（使うときだけ）", maxlength: 200,
            hint: "入れると、OS の証明書でサーバーを確かめ、このドメインのサーバーにだけつなぎます。"),
      field(:vpn_enabled, "VPN（WireGuard）を使う", :checkbox),
      field(:wireguard_config, "WireGuard の設定（.conf の中身を貼り付け）", :secret_textarea, rows: 8, hint: SECRET_HINT),
      field(:customer_display, "2つ目の画面の客用表示", :select, choices: [ [ "端末の設定のまま", "keep" ], [ "出す", "on" ], [ "出さない", "off" ] ]),
      field(:store_ids, "割り当てる店舗", :checkboxes, choices: -> { current_account.stores.order(:id).map { |s| [ s.name, s.id ] } }),
      field(:pos_token_ids, "個別に割り当てる端末", :checkboxes,
            choices: -> { PosToken.where(store: current_account.stores).includes(:store).order(:store_id, :id).map { |t| [ "#{t.store.name} / #{t.name}", t.id ] } })
    ]
end
