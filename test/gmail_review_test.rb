# Reviewing Gmail suggestions: approve adds a dated step to your own application, dismiss hides it,
# approve-all handles every matched one, and nothing touches another account.
require_relative "helper"
require "rack/test"
require "bcrypt"

class GmailReviewTest < Minitest::Test
  include Rack::Test::Methods

  def app = App.app

  def setup
    reset_db!
    @me = account("me@example.com")
    @other = account("other@example.com")
    @acme = job(@me, "Acme", ["Applied"])
    @beta = job(@me, "Beta", ["Applied", "Recruiter Screen"])
    @gone = job(@me, "Gone", ["Applied", "Rejected"])
    @theirs = job(@other, "Theirs", ["Applied"])
    GmailToken.create(account_id: @me, digest: GmailToken.digest("t"), mailbox: "zanedev28@gmail.com")
    @rej = suggestion(@acme, "rejected", "We went with other candidates.")
    @mov = suggestion(@beta, "moving_on", "We'd like to move you forward to the next round.")
    @loose = suggestion(nil, "rejected", "The role has been filled.", candidates: "#{@acme.id},#{@gone.id}")
  end

  def account(email)
    id = DB[:accounts].insert(email: email, status_id: 2)
    DB[:account_password_hashes].insert(id: id, password_hash: BCrypt::Password.create("correct horse battery", cost: 4))
    id
  end

  def job(account_id, company, stages)
    Application.create(account_id: account_id, company: company, applied_on: Date.new(2026, 3, 1))
      .tap { |a| stages.each_with_index { |s, i| a.add_event(stage: s, on: Date.new(2026, 3, 1 + i), note: "") } }
  end

  def suggestion(job, category, sentence, candidates: "")
    EmailMatch.create(account_id: job&.account_id || @me, application_id: job&.id, category: category, sentence: sentence,
                      msg_key: "m#{rand(1e9)}", sender: "Recruiting · jobs@example.com", subject: "Update", email_on: Date.new(2026, 3, 20),
                      candidates: candidates)
  end

  def log_in(email)
    clear_cookies
    get "/login"
    post "/login", "login" => email, "password" => "correct horse battery", "_csrf" => last_response.body[/name="_csrf" value="([^"]+)"/, 1]
    get "/api/session"
    @csrf = JSON.parse(last_response.body)["csrf"]
  end

  def api(verb, path, body = nil)
    custom_request(verb, path, body&.to_json || "", "CONTENT_TYPE" => "application/json", "HTTP_X_CSRF_TOKEN" => @csrf)
    [last_response.status, (JSON.parse(last_response.body) rescue nil)]
  end

  def test_list_approve_and_dismiss
    log_in("me@example.com")
    _, list = api("GET", "/api/gmail/matches")
    assert_equal 3, list.size
    assert_equal "https://mail.google.com/mail/?authuser=zanedev28%40gmail.com#all/#{@rej.msg_key}", list.find { _1["id"] == @rej.id.to_s }["gmail_url"]

    _, res = api("POST", "/api/gmail/matches/#{@rej.id}/approve")
    step = res["job"]["history"].last
    assert_equal ["Rejected", "2026-03-20", "From Gmail: We went with other candidates."], step.values_at("stage", "on", "note")
    _, res = api("POST", "/api/gmail/matches/#{@mov.id}/approve")
    assert_equal "Hiring Manager", res["job"]["history"].last["stage"], "the stage after the current one"

    assert_equal 422, api("POST", "/api/gmail/matches/#{@loose.id}/approve").first, "unmatched needs a pick"
    _, res = api("POST", "/api/gmail/matches/#{@loose.id}/approve", { application_id: @gone.id, stage: "Rejected" })
    assert_equal 1, res["job"]["history"].count { _1["stage"] == "Rejected" }, "already rejected: no second step"
    assert_empty api("GET", "/api/gmail/matches")[1]
    assert_equal %w[approved approved approved], EmailMatch.order(:id).select_map(:status)
  end

  def test_bulk_approve_and_dismiss
    log_in("me@example.com")
    _, res = api("POST", "/api/gmail/matches/bulk", { action: "approve", items: [{ id: @rej.id }, { id: @loose.id, application_id: @gone.id, stage: "Ghosted" }] })
    assert_equal 2, res["done"]
    assert_equal "Rejected", @acme.refresh.history.last.stage
    assert_equal "Ghosted", @gone.refresh.history.last.stage, "a picked application and stage"
    assert_equal 200, api("POST", "/api/gmail/matches/bulk", { action: "dismiss", items: [{ id: @mov.id }] }).first
    assert_equal "Recruiter Screen", @beta.refresh.history.last.stage, "dismissed: unchanged"
    assert_empty api("GET", "/api/gmail/matches")[1]
  end

  def test_bulk_is_all_or_nothing_and_checks_its_input
    log_in("me@example.com")
    loose_unpicked = { id: @loose.id }
    assert_equal 422, api("POST", "/api/gmail/matches/bulk", { action: "approve", items: [{ id: @rej.id }, loose_unpicked] }).first
    assert_equal "Applied", @acme.refresh.history.last.stage, "rolled back"
    assert_equal 3, api("GET", "/api/gmail/matches")[1].size
    assert_equal 422, api("POST", "/api/gmail/matches/bulk", { action: "delete", items: [{ id: @rej.id }] }).first
    assert_equal 422, api("POST", "/api/gmail/matches/bulk", { action: "dismiss", items: [] }).first
    assert_equal 422, api("POST", "/api/gmail/matches/bulk", { action: "approve", items: [{ id: @rej.id, application_id: @theirs.id }] }).first, "not their application"
    log_in("other@example.com")
    assert_equal 422, api("POST", "/api/gmail/matches/bulk", { action: "dismiss", items: [{ id: @rej.id }] }).first, "not your email"
    assert_equal "pending", @rej.refresh.status
  end

  def test_moving_on_after_a_rejection_suggests_the_next_real_stage
    log_in("me@example.com")
    m = suggestion(@gone, "moving_on", "Next round!")
    _, res = api("POST", "/api/gmail/matches/#{m.id}/approve")
    assert_equal "Recruiter Screen", res["job"]["history"].last["stage"]
  end

  def test_a_named_step_wins_when_it_is_further_along
    log_in("me@example.com")
    m = suggestion(@acme, "moving_on", "We'd like to schedule a technical interview.")
    _, res = api("POST", "/api/gmail/matches/#{m.id}/approve")
    assert_equal "Technical Interview", res["job"]["history"].last["stage"]
    m = suggestion(@beta, "moving_on", "Next, a quick phone screen.") # Beta is already past the screen
    _, res = api("POST", "/api/gmail/matches/#{m.id}/approve")
    assert_equal "Hiring Manager", res["job"]["history"].last["stage"]
  end

  # Backfilling progress on a job that ended in a rejection: the step lands on the email's date,
  # before the rejection, so the job still ends Rejected but shows how far it got.
  def test_an_earlier_step_keeps_the_rejection_last
    log_in("me@example.com")
    job = job(@me, "Late", [])
    job.add_event(stage: "Applied", on: Date.new(2026, 3, 1), note: "")
    job.add_event(stage: "Rejected", on: Date.new(2026, 3, 20), note: "")
    early = EmailMatch.create(account_id: @me, application_id: job.id, category: "moving_on", sentence: "Here's your take-home.",
                              msg_key: "early", sender: "x", subject: "Take-home", email_on: Date.new(2026, 3, 10), candidates: "")
    same_day = EmailMatch.create(account_id: @me, application_id: job.id, category: "moving_on", sentence: "Final round invite.",
                                 msg_key: "same", sender: "x", subject: "Final round", email_on: Date.new(2026, 3, 20), candidates: "")
    api("POST", "/api/gmail/matches/#{early.id}/approve", { stage: "Take-home" })
    _, res = api("POST", "/api/gmail/matches/#{same_day.id}/approve", { stage: "Final Round" })
    assert_equal %w[Applied Take-home Final\ Round Rejected], res["job"]["history"].map { _1["stage"] }
  end

  def test_other_accounts_cannot_review_or_target_your_data
    log_in("other@example.com")
    assert_empty api("GET", "/api/gmail/matches")[1]
    assert_equal 404, api("POST", "/api/gmail/matches/#{@rej.id}/approve").first
    assert_equal 404, api("POST", "/api/gmail/matches/#{@rej.id}/dismiss").first
    log_in("me@example.com")
    assert_equal 422, api("POST", "/api/gmail/matches/#{@loose.id}/approve", { application_id: @theirs.id }).first, "can't point at their application"
    assert_equal ["Applied"], @theirs.refresh.history.map(&:stage)
  end

  def test_a_jobs_emails_leave_out_dismissed_and_other_accounts
    filed = suggestion(@acme, "context", "Thanks for applying!").tap { _1.update(status: "filed") }
    suggestion(@acme, "rejected", "Not you.").update(status: "dismissed")
    log_in("me@example.com")
    st, list = api("GET", "/api/jobs/#{@acme.id}/emails")
    assert_equal 200, st
    assert_equal [@rej.id.to_s, filed.id.to_s].sort, list.map { _1["id"] }.sort
    refute_includes api("GET", "/api/gmail/matches")[1].map { _1["id"] }, filed.id.to_s, "filed emails stay out of the Inbox"
    log_in("other@example.com")
    assert_equal 404, api("GET", "/api/jobs/#{@acme.id}/emails").first
  end
end
