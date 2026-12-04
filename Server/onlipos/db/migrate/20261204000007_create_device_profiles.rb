# 端末の一括設定（OnLiPosOS の Wi-Fi・802.1X・VPN・客用表示）。店舗ごと、または端末ごとに割り当てる。
# パスワードや VPN の設定は secrets_ciphertext に暗号化して持つ
class CreateDeviceProfiles < ActiveRecord::Migration[8.1]
  def change
    create_table :device_profiles do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :name, null: false
      t.string :wifi_ssid
      t.integer :wifi_security, null: false, default: 0
      t.boolean :wifi_hidden, null: false, default: false
      t.string :eap_method, null: false, default: "peap"
      t.string :eap_identity
      t.string :eap_anonymous_identity
      t.string :eap_domain
      t.boolean :wired_8021x, null: false, default: false
      t.boolean :vpn_enabled, null: false, default: false
      t.integer :customer_display, null: false, default: 0
      t.text :secrets_ciphertext
      t.timestamps
    end
    add_reference :stores, :device_profile, foreign_key: { on_delete: :nullify }
    add_reference :pos_tokens, :device_profile, foreign_key: { on_delete: :nullify }
    add_column :pos_tokens, :device_profile_version, :string
    add_column :pos_tokens, :device_profile_applied_at, :datetime
    add_column :pos_tokens, :device_profile_error, :string
  end
end
