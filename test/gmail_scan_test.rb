# Sorting and matching job emails, with made-up emails (no network).
require "minitest/autorun"
require "date"
require "set"
require_relative "../gmail_scan"

class GmailScanTest < Minitest::Test
  def email(subject: "", text: "", from_name: "", from_address: "jobs@example.com", date: Date.new(2026, 3, 10))
    { subject:, text:, from_name:, from_address:, date: }
  end

  def test_rejections_win_over_thank_you
    r = GmailScan.classify(email(subject: "Your application to Acme",
      text: "Thank you for applying. Unfortunately, we have decided to move forward with other candidates whose experience fits more closely. Best of luck!"))
    assert_equal :rejected, r[:category]
    assert_equal "Unfortunately, we have decided to move forward with other candidates whose experience fits more closely.", r[:sentence]
  end

  def test_moving_on_and_confirmation_and_unrelated
    assert_equal :moving_on, GmailScan.classify(email(text: "We'd love to schedule a call. Here's my calendly.com/sam link."))[:category]
    assert_equal :confirmation, GmailScan.classify(email(subject: "Thanks for applying to Acme!", text: "We've received your application."))[:category]
    assert_nil GmailScan.classify(email(subject: "Weekly newsletter", text: "Ten tips for your garden."))
  end

  APPS = [
    { id: 1, company: "Acme, Inc.", title: "Support Engineer", applied_on: Date.new(2026, 3, 1) },
    { id: 2, company: "Cribl", title: "Software Engineer, Streaming Integrations", applied_on: Date.new(2026, 2, 1) },
    { id: 3, company: "Cribl", title: "Senior Software Engineer (metrics and alerts)", applied_on: Date.new(2026, 2, 5) },
    { id: 4, company: "Scale", title: "Forward Deployed Engineer", applied_on: Date.new(2026, 2, 1) },
    { id: 5, company: "Later Co", title: "Engineer", applied_on: Date.new(2026, 4, 1) },
  ].freeze

  def test_match_by_sender_name_subject_or_domain
    assert_equal 1, GmailScan.match(email(from_name: "Acme Recruiting", from_address: "no-reply@greenhouse.io"), APPS)[:app][:id]
    assert_equal 1, GmailScan.match(email(from_address: "talent@acme.com"), APPS)[:app][:id]
    assert_equal 1, GmailScan.match(email(from_address: "talent@careers.acme.com"), APPS)[:app][:id]
    assert_equal 1, GmailScan.match(email(subject: "Update on your Acme application"), APPS)[:app][:id]
  end

  def test_ats_domains_and_short_words_in_the_body_dont_match
    assert_nil GmailScan.match(email(from_address: "no-reply@lever.co", text: "We build at scale."), APPS)[:app]
    assert_equal 4, GmailScan.match(email(from_name: "Scale AI Recruiting"), APPS)[:app][:id], "\"Scale AI\" is Scale"
  end

  def test_saved_names_that_differ_from_the_senders_still_match
    apps = [{ id: 7, company: "Hingehealth", title: "Software Engineer II", applied_on: Date.new(2026, 2, 19) },
            { id: 8, company: "NIQ", title: "FDE AI Engineer", url: "https://jobs.smartrecruiters.com/oneclick-ui/company/NielsenIQ/publication/c2", applied_on: Date.new(2026, 9, 23) },
            { id: 9, company: "Nava", title: "SE", url: "https://jobs.smartrecruiters.com/Nava3/7439", applied_on: Date.new(2026, 8, 12) }]
    hinge = email(from_name: "Hinge Health Hiring Team", from_address: "no-reply@ashbyhq.com", subject: "Thanks for your interest in Hinge Health")
    assert_equal 7, GmailScan.match(hinge, apps)[:app][:id]
    niq = email(from_name: "NielsenIQ Hiring Team", from_address: "notifications@smartrecruiters.com",
                subject: "Thanks for applying at NielsenIQ to Forward Deployed AI Engineer (Multiple Levels)", date: Date.new(2026, 10, 26))
    assert_equal [8], GmailScan.match(niq, apps)[:candidates].map { _1[:id] }, "a link's company is only offered"
    assert_equal "the zebra", GmailScan.key(GmailScan.ats_slug("https://jobs.ashbyhq.com/The%20zebra/b350"))
    assert_nil GmailScan.match(email(from_name: "DentalXChange", from_address: "no-reply@us.greenhouse-mail.io"), apps)[:app]
  end

  def test_names_one_letter_off_are_offered
    apps = [{ id: 1, company: "Automatic", title: "SE", applied_on: Date.new(2026, 1, 1) },
            { id: 2, company: "Twilo", title: "SE", applied_on: Date.new(2026, 1, 1) },
            { id: 3, company: "MongoDB Careers", title: "SE", applied_on: Date.new(2026, 1, 1) }]
    assert_equal [1], GmailScan.match(email(from_address: "jobs@automattic.com", subject: "Your application to work at Automattic"), apps)[:candidates].map { _1[:id] }
    assert_equal [2], GmailScan.match(email(from_address: "no-reply@twilio.com", subject: "Twilio Update"), apps)[:candidates].map { _1[:id] }
    assert_equal 3, GmailScan.match(email(from_address: "no-reply@mongodb.com"), apps)[:app][:id]
  end

  def test_role_title_picks_between_applications_to_one_company
    m = GmailScan.match(email(from_name: "Cribl", subject: "Software Engineer, Streaming Integrations: an update"), APPS)
    assert_equal [2, :role], [m[:app][:id], m[:confidence]]
    unclear = GmailScan.match(email(from_name: "Cribl", subject: "An update on your application"), APPS)
    assert_nil unclear[:app]
    assert_equal [2, 3], unclear[:candidates].map { _1[:id] }
  end

  def test_move_forward_in_a_rejection_isnt_a_role_title
    apps = [{ id: 10, company: "Bland AI", title: "Forward Deployed Engineer", applied_on: Date.new(2026, 2, 24) },
            { id: 11, company: "Bland", title: "Internal Platform Engineer", applied_on: Date.new(2026, 11, 17) }]
    m = GmailScan.match(email(from_name: "Wesley Sheh", from_address: "wesley@bland.ai", subject: "Thanks for spending time with us - Bland AI",
                              text: "After careful consideration, we've decided not to move forward at this time.", date: Date.new(2026, 12, 15)), apps)
    assert_nil m[:app]
    assert_equal [10, 11], m[:candidates].map { _1[:id] }
    m = GmailScan.match(email(from_address: "wesley@bland.ai", subject: "Your Internal Platform Engineer application - Bland AI",
                              date: Date.new(2026, 12, 15)), apps)
    assert_equal [11, :role], [m[:app][:id], m[:confidence]]
  end

  def test_only_applications_sent_before_the_email
    assert_nil GmailScan.match(email(from_name: "Later Co", date: Date.new(2026, 3, 10)), APPS)[:app]
    assert_equal 5, GmailScan.match(email(from_name: "Later Co", date: Date.new(2026, 4, 2)), APPS)[:app][:id]
  end
end


# Cases taken from a first real scan, where the earlier rules went wrong.
class GmailRealWorldTest < Minitest::Test
  def email(subject: "", text: "", from_name: "", from_address: "jobs@example.com", date: Date.new(2026, 10, 1))
    { subject:, text:, from_name:, from_address:, date: }
  end

  def cat(**kw) = GmailScan.classify(email(**kw))&.fetch(:category)

  def test_receipts_that_mention_next_steps_are_confirmations
    assert_equal :confirmation, cat(subject: "Thank you for applying to Steno!", text: "If your profile is a good fit for the role, we'll be in touch shortly about next steps.")
    assert_equal :confirmation, cat(subject: "Your first step with Auctus", text: "We will send an email with next steps once we review your application.")
    assert_equal :confirmation, cat(subject: "Zane, your application was sent to Celestron, LLC.", text: "Your application was sent to Celestron. Next steps: people also viewed Snowflake.")
  end

  def test_clear_invitations_are_moving_on_even_after_a_thank_you
    assert_equal :moving_on, cat(subject: "Thanks for applying", text: "We'd like to schedule a call with you this week.")
    assert_equal :moving_on, cat(subject: "Re: Helpt opportunity", text: "As a next step in our hiring process, we'd love for you to complete a short exercise.")
    assert_equal :moving_on, cat(subject: "Checking your availability for a phone interview", text: "")
    assert_equal :moving_on, cat(subject: "Thanks for Applying to Bland.ai — Let's Chat!",
                                 text: "We've reviewed your application and would love to connect for an initial conversation.")
  end

  # Real receipts that named an interview or a call only as something that might happen later.
  def test_maybes_and_promises_arent_invitations
    assert_equal :confirmation, cat(subject: "Thank you for applying to ClickHouse!",
      text: "Our team will review your application. In the meantime, we would like to invite you to follow us on LinkedIn to stay in touch.")
    refute_equal :moving_on, cat(subject: "Software Engineer III - Lab Data Automation - TetraScience",
      text: "Thank you for your application. If you are among qualified candidates, you will receive an email from one of our recruiters to schedule a phone interview.")
    assert_equal :confirmation, cat(subject: "Thank you for applying!",
      text: "If your application seems like a good fit for the position, we will reach out to you to schedule a time to discuss this opportunity further.")
    refute_equal :moving_on, cat(subject: "Flock Safety | Update on Your Application",
      text: "Hi Zane, Thank you so much for your interest in Flock Safety and for taking the time to consider us as the next step in your career.")
    refute_equal :moving_on, cat(subject: "Your application", text: "Should you be selected, we'll schedule a call with the hiring manager.")
    refute_equal :moving_on, cat(subject: "Following up on your application", text: "We're still reviewing. If it's a good fit, we will reach out to schedule a call.")
    refute_equal :moving_on, cat(subject: "Re: Support Engineer role", text: "Thanks for checking in! If there's a match, someone from our team will set up a time to chat.")
  end

  def test_real_invitations_with_an_if_still_count
    assert_equal :moving_on, cat(subject: "Next steps", text: "We'd like to schedule a call. Let me know if you are available Tuesday.")
    assert_equal :moving_on, cat(subject: "Acme", text: "Please share your availability if you are still interested.")
    assert_equal :moving_on, cat(subject: "Interview", text: "We'd like to invite you to interview with the team.")
  end

  def test_vague_next_steps_and_reply_subjects_arent_invites
    assert_equal :context, cat(subject: "Your application", text: "We'll share next steps soon.")
    assert_nil cat(subject: "Re: Schedule an interview", text: "Tuesday works, thanks!")
    assert_equal :moving_on, cat(subject: "Re: Acme role", text: "Could we schedule a call this week?")
  end

  def test_next_steps_outside_a_job_email_is_ignored
    assert_nil cat(subject: "Swappa Listing (LALP58577)", text: "*Next steps:* 1. Ship your phone.")
    assert_nil cat(subject: "Earn rewards and affiliate credit", text: "Useful next steps: short paths, clear wins.")
  end

  def test_more_rejection_wording
    assert_equal :rejected, cat(subject: "Counter Sales Associate has been filled.", text: "We regret to inform you that we have filled or closed this position.")
    assert_equal :rejected, cat(text: "Unfortunately we've reviewed your application and have decided we won't move forward.")
  end

  def test_filled_or_closed_roles_with_a_word_in_between_are_rejections
    flock = "Thank you so much for your interest in Flock as the next step in your career. Unfortunately, the Software Engineer III (Planner) role has recently been filled."
    r = GmailScan.classify(email(subject: "Flock", text: flock))
    assert_equal [:rejected, "Unfortunately, the Software Engineer III (Planner) role has recently been filled."], [r[:category], r[:sentence]]
    assert_equal :rejected, cat(text: "The position has now been filled.")
    assert_equal :rejected, cat(text: "This role is no longer available.")
    assert_equal :rejected, cat(text: "The position has been closed.")
  end

  APPS = [{ id: 1, company: "Snowflake", title: "Solutions Engineer", applied_on: Date.new(2026, 2, 2) },
          { id: 2, company: "PoolCorp", title: "Counter Sales Associate", applied_on: Date.new(2026, 9, 1) },
          { id: 3, company: "RealPage", title: "Help Desk Coordinator", applied_on: Date.new(2026, 9, 1) }].freeze

  def test_company_names_in_the_body_dont_match
    m = GmailScan.match(email(from_name: "LinkedIn", from_address: "jobs-noreply@linkedin.com", subject: "Your application was sent to Celestron",
                              text: "People also viewed: Snowflake Solutions Engineer"), APPS)
    assert_nil m[:app]
  end

  def test_job_site_senders_match_by_the_name_before_the_at
    assert_equal 2, GmailScan.match(email(from_address: "poolcorp@myworkday.com", subject: "Position update"), APPS)[:app][:id]
    assert_equal 3, GmailScan.match(email(from_name: "Do Not Reply", from_address: "realpagepms+email+4e2q@icims.com", subject: "Thank You"), APPS)[:app][:id]
    assert_nil GmailScan.match(email(from_address: "no-reply@myworkday.com", subject: "Update"), APPS)[:app]
  end
end

class GmailSentenceTest < Minitest::Test
  def test_the_sentence_comes_from_the_body_when_it_has_the_phrase
    r = GmailScan.classify({ subject: "Next steps", text: "Hi Zane. Here are the next steps for your interview. Thanks!" })
    assert_equal "Here are the next steps for your interview.", r[:sentence]
  end
end
