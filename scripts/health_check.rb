require "json"
require "net/http"
require "zlib"
require_relative "health_check_url"
require "whirly"

module BangHealthCheck
  MAX_REDIRECTS = 5
  TIMEOUT = 15

  def self.response_for(url)
    Net::HTTP.start(url.host, url.port, use_ssl: url.scheme == "https",
      open_timeout: TIMEOUT, read_timeout: TIMEOUT, write_timeout: TIMEOUT) do |http|
      request = Net::HTTP::Get.new(url.request_uri)
      request["User-Agent"] = "KagiBangHealthCheck/1.0 (+https://github.com/kagisearch/bangs)"
      http.request(request)
    end
  end

  def self.check(bang)
    result = bang.is_a?(Hash) ? {trigger: bang["t"], template: bang["u"]} : {}
    unless [result[:trigger], result[:template]].all? { |field| field.is_a?(String) && !field.strip.empty? }
      return result.merge(status: "invalid_entry", detail: "Expected nonempty trigger and URL template strings")
    end
    return result.merge(status: "skipped", detail: "Internal Kagi path") if bang["u"].start_with?("/") && !bang["u"].start_with?("//")

    begin
      url = url_for(bang["u"])
    rescue URI::Error, Addressable::URI::InvalidURIError, ArgumentError => e
      return result.merge(status: "invalid_url", detail: e.message)
    end
    (MAX_REDIRECTS + 1).times do |redirects|
      result[:url] = url.to_s
      result.delete(:http_status)
      response = response_for(url)
      result[:http_status] = response.code.to_i
      if response.is_a?(Net::HTTPRedirection) && response["location"]
        return result.merge(status: "redirect_error", detail: "Too many redirects") if redirects == MAX_REDIRECTS

        begin
          target = Addressable::URI.parse(url.to_s).join(response["location"])
          url = http_url(target)
        rescue URI::Error, Addressable::URI::InvalidURIError, ArgumentError => e
          return result.merge(status: "redirect_error", detail: e.message)
        end
        next
      end

      status = if response.is_a?(Net::HTTPSuccess)
        "reachable"
      elsif [401, 403, 429].include?(response.code.to_i)
        "access_restricted"
      else
        "http_error"
      end
      return result.merge(status: status, detail: "HTTP #{response.code}")
    end
  rescue SocketError => e
    result.merge(status: "dns_error", detail: e.message)
  rescue OpenSSL::SSL::SSLError => e
    result.merge(status: "tls_error", detail: e.message)
  rescue Timeout::Error => e
    result.merge(status: "timeout", detail: e.message)
  rescue SystemCallError, IOError, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError,
      Zlib::DataError, Zlib::BufError => e
    result.merge(status: "connection_error", detail: "#{e.class}: #{e.message}")
  rescue StandardError => e
    result.merge(status: "checker_error", detail: "#{e.class}: #{e.message}")
  end

  def self.run
    bangs = JSON.parse(File.read("data/bangs.json")) + JSON.parse(File.read("data/kagi_bangs.json"))
    queue = Queue.new
    bangs.each_with_index { |bang, index| queue << [bang, index] }
    queue.close
    results = Array.new(bangs.size)

    Whirly.configure spinner: "dots"
    Whirly.start
    threads = 10.times.map do
      Thread.new do
        while (item = queue.pop)
          bang, index = item
          results[index] = check(bang)
        end
      end
    end
    threads.each(&:join)
    Whirly.stop

    File.write("health_check_results.json", JSON.pretty_generate(results) + "\n")
    findings = results.reject { |result| %w[reachable skipped].include?(result[:status]) }
    findings.each do |result|
      puts "!#{result[:trigger]} #{result[:template]}: #{result[:status]}\n  #{result[:detail]}"
    end

    counts = results.group_by { |result| result[:status] }.transform_values(&:size)
    summary = counts.map { |status, count| "- #{status}: #{count}" }.join("\n")
    puts summary
    if ENV["GITHUB_STEP_SUMMARY"]
      File.open(ENV["GITHUB_STEP_SUMMARY"], "a") do |file|
        file.puts "## Bang health check\n\n#{summary}\n\nRemote failures are recorded for review. Malformed entries and checker errors fail the job. See the JSON artifact for every result."
      end
    end

    results.any? { |result| %w[invalid_entry invalid_url checker_error].include?(result[:status]) } ? 1 : 0
  end
end

exit BangHealthCheck.run if $PROGRAM_NAME == __FILE__
