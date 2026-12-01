# rake gmail:refile re-sorts pending next steps with the current rules, from each one's saved sentence.
require_relative "helper"
require "rake"

class GmailRefileTest < Minitest::Test
  def setup
    reset_db!
    @me = DB[:accounts].insert(email: "me@example.com", status_id: 2)
    @job = Application.create(account_id: @me, company: "Acme", applied_on: Date.new(2026, 1, 1))
    Rake.application = Rake::Application.new
    Rake.load_rakefile(File.expand_path("../Rakefile", __dir__))
  end

  def suggestion(sentence, job: @job, category: "moving_on")
    EmailMatch.create(account_id: @me, application_id: job&.id, category:, sentence:, msg_key: "m#{rand(1e9)}",
                      sender: "Acme · jobs@acme.com", subject: "Update", email_on: Date.new(2026, 1, 2))
  end

  def test_refile
    real = suggestion("We'd like to schedule a call this week.")
    maybe = suggestion("If it's a good fit, we will reach out to schedule a call.")
    loose = suggestion("If your application is a fit, we'll schedule a phone screen.", job: nil)
    filled = suggestion("Unfortunately, the role has recently been filled.")
    rejection = suggestion("Something the rules no longer catch.", category: "rejected")
    ENV["DRY"] = "1"
    capture_io { Rake::Task["gmail:refile"].invoke }
    assert_equal "pending", maybe.refresh.status, "a dry run changes nothing"
    ENV.delete("DRY")
    Rake::Task["gmail:refile"].reenable
    out, = capture_io { Rake::Task["gmail:refile"].invoke }
    assert_match "filed_under_application", out
    assert_equal [%w[moving_on pending], %w[context filed], %w[context dismissed], %w[rejected pending], %w[rejected pending]],
                 [real, maybe, loose, filled, rejection].map { [_1.refresh.category, _1.status] }
  end
end
