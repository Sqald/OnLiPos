# 企業総合管理システム EMSPFMC との連携（従業員の取り込み・勤怠の送信）
class CreateEmspfmcIntegrations < ActiveRecord::Migration[8.1]
  def change
    create_table :emspfmc_integrations do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.boolean :enabled, null: false, default: false
      t.string :base_url
      t.text :api_key_ciphertext
      t.boolean :sync_employees, null: false, default: true
      t.boolean :create_employees, null: false, default: true
      t.string :org_unit_ids, null: false, default: [], array: true
      t.boolean :sync_attendance, null: false, default: true
      t.string :attendance_source, null: false, default: "onlipos"
      t.datetime :last_employee_sync_at
      t.datetime :last_attendance_sync_at
      t.jsonb :last_result, null: false, default: {}
      t.string :last_error
      t.datetime :last_error_at
      t.timestamps
    end

    change_table :employees, bulk: true do |t|
      t.string :emspfmc_person_id
      t.string :emspfmc_username
      # 利用停止（manual: 管理画面で停止 / emspfmc: EMSPFMC で休職・退職）
      t.datetime :disabled_at
      t.string :disabled_reason
      t.index [ :user_id, :emspfmc_person_id ], unique: true, where: "emspfmc_person_id IS NOT NULL"
    end

    change_table :attendances, bulk: true do |t|
      # 休憩の開始・終了（EMSPFMC へ打刻として送るため。[{ "start" => ISO8601, "end" => ISO8601 }]）
      t.jsonb :breaks, null: false, default: []
      # EMSPFMC へ送った打刻の external_id
      t.jsonb :emspfmc_sent, null: false, default: []
    end
  end
end
