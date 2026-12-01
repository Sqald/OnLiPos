# 客用表示（トークンを含むURL）。レジのカート内容を一定間隔で更新して表示する
class CustomerDisplaysController < ActionController::Base
  layout "public_page"

  def show
    @display = CustomerDisplay.includes(pos_token: { store: :user }).find_by(token: params[:token].to_s)
    # 停止した端末・利用停止中の契約の画面は出さない（厨房画面と同じ）
    return head :not_found if @display.nil? || @display.pos_token.disabled? || @display.pos_token.store.user.suspended?

    @content = @display.content
    @fresh = @display.updated_at > 30.minutes.ago
    @store = @display.pos_token.store
  end
end
