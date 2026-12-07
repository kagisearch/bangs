require "rspec"
require "tmpdir"
require_relative "../scripts/health_check"

RSpec.describe BangHealthCheck do
  let(:bang) { {"t" => "test", "u" => "https://example.com/search?q={{{s}}}"} }

  def response(type, code, location = nil)
    result = type.new("1.1", code, "Test")
    result["location"] = location if location
    result
  end

  describe ".url_for" do
    it "encodes Unicode and spaces without double-encoding existing escapes" do
      url = described_class.url_for("https://example.com/sök?q={{{s}}}&city=New York&encoded=%C3%B6")
      expect(url.to_s).to eq("https://example.com/s%C3%B6k?q=example&city=New%20York&encoded=%C3%B6")
    end

    it "does not send browser-only fragments" do
      url = described_class.url_for('https://example.com/#search={"text":"{{{s}}}"}#extra')
      expect(url.to_s).to eq("https://example.com/")
    end

    it "preserves a literal %23 in the query when removing a fragment" do
      url = described_class.url_for("https://example.com/search?q=C%23&term={{{s}}}#results")
      expect(url.request_uri).to eq("/search?q=C%23&term=example")
    end
  end

  describe ".check" do
    it "skips internal Kagi paths" do
      expect(described_class).not_to receive(:response_for)
      expect(described_class.check(bang.merge("u" => "/search?q={{{s}}}"))[:status]).to eq("skipped")
    end

    it "recognizes reachable endpoints" do
      allow(described_class).to receive(:response_for).and_return(response(Net::HTTPOK, "200"))
      expect(described_class.check(bang)[:status]).to eq("reachable")
    end

    it "follows relative redirects, including Unicode locations" do
      expect(described_class).to receive(:response_for).with(URI("https://example.com/a/b/search?q=example"))
        .and_return(response(Net::HTTPMovedPermanently, "301", "../sök?q=example"))
      expect(described_class).to receive(:response_for).with(URI("https://example.com/a/s%C3%B6k?q=example"))
        .and_return(response(Net::HTTPOK, "200"))
      nested = bang.merge("u" => "https://example.com/a/b/search?q={{{s}}}")
      expect(described_class.check(nested)[:status]).to eq("reachable")
    end

    it "bounds redirect loops" do
      allow(described_class).to receive(:response_for).and_return(response(Net::HTTPFound, "302", "/loop"))
      expect(described_class.check(bang)[:status]).to eq("redirect_error")
      expect(described_class).to have_received(:response_for).exactly(6).times
    end

    it "rejects non-HTTP redirects" do
      allow(described_class).to receive(:response_for).and_return(response(Net::HTTPFound, "302", "ftp://example.com/file"))
      expect(described_class.check(bang)[:status]).to eq("redirect_error")
    end

    [401, 403, 429].each do |code|
      it "does not call HTTP #{code} offline" do
        allow(described_class).to receive(:response_for).and_return(Net::HTTPResponse.new("1.1", code.to_s, "Restricted"))
        expect(described_class.check(bang)[:status]).to eq("access_restricted")
      end
    end

    it "reports HTTP errors instead of silently accepting them" do
      allow(described_class).to receive(:response_for).and_return(response(Net::HTTPNotFound, "404"))
      expect(described_class.check(bang)).to include(status: "http_error", http_status: 404)
    end

    {
      SocketError => "dns_error",
      OpenSSL::SSL::SSLError => "tls_error",
      Net::OpenTimeout => "timeout",
      Net::ReadTimeout => "timeout",
      Errno::ECONNREFUSED => "connection_error"
    }.each do |error, status|
      it "reports #{error} as #{status}, not a confirmed offline website" do
        allow(described_class).to receive(:response_for).and_raise(error)
        expect(described_class.check(bang)[:status]).to eq(status)
      end
    end
  end

  describe ".run" do
    around do |example|
      Dir.mktmpdir do |dir|
        Dir.chdir(dir) do
          Dir.mkdir("data")
          File.write("data/kagi_bangs.json", "[]")
          example.run
        end
      end
    end

    before do
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("GITHUB_STEP_SUMMARY").and_return("summary.md")
      allow(described_class).to receive(:puts)
    end

    def run_check(entries)
      File.write("data/bangs.json", JSON.generate(entries))
      described_class.run
    end

    def statuses
      JSON.parse(File.read("health_check_results.json")).map { |result| result.fetch("status") }
    end

    it "publishes remote failures for review and exits successfully" do
      allow(described_class).to receive(:response_for) do |url|
        case url.path
        when "/restricted" then response(Net::HTTPForbidden, "403")
        when "/missing" then response(Net::HTTPNotFound, "404")
        when "/redirect" then response(Net::HTTPFound, "302", "ftp://example.com/file")
        when "/timeout" then raise Net::ReadTimeout
        when "/bad-gzip" then raise Zlib::DataError, "incorrect header check"
        end
      end
      entries = %w[restricted missing redirect timeout bad-gzip].map { |path| bang.merge("u" => "https://example.com/#{path}") }
      expect(run_check(entries)).to eq(0)
      expect(statuses).to eq(%w[access_restricted http_error redirect_error timeout connection_error])
      expect(File.read("summary.md")).to include("- http_error: 1")
    end

    it "writes malformed entries to the artifact and exits unsuccessfully" do
      expect(run_check([nil, bang.merge("u" => "ftp://example.com/"), bang.merge("u" => "/search")])).to eq(1)
      expect(statuses).to eq(%w[invalid_entry invalid_url skipped])
    end

    it "records unexpected checker errors and exits unsuccessfully" do
      allow(described_class).to receive(:response_for).and_raise(RuntimeError, "unexpected error")
      expect(run_check([bang])).to eq(1)
      expect(statuses).to eq(["checker_error"])
    end
  end

  describe ".response_for" do
    it "uses HTTPS with bounded connection, read, and write timeouts" do
      http = instance_double(Net::HTTP)
      expect(Net::HTTP).to receive(:start).with("example.com", 443,
        use_ssl: true, open_timeout: 15, read_timeout: 15, write_timeout: 15).and_yield(http)
      expect(http).to receive(:request) do |request|
        expect(request.path).to eq("/search?q=example")
        expect(request["User-Agent"]).to include("KagiBangHealthCheck")
      end
      described_class.response_for(URI("https://example.com/search?q=example"))
    end
  end
end
