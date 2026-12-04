# ダッシュボード左上に出すお店のロゴ。登録されていなければ仮のロゴへ送る
class Dashboard::LogosController < Dashboard::BaseController
  def show
    logo = current_account.logo
    return redirect_to helpers.image_path("default_logo.svg") unless logo.attached?

    response.set_header("Cache-Control", "private, max-age=3600")
    send_data logo.download, type: logo.content_type, disposition: "inline"
  end
end
