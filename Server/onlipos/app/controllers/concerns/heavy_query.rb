# 集計の画面（売上レポート・売上分析など）が、データが多いときに DB を長く占有しないようにする。
#   - 期間は MAX_REPORT_DAYS 日までにそろえる（limit_report_period）
#   - 1回の表示の SQL は QUERY_TIMEOUT までで打ち切り、期間を絞るよう案内する（limit_query_time）
module HeavyQuery
  extend ActiveSupport::Concern

  MAX_REPORT_DAYS = 366
  QUERY_TIMEOUT = "20s".freeze

  private

  # params[:from] / params[:to] を、長くても MAX_REPORT_DAYS 日の期間にする。縮めたら知らせる
  def limit_report_period(max_days = MAX_REPORT_DAYS)
    from = parse_date(params[:from])&.to_date
    to = parse_date(params[:to])&.to_date
    return if from.nil? && to.nil?

    to ||= [ from + (max_days - 1), Date.current ].min
    from ||= to - (max_days - 1)
    from, to = to, from if from > to
    if (to - from).to_i >= max_days
      from = to - (max_days - 1)
      flash.now[:alert] = "集計できる期間は#{max_days}日までです。#{from}〜#{to}で集計しました。"
    end
    params[:from] = from.to_s
    params[:to] = to.to_s
  end

  # around_action で使う。時間のかかりすぎる集計は打ち切る
  def limit_query_time
    ActiveRecord::Base.transaction do
      ActiveRecord::Base.connection.execute("SET LOCAL statement_timeout = '#{QUERY_TIMEOUT}'")
      yield
    end
  rescue ActiveRecord::QueryCanceled
    redirect_to url_for(action: :index), alert: "集計に時間がかかりすぎたため打ち切りました。期間や店舗を絞ってもう一度お試しください。"
  end
end
