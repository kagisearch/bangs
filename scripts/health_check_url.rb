require "addressable/uri"
require "uri"

module BangHealthCheck
  def self.url_for(template)
    http_url(Addressable::URI.parse(template.gsub("{{{s}}}", "example").strip))
  end

  def self.http_url(url)
    # Fragments are interpreted by the browser, never sent to the server.
    url.fragment = nil
    uri = URI.parse(url.normalize.to_s)
    unless uri.is_a?(URI::HTTP) && !uri.host.to_s.empty? && (1..65535).cover?(uri.port)
      raise URI::InvalidURIError, "Expected an HTTP(S) URL with a host and valid port"
    end
    uri
  end
end
