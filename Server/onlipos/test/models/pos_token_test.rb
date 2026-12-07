require "test_helper"

class PosTokenTest < ActiveSupport::TestCase
  test "認証してパスワードが消去された端末も停止・停止解除できる" do
    device = pos_tokens(:one)
    device.update_columns(password_digest: nil)
    device = PosToken.find(device.id)

    device.disable!("紛失")
    assert device.reload.disabled?

    device.enable!
    assert_not device.reload.disabled?
  end

  test "新規作成ではパスワードが必須" do
    device = PosToken.new
    assert_not device.valid?
    assert device.errors.added?(:password, :blank)
  end
end
