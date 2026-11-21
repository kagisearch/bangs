require "rspec"
require_relative "../scripts/health_check_url"

RSpec.describe BangHealthCheck do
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
end
