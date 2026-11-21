require "addressable/uri"
require "uri"

module BangHealthCheck
  def self.url_for(template)
    url = Addressable::URI.parse(template.gsub("{{{s}}}", "example").strip)
    # Fragments are interpreted by the browser, never sent to the server.
    url.fragment = nil
    URI.parse(url.normalize.to_s)
  end
end
