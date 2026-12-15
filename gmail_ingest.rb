require "date"
require "set"
require "cgi"
require_relative "models"
require_relative "gmail_scan"

# Takes the job emails a user's Gmail script posts (see apps_script/), sorts and matches them, and
# saves a suggestion for each rejection or interview invite. Other emails about a known role (receipts,
# replies, the rest of a thread) are filed under that role as context. Bodies are only read here, in memory.
module GmailIngest
  MAX_EMAILS = 100      # per request; the script sends batches
  MAX_TEXT = 20_000     # characters of body read per email

  # emails: [{ "id", "from", "subject", "date", "body" }]. Returns counts for the script's log.
  # What GmailScan.match picks from: an account's applications, minus ones only saved for later.
  def self.apps(account_id)
    Application.where(account_id: account_id, deleted_at: nil).eager(:events).all
               .reject { _1.history.last&.stage == "Saved" }
               .map { { id: _1.id, company: _1.company, title: _1.title, url: _1.url, applied_on: _1.applied_on } }
  end

  def self.run(account_id, emails, mailbox: nil)
    raise ArgumentError, "send at most #{MAX_EMAILS} emails at a time" if emails.size > MAX_EMAILS
    apps = self.apps(account_id)
    mine = EmailMatch.where(account_id: account_id)
    counts = Hash.new(0)
    emails.each do |raw|
      id = raw["id"].to_s
      next counts[:skipped] += 1 if id.empty? || mine.with_encrypted_value(:msg_key, id).any?
      thread = raw["thread"].to_s
      email = parse(raw)
      result = GmailScan.classify(email)
      match = GmailScan.match(email, apps)
      # A reply follows its thread to the role an earlier email in it was matched to.
      app_id = match[:app]&.dig(:id) ||
               (mine.with_encrypted_value(:thread_key, thread).exclude(application_id: nil).get(:application_id) unless thread.empty?)
      # Two roles at one company and nothing in the email to pick between them: if this sender wrote
      # about only one of them before, it's that one.
      cands = Array(match[:candidates]).map { _1[:id] }
      if !app_id && cands.size > 1 && !email[:from_address].to_s.empty?
        before = mine.where(application_id: cands).all.select { _1.sender.to_s.split(" · ").last.to_s.casecmp?(email[:from_address]) }
        app_id = before.first.application_id if before.map(&:application_id).uniq.size == 1
      end
      decision = %i[rejected moving_on].include?(result&.dig(:category))
      next counts[result ? :confirmation : :not_job] += 1 unless decision || app_id
      EmailMatch.create(account_id: account_id, msg_key: id, thread_key: thread.empty? ? nil : thread, email_on: email[:date],
                        sender: [email[:from_name], email[:from_address]].reject(&:empty?).join(" · "), subject: email[:subject],
                        application_id: app_id, candidates: app_id ? "" : Array(match[:candidates]).map { _1[:id] }.join(","),
                        **(decision ? { category: result[:category].to_s, sentence: result[:sentence] }
                                    : { category: "context", status: "filed", sentence: email[:text].gsub(/\s+/, " ").strip[0, 240] }))
      counts[!decision ? :filed : app_id ? :matched : :needs_a_match] += 1
    end
    token = GmailToken[account_id]
    token.set(last_used_at: Time.now)
    token.set(mailbox: mailbox.to_s[0, 320]) if mailbox.to_s.include?("@")
    token.save
    counts
  end

  # Where the quoted earlier messages of a reply start: Gmail/Apple "On … wrote:", Outlook headers,
  # "> " lines, HTML quote blocks. Without cutting them, every reply repeats the first email's phrases.
  QUOTE = /^[ \t]*On\s[^\n]{0,300}(\n[^\n]{0,300})?\swrote:[ \t]*$|^[ \t]*-{2,}\s*Original Message|^[ \t]*From:[^\n]*\n[ \t]*(Sent|Date):|^[ \t]*>|<blockquote|<div[^>]+gmail_quote/i
  def self.unquote(text) = text[0, text.index(QUOTE) || text.size]

  # Some senders put HTML in the "plain text" part; drop the tags so the saved sentence is readable.
  def self.plain(text)
    return text unless text.match?(/<(!doctype|html|body|div|table|p|br)\b/i)
    CGI.unescapeHTML(text.gsub(%r{<(style|script|head)[^>]*>.*?</\1>}mi, " ").gsub(/<[^>]+>/, " ")).gsub(/\s+/, " ").strip
  end

  # "Acme Recruiting <jobs@acme.com>" -> name and address
  def self.parse(raw)
    from = raw["from"].to_s
    address = from[/<([^>]+)>/, 1] || from[/\S+@\S+/].to_s
    { from_name: from.sub(/<[^>]*>/, "").delete('"').strip.then { _1 == address ? "" : _1 },
      from_address: address.strip, subject: raw["subject"].to_s[0, 500], text: plain(unquote(raw["body"].to_s[0, MAX_TEXT])),
      date: (Date.parse(raw["date"].to_s) rescue nil) }
  end
end
