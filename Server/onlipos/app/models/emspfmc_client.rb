require "net/http"

# EMSPFMC（企業総合管理システム）の REST API を呼ぶクライアント。
# 認証は EMSPFMC で発行した API キー（Authorization: Bearer emk_...）。
# 送信先は Webhook と同じく、名前解決したアドレスへ直接つなぎ、内部ネットワークへの送信（SSRF）を防ぐ。
# 自社ネットワーク内の EMSPFMC につなぐセルフホスト環境では EMSPFMC_ALLOW_PRIVATE_NETWORK=true で許可できる。
class EmspfmcClient
  class Error < StandardError
    attr_reader :status

    def initialize(message, status: nil)
      super(message)
      @status = status
    end
  end

  # テストで通信を差し替える（->(method, uri, body) { [status, parsed_body] }）
  class_attribute :transport, default: nil

  def self.private_network_allowed?
    ActiveModel::Type::Boolean.new.cast(ENV["EMSPFMC_ALLOW_PRIVATE_NETWORK"]) || false
  end

  def initialize(base_url, api_key)
    @base = URI.parse(base_url.to_s.chomp("/"))
    @api_key = api_key.to_s
  end

  def get(path, params = {}) = request(:get, path, params: params)
  def post(path, body) = request(:post, path, body: body)

  # 一度に読むページ数の上限（相手が同じ next_cursor を返し続けても止まるように）
  MAX_PAGES = 1000

  # 一覧 API（{ items:, next_cursor: }）をすべてのページまで読む
  def each_page(path, params = {})
    cursor = nil
    seen = Set.new
    MAX_PAGES.times do
      page = get(path, params.merge(cursor ? { cursor: cursor } : {}))
      Array(page["items"]).each { |item| yield item }
      cursor = page["next_cursor"].presence
      return unless cursor
      raise Error, "EMSPFMC が同じページを繰り返し返しました" unless seen.add?(cursor)
    end
    raise Error, "EMSPFMC の一覧が #{MAX_PAGES} ページを超えました"
  end

  private

  def request(method, path, params: {}, body: nil)
    uri = @base.dup
    uri.path = "#{@base.path}#{path}"
    uri.query = URI.encode_www_form(params.compact) if params.present?

    status, parsed = transport ? transport.call(method, uri, body) : perform(method, uri, body)
    return parsed if (200..299).cover?(status)

    raise Error.new("EMSPFMC が #{status} を返しました（#{detail_of(parsed)}）", status: status)
  end

  def perform(method, uri, body)
    addresses = resolve(uri.host) or raise Error, "EMSPFMC のホストを名前解決できないか、内部アドレスです"

    http = Net::HTTP.new(uri.host, uri.port)
    http.ipaddr = addresses.first.to_s
    http.use_ssl = uri.scheme == "https"
    http.open_timeout = 5
    http.read_timeout = 30
    req = (method == :post ? Net::HTTP::Post : Net::HTTP::Get).new(uri, "Authorization" => "Bearer #{@api_key}", "Accept" => "application/json",
                                                                         "User-Agent" => "OnLiPos-EMSPFMC")
    if body
      req["Content-Type"] = "application/json"
      req.body = body.to_json
    end
    response = http.request(req)
    [ response.code.to_i, parse(response.body) ]
  rescue SystemCallError, Timeout::Error, OpenSSL::SSL::SSLError, SocketError, IOError => e
    raise Error, "EMSPFMC に接続できません（#{e.class.name}）"
  end

  def resolve(host)
    return Webhook.resolve_public(host) unless self.class.private_network_allowed?

    Addrinfo.getaddrinfo(host, nil, nil, :STREAM).map { |a| IPAddr.new(a.ip_address) }.uniq.presence
  rescue SocketError, IPAddr::Error
    nil
  end

  def parse(text)
    JSON.parse(text.to_s)
  rescue JSON::ParserError
    text.to_s
  end

  # RFC 9457（Problem Details）の detail / title を優先して短く表示する
  def detail_of(parsed)
    message = parsed.is_a?(Hash) ? (parsed["detail"] || parsed["title"] || parsed) : parsed
    message = message.to_json unless message.is_a?(String)
    message.to_s.truncate(150)
  end
end
