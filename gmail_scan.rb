require "uri"
# Sorting and matching job emails. No network: GmailIngest hands it plain emails from the Gmail
# script, so the rules can be tested and tuned on their own.
#
# An email is { from_name:, from_address:, subject:, text:, date: }.
module GmailScan
  # Checked in this order; the first group with a matching phrase wins:
  # 1. rejected: rejections often also say "thank you for applying", so they go first
  # 2. moving_on: clear invitations (schedule, interview, assessment)
  # 3. confirmation: "thanks for applying, we'll be in touch about next steps" is only a receipt (skipped)
  # 4. maybe_moving_on: vague "next steps" wording in an email about a job: context, not an invite
  RULES = {
    rejected: [
      "not moving forward", "not be moving forward", "won't be moving forward", "will not be moving forward",
      "not to move forward", "move forward with other candidates", "moving forward with other candidates",
      "pursue other candidates", "other candidates whose", "other candidates who", "decided not to proceed",
      "not been selected", "were not selected", "was not selected", "unable to offer you", "position has been filled",
      "role has been filled", "has been filled", "filled or closed", "decided to go in a different direction",
      "regret to inform", "not a match for", "no longer under consideration", "will not be proceeding",
      "won't be proceeding", "decided to move on", "decided we won't", "it is unfortunate that",
      # Patterns, for wording with a word in between: "has recently been filled", "is no longer available".
      /\b(has|have)( \w+)? been (filled|closed)\b/, /\b(role|position|job|opening) is no longer (open|available)\b/
    ],
    moving_on: [
      "schedule a call", "schedule a time", "schedule an interview", "schedule your interview", "set up a time",
      "set up a call", "like to invite you", "invite you to interview", "invite you to a", "phone interview",
      "phone screen", "video interview", "technical interview", "take-home", "take home assignment", "coding challenge",
      "coding assessment", "online assessment", "complete an assessment", "love for you to complete", "calendly.com",
      "your availability", "times that work", "move you forward", "moving you forward", "advance you to", "next round",
      "love to connect", "initial conversation", "intro call", "introductory call"
    ],
    confirmation: [
      "received your application", "thank you for applying", "thanks for applying", "application has been received",
      "application was received", "thank you for your application", "thanks for your interest", "we've received your",
      "your application was sent to", "submitting your application", "if your experience aligns",
      "if your profile is a good fit", "if your background is a match", "we will contact you", "we'll be in touch",
      "we will be in touch", "once we review your application"
    ],
    maybe_moving_on: ["next steps", "next step in", "advance to the next"]
  }.freeze
  # Invite wording that isn't an invitation: a receipt's "if your application is a fit, we'll reach out to
  # schedule a call", "you will receive an email to schedule an interview", "follow us on LinkedIn", or
  # "the next step in your career". Checked on the sentence holding the phrase. "Let me know if you are
  # available" stays an invitation.
  NOT_AN_INVITE = Regexp.union(
    /\bif (you are|you're) (among|selected|chosen|shortlisted|qualified|a (good |strong )?(fit|match))/,
    /\bif your (application|profile|background|experience|skills|qualifications|resume)/,
    /\bif (it's|its|it is|there's|there is|this is) a (good |strong |great )?(fit|match)/,
    /\bif (selected|chosen|shortlisted|qualified|we (decide|feel|think|determine|move))/,
    /\bshould (you|your \w+) (be|move|progress|advance|match)/, /\bonce (we|our team) (review|have reviewed)/,
    /\b(we|our team|someone|a recruiter|one of our \w+) (will|may|would) (reach out|contact you|be in touch|get back|follow up)/,
    /\byou (will|may|would) (receive|hear|be contacted)/,
    /follow us|linkedin|newsletter|talent (community|network|pool)|job alert|your career/)
  JOB_WORDS = /\b(application|applied|applying|interview|candidate|position|role|resume|hiring|recruit)/i

  # Mail from these hosts is sent on a company's behalf, so their domain says nothing about the company.
  ATS_DOMAINS = %w[greenhouse.io greenhouse-mail.io lever.co hire.lever.co ashbyhq.com myworkday.com workday.com
                   workablemail.com workable.com smartrecruiters.com icims.com jobvite.com bamboohr.com rippling.com
                   breezy.hr recruitee.com teamtailor.com jazzhr.com applytojob.com gem.com dover.com paradox.ai
                   linkedin.com indeed.com ycombinator.com workatastartup.com gmail.com outlook.com].freeze

  # The category (:rejected, :moving_on, :confirmation, :context) and the sentence that decided it,
  # or nil for emails with no job wording.
  def self.classify(email)
    text = "#{email[:subject]}. #{email[:text]}".gsub(/\s+/, " ")
    # A reply's subject repeats the first email's ("Re: Schedule an interview"), so only its own text counts.
    down = (email[:subject].to_s.match?(/\A\s*re\s*:/i) ? email[:text].to_s : text).downcase
    body = email[:text].to_s.gsub(/\s+/, " ")
    RULES.each do |group, phrases|
      next if group == :maybe_moving_on && !text.match?(JOB_WORDS)
      invite = %i[moving_on maybe_moving_on].include?(group)
      # The first phrase whose sentence holds up: invites can't be a maybe, a promise or about LinkedIn.
      phrase, sentence = phrases.lazy.filter_map do |rule|
        phrase = rule.is_a?(Regexp) ? down[rule] : (rule if down.include?(rule))
        sentence = phrase && sentence_with(body.downcase.include?(phrase) ? body : text, phrase)
        [phrase, sentence] if sentence && !(invite && sentence.downcase.match?(NOT_AN_INVITE))
      end.first
      return { category: group == :maybe_moving_on ? :context : group, phrase:, sentence: } if phrase
    end
    nil
  end

  def self.sentence_with(text, phrase)
    i = text.downcase.index(phrase)
    from = (text.rindex(/[.!?]\s/, i) || -2) + 2
    to = text.index(/[.!?](\s|\z)/, i + phrase.size) || text.size - 1
    text[from..to].strip[0, 240]
  end

  # "Acme, Inc." -> "acme"; "Insight Global / CACI" -> "insight global caci"
  def self.key(name) = name.to_s.downcase.gsub(/\b(inc|llc|ltd|corp|co|corporation|company|technologies|labs|ai|hq|careers|jobs)\b\.?/, " ")
                                         .gsub(/[^a-z0-9]+/, " ").strip

  def self.ats_slug(url)
    url.to_s[%r{(?:greenhouse\.io|lever\.co|ashbyhq\.com|smartrecruiters\.com(?:/oneclick-ui/company)?|workable\.com)/([\w%-]+)}i, 1]
      .then { URI.decode_www_form_component(_1.to_s) }.tr("-_", " ").sub(/\d+\z/, "")
  end

  # Which application an email is about. Returns { app:, confidence: :company | :role } or
  # { app: nil, candidates: [...] } when it's ambiguous or unknown. `apps` are hashes with
  # :id, :company, :title, :url, :applied_on (Date or nil); only those applied on or before the email count.
  def self.match(email, apps)
    address = email[:from_address].to_s.downcase
    domain = address[/@([^>]+)\z/, 1].to_s
    # Job sites send for many companies: their domain says nothing, but the part before the @ often
    # does (poolcorp@myworkday.com, realpagepms+autoreply@icims.com).
    ats = ATS_DOMAINS.any? { domain == _1 || domain.end_with?(".#{_1}") }
    local = ats ? address[/\A([a-z0-9]+)/, 1].to_s : ""
    domain_word = ats ? "" : domain.split(".")[-2].to_s # careers.acme.com -> acme
    # Only the sender's name, the subject and the address count. Bodies are left out: they're full of
    # other companies' names (LinkedIn's "people also viewed", signatures, newsletters).
    strong = " #{key("#{email[:from_name]} #{email[:subject]}")} "
    eligible = apps.select { |a| !a[:applied_on] || !email[:date] || a[:applied_on] <= email[:date] }
    glued = strong.delete(" ")
    hit = lambda do |k|
      squashed = k.delete(" ")
      strong.include?(" #{k} ") || (domain_word.size > 2 && squashed == domain_word) ||
        (squashed.size >= 5 && local.start_with?(squashed)) ||
        (squashed.size >= 6 && glued.include?(squashed)) # "Hingehealth" saved, "Hinge Health" sent
    end
    hits = eligible.filter_map { |a| (k = key(a[:company])).empty? || !hit[k] ? nil : [a, k.delete(" ").size] }
    if hits.empty?
      # A saved name can differ from the one the company signs with ("NIQ" vs "NielsenIQ"), so the
      # company in a job-site link (jobs.smartrecruiters.com/NielsenIQ/...) is offered as a likely
      # match. Only offered: a link pasted into the wrong application would otherwise misfile emails.
      # Names one letter off ("Automatic", "Twilo", "Weight & Biases") are offered the same way.
      # Only the sender is compared: subjects are full of words a letter off a company ("interest").
      sender = key(email[:from_name]).split - %w[reply noreply hiring talent recruiting team]
      grams = (1..3).flat_map { |n| sender.each_cons(n).map(&:join) } + [domain_word, local]
      near = ->(k) { (k = k.delete(" ")).size >= 5 && grams.any? { (_1.size - k.size).abs <= 1 && DidYouMean::Levenshtein.distance(_1, k) <= 1 } }
      return { app: nil, candidates: eligible.select { (k = key(ats_slug(_1[:url]))).size > 2 && hit[k] || near[key(_1[:company])] } }
    end
    # The longest company name wins when one contains another ("Scale" vs "Scale AI").
    best = hits.map(&:last).max
    list = hits.select { _2 == best }.map(&:first)
    return { app: list.first, confidence: :company } if list.size == 1

    # Hiring-email filler doesn't count: "move forward" in a rejection isn't "Forward Deployed Engineer".
    words = ->(s) { (key(s).split - %w[forward role position team opportunity application time]).reject { _1.size < 3 }.to_set }
    scored = list.map { |a| [a, (words[a[:title]] & words["#{email[:subject]} #{email[:text].to_s[0, 3000]}"]).size] }.sort_by { -_2 }
    if scored[0][1] > 0 && scored[0][1] > scored[1][1]
      { app: scored[0][0], confidence: :role }
    else
      { app: nil, candidates: list }
    end
  end
end
