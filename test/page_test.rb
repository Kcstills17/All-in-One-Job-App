# The dashboard page: behind login, loads only its own files, and nothing in it runs inline.
require_relative "helper"
require "rack/test"

class PageTest < Minitest::Test
  include Rack::Test::Methods

  def app = App.app
  PUBLIC = File.expand_path("../public", __dir__)

  def test_dashboard_needs_login
    get "/"
    assert_equal "/login", URI(last_response.location).path
  end

  def test_assets_are_served_with_a_strict_policy
    %w[/app.js /followups.js /calendar.js /resumes.js /interviews.js /inbox.js /app.css /vendor/d3.min.js /vendor/d3-sankey.min.js].each do |path|
      get path
      assert_equal 200, last_response.status, path
      assert_equal "no-cache", last_response.headers["cache-control"], "#{path}: re-checked after every deploy"
    end
    get "/login" # rendered pages (the dashboard included) carry the policy; browsers apply it to what they load
    policy = last_response.headers["content-security-policy"]
    assert_match "script-src 'self'", policy
    refute_match(/script-src[^;]*(unsafe-inline|http)/, policy)
  end

  # Install on phone: the manifest and every icon it names are served without logging in, and the policy allows it.
  def test_installable
    get "/manifest.json"
    assert_equal 200, last_response.status
    manifest = JSON.parse(last_response.body)
    assert_equal ["/", "standalone"], manifest.values_at("start_url", "display")
    (manifest["icons"].map { _1["src"] } + ["/icons/apple-touch-icon.png"]).uniq.each do |src|
      get src
      assert_equal [200, "image/png"], [last_response.status, last_response.content_type], src
    end
    assert_equal %w[192x192 512x512], manifest["icons"].map { _1["sizes"] }.uniq
    get "/login"
    assert_match "manifest-src 'self'", last_response.headers["content-security-policy"]
    assert_includes last_response.body, %(rel="manifest")
    assert_includes File.read(File.join(PUBLIC, "index.html")), %(rel="manifest")
  end

  # The policy blocks inline scripts and handlers, so one slipping in would silently break the page.
  def test_page_has_no_inline_scripts_or_handlers
    html = File.read(File.join(PUBLIC, "index.html"))
    assert_empty html.scan(/<script(?![^>]*\bsrc=)[^>]*>/), "inline <script>"
    files = [html, *%w[app.js interviews.js inbox.js].map { File.read(File.join(PUBLIC, _1)) }]
    assert_empty files.flat_map { _1.scan(/<[a-z][^>]*\son[a-z]+=/i) }, "inline on*= handler"
    assert_empty html.scan(%r{src="https?://}), "script from another site"
  end
end
