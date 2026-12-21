# ゼロタッチ設定ファイル（OnLiPosOS の USB に置くファイル）で端末を登録するための使い捨ての登録コード。
# DB にはダイジェストだけを保存する。1回使うと消える
class AddEnrollmentCodeToPosTokens < ActiveRecord::Migration[8.1]
  def change
    add_column :pos_tokens, :enrollment_code_digest, :string
    add_column :pos_tokens, :enrollment_expires_at, :datetime
    add_index :pos_tokens, :enrollment_code_digest, unique: true
  end
end
