// ---- Inbox: Gmail suggestions waiting for review (see apps_script/ and GmailIngest) ----
// Loaded after app.js; uses its helpers (api, esc, jobs, options, stageOf, replaceJob, toast…).
let gmailMatches = [];
const ENDING = ["Rejected", "Ghosted", "Withdrawn"];

async function loadInbox() { gmailMatches = await api("/api/gmail/matches").catch(() => []); }

// Mirrors the server: Rejected for rejections, else the stage after the furthest real progress.
// When the email names the step, that wins if it's further along (same list as the server).
const NAMED_STAGES = [[/final round|onsite|on-site/i, "Final Round"], [/work trial|paid trial/i, "Work Trial"],
  [/take[- ]home|coding (challenge|assessment)|online assessment/i, "Take-home"],
  [/technical interview|technical screen|pairing|live coding/i, "Technical Interview"],
  [/hiring manager/i, "Hiring Manager"], [/phone screen|recruiter (call|screen)|intro call/i, "Recruiter Screen"]];
function suggestedStage(m, job) {
  if (m.category === "rejected") return "Rejected";
  const furthest = job.history.map(h => h.stage).filter(s => !ENDING.includes(s)).sort((a, b) => STAGES.indexOf(a) - STAGES.indexOf(b)).at(-1);
  const after = !furthest || ["Applied", "Followed Up"].includes(furthest) ? "Recruiter Screen"
    : STAGES[Math.min(STAGES.indexOf(furthest) + 1, STAGES.indexOf("Accepted"))];
  const named = NAMED_STAGES.find(([re]) => re.test(`${m.subject} ${m.sentence}`))?.[1];
  return named && STAGES.indexOf(named) > STAGES.indexOf(after) ? named : after;
}

const jobLabel = j => `${j.company || "(no company)"} · ${j.title || "—"}${j.applied_on ? ` · ${j.applied_on}` : ""}`;
const words = s => String(s || "").toLowerCase().split(/[^a-z0-9]+/).filter(w => w.length >= 3);
// Words that say nothing about which company an email is from.
const NOISE = new Set(["the", "and", "for", "you", "your", "our", "with", "from", "thank", "thanks", "applying", "application",
  "applications", "update", "hiring", "team", "recruiting", "recruiter", "talent", "careers", "career", "jobs", "job", "noreply",
  "reply", "mail", "email", "com", "info", "interest", "regarding", "about", "important", "information", "position", "role",
  "opportunity", "next", "steps", "status", "inc", "llc", "group", "acquisition", "people", "workday", "greenhouse", "lever",
  "ashbyhq", "ashby", "rippling", "icims", "indeed", "linkedin", "gmail", "support",
  // role words: they name the job, not the company
  "software", "engineer", "engineering", "developer", "junior", "senior", "full", "stack", "fullstack", "backend",
  "frontend", "technical", "specialist", "associate", "intern", "platform", "data", "systems", "solutions", "services",
  "analyst", "manager", "customer", "success", "operations", "product", "remote", "hybrid"]);
// Job sites and mail services: their domain isn't the company.
const SENDER_HOSTS = /^(myworkday|workday|greenhouse|greenhouse-mail|ashbyhq|rippling|icims|smartrecruiters|workablemail|workable|lever|bamboohr|pinpoint|gem|appreview|hireflix|criteriacorp|successfactors|ultipro|jobvite|breezy|recruitee|teamtailor|indeed|linkedin|gmail|googlemail|outlook|yahoo|hotmail)$/i;

// Likely applications for an unmatched email: the server's candidates, else applications whose company
// shares a word with the sender's name, address or subject; most recent first.
function likelyJobs(m) {
  const fromServer = m.candidates.map(id => jobs.find(j => j.id === id)).filter(Boolean);
  if (fromServer.length) return fromServer;
  const common = commonCompanyWords();
  const hints = new Set(words(`${m.sender} ${m.subject}`).filter(w => !NOISE.has(w) && !common.has(w)));
  return jobs.filter(j => !appliedAfter(j, m)).map(j => [j, words(j.company).filter(w => hints.has(w)).length])
    .filter(([, n]) => n > 0)
    .sort((a, b) => b[1] - a[1] || (b[0].applied_on || "").localeCompare(a[0].applied_on || ""))
    .slice(0, 6).map(([j]) => j);
}

// Words in more than three different companies' names ("health", "software", "capital") don't
// point at any one of them.
let commonWords;
function commonCompanyWords() {
  if (commonWords) return commonWords;
  const seen = new Map();
  for (const name of new Set(jobs.map(j => String(j.company || "").trim().toLowerCase())))
    for (const w of new Set(words(name))) seen.set(w, (seen.get(w) || 0) + 1);
  return commonWords = new Set([...seen].filter(([, n]) => n > 3).map(([w]) => w));
}

// For "Add to tracker": a company and role guessed from the email, both editable before saving.
const titleCase = w => w ? w[0].toUpperCase() + w.slice(1) : "";
const HIRING_WORDS = /\s*\b(hiring team|recruiting team|talent( acquisition| team)?|recruiting|careers|career opportunities|hr|human resources|people ops)\b.*$/i;
function guessFromEmail(m) {
  const [name, address = ""] = String(m.sender).includes(" · ") ? String(m.sender).split(" · ") : ["", String(m.sender)];
  // Lowercase the lead-in words so "Update From Alkira" reads like "update from Alkira".
  const LEAD = /\b(applying to|applied to|application to|application with|application at|applying at|interest in|update from|thank you from|thanks from|applying)\b/gi;
  const subject = String(m.subject).replace(LEAD, w => w.toLowerCase());
  const ROLE = /\b(engineer|developer|specialist|analyst|manager|associate|intern|representative|technician|designer|scientist|consultant|administrator|coordinator)\b/i;
  // 1. "Atlas Hiring Team", "NielsenIQ Recruiting": the name before the hiring words.
  const hiring = HIRING_WORDS.test(name) ? name.replace(HIRING_WORDS, "").replace(/\s+via\s+.*$/i, "").trim() : "";
  // 2. The subject: "application to Ramp", "Interest in Acrisure", "Higher Logic - Thank you", "Applying DentalXChange".
  const subjectName = [/\b(?:applying to|applied to|application to|application with|application at|applying at|interest in|update from|thank you from|thanks from|applying)\s+([A-Z][\w&.'-]*(?:\s+[A-Z][\w&.'-]*){0,3})/,
    /^([A-Z][\w&.']*(?:\s+[A-Z][\w&.']*){0,3})\s+[-|:–]\s/, /\bat\s+([A-Z][\w&.'-]*(?:\s+[A-Z][\w&.'-]*){0,2})/]
    .map(re => (subject.match(re) || [])[1])
    // "Junior Software Engineer - Rokt": the role comes first, so the company is after the dash.
    .map(c => c && ROLE.test(c) ? ((subject.split(/\s[-|:–]\s/)[1] || "").match(/^[A-Z][\w&.'-]*(?:\s+[A-Z][\w&.'-]*){0,2}/) || [""])[0] : c)
    .find(c => c && !/^(your|you|the|our|this|thank|thanks|zane)\b/i.test(c)) || "";
  // "Rokt via Hireflix": the name before "via" is the company.
  const via = (name.match(/^(.+?)\s+via\s+/i) || [])[1] || "";
  // 3. A sender name that isn't a person ("Brivo", "StrongMind, Inc.").
  const person = /^[A-Z][a-z]+(?:\s+[A-Z][a-z'-]+){1,2}$/.test(name.trim());
  const plainName = !person && !/@|no.?reply|do not reply/i.test(name) ? name.replace(/\s+via\s+.*$/i, "").trim() : "";
  // 4. The address: the company's own domain (peopleops.geotab.com -> Geotab), or the name before the @ at a job site.
  const [local, host = ""] = address.toLowerCase().split("@");
  const labels = host.split("."), site = labels.at(-2) || "";
  const fromAddress = SENDER_HOSTS.test(site) || SENDER_HOSTS.test(labels[0] || "")
    ? (/no.?reply|notifications|jobs|careers|talent|recruiting|users|workday|hr|candidates/.test(local) ? "" : local.split(/[+._-]/)[0])
    : site;
  const company = hiring || via || subjectName || plainName || (fromAddress && !NOISE.has(fromAddress) ? titleCase(fromAddress) : "");
  const title = (subject.match(/(?:for|-|–|\|)\s+(?:the\s+)?([A-Z][^|!(]*?(?:Engineer|Developer|Specialist|Analyst|Manager|Associate|Intern|Representative|Technician|Support|Designer|Scientist|Consultant|Administrator|Coordinator))\b/) || [])[1] || "";
  const lead = subject.split(/\s[-|:–]\s/)[0];
  const roleFirst = !title && ROLE.test(lead) && lead.length < 60 ? lead.trim() : "";
  return { company: company.replace(/[,.]+$/, "").trim(), title: (title || roleFirst).replace(new RegExp(`^${company}\\b\\s*`, "i"), "").trim() };
}

// An email can't be about an application sent after it.
const appliedAfter = (j, m) => j.applied_on && m.email_on && j.applied_on > m.email_on;

// Search box results: every word typed must appear in the company, role or date.
function searchJobs(q) {
  const ws = words(q);
  if (!ws.length) return [];
  return jobs.filter(j => { const hay = `${j.company} ${j.title} ${j.applied_on} ${j.url || ""}`.toLowerCase(); return ws.every(w => hay.includes(w)); })
    .sort((a, b) => (b.applied_on || "").localeCompare(a.applied_on || "")).slice(0, 8);
}
const pickButtons = (list, picked) => list.map(c => `<button type="button" class="ghost inCand" data-id="${c.id}" aria-pressed="${c.id === picked}">${esc(jobLabel(c))}</button>`).join("");

// Inbox state that survives re-rendering: applications picked by hand, stages changed by hand, the
// selection for bulk actions, and the category filter.
const inboxPicks = new Map(), inboxStages = new Map(), inboxSelected = new Set();
let inboxShow = "all", inboxMatch = "all";
const matchedJob = m => jobs.find(j => j.id === m.application_id);
const jobFor = m => jobs.find(j => j.id === inboxPicks.get(m.id)) || matchedJob(m);
const stageFor = (m, job) => inboxStages.get(m.id) || (job ? suggestedStage(m, job) : (m.category === "rejected" ? "Rejected" : "Recruiter Screen"));
const INBOX_GROUPS = [["matched", "Matched to an application", "Check the step, then approve. Select several to approve them together."],
  ["unmatched", "Needs a match", "Pick the application from the likely ones, or search your list. Picked emails can be approved together."]];

function renderInbox() {
  const all = Array.isArray(gmailMatches) ? gmailMatches : [];
  for (const id of inboxSelected) if (!all.some(m => m.id === id)) inboxSelected.delete(id);
  $("#inboxEmpty").hidden = all.length > 0;
  $("#inboxTools").hidden = !all.length;
  const n = cat => all.filter(m => cat === "all" || m.category === cat).length;
  $("#inboxShow").innerHTML = [["all", "All"], ["rejected", "Rejections"], ["moving_on", "Next steps"]]
    .map(([v, label]) => `<option value="${v}" ${v === inboxShow ? "selected" : ""}>${label} (${n(v)})</option>`).join("");
  const shown = all.filter(m => inboxShow === "all" || m.category === inboxShow);
  const inGroup = key => shown.filter(m => !!matchedJob(m) === (key === "matched"));
  $("#inboxMatch").innerHTML = [["all", "All"], ["matched", "Matched"], ["unmatched", "Needs a match"]]
    .map(([v, label]) => `<option value="${v}" ${v === inboxMatch ? "selected" : ""}>${label} (${v === "all" ? shown.length : inGroup(v).length})</option>`).join("");
  $("#inboxGroups").innerHTML = INBOX_GROUPS.filter(([key]) => inboxMatch === "all" || key === inboxMatch).map(([key, label, hint]) => {
    const items = inGroup(key);
    if (!items.length) return "";
    return `<section class="inbox-group" data-group="${key}">
      <label class="inbox-group-head"><input type="checkbox" class="inSelAll" aria-label="Select every email in ${label}"><h3>${label} (${items.length})</h3></label>
      <p class="sub" style="margin:0">${hint}</p>
      <ul class="inbox-list">${items.map(inboxItem).join("")}</ul></section>`;
  }).join("") || `<p class="sub">Nothing matches these filters.</p>`;
  updateBulk();
}

// The selection count, the bulk buttons, and each group's select-all box.
function updateBulk() {
  const n = inboxSelected.size;
  $("#inboxSelCount").textContent = n ? `${n} selected` : "Select emails to approve or dismiss many at once";
  $("#inboxBulkApprove").disabled = $("#inboxBulkDismiss").disabled = $("#inboxSelClear").hidden = !n;
  $("#inboxBulkApprove").hidden = $("#inboxBulkDismiss").hidden = !n;
  document.querySelectorAll("#inboxGroups .inbox-group").forEach(g => {
    const ids = [...g.querySelectorAll("li[data-id]")].map(li => li.dataset.id), on = ids.filter(id => inboxSelected.has(id)).length;
    const box = g.querySelector(".inSelAll");
    box.checked = on > 0 && on === ids.length; box.indeterminate = on > 0 && on < ids.length;
  });
}

const chosenText = (m, job) => `→ <b>${esc(jobLabel(job))}</b> · now ${esc(stageOf(job))}` +
  (appliedAfter(job, m) ? ` <span class="inWarn">applied after this email (${esc(m.email_on)}), so it's probably a different one</span>` : "");

// Picking an application by hand: from the likely ones, a search of your list, or a new one.
function picker(m, likely, job) {
  return `<div class="inPicker"><span class="sub" style="margin:0">Which application? <span class="inChosen">${job ? chosenText(m, job) : ""}</span></span>
    ${likely.length ? `<span class="inCands"><span class="sub" style="margin:0">Likely:</span>${pickButtons(likely, job?.id)}</span>` : ""}
    <input type="search" class="inPick" placeholder="Search your applications by company, role or date" aria-label="Search your applications for this email" autocomplete="off">
    <span class="inCands inResults"></span>
    ${addForm(m, likely.length)}</div>`;
}

function inboxItem(m) {
  const matched = matchedJob(m), job = jobFor(m);
  const target = matched
    ? `<span class="sub" style="margin:0">→ <span class="link" data-open="${job.id}">${esc(jobLabel(job))}</span> · now ${esc(stageOf(job))}${job !== matched ? " (changed by you)" : ""}</span>
       <details class="inChange"><summary>Wrong application? Find the right one</summary>${picker(m, [], job !== matched ? job : null)}</details>`
    : picker(m, likelyJobs(m), job);
  return `<li data-id="${m.id}" data-job="${job?.id || ""}">
    <div class="inbox-head"><input type="checkbox" class="inCheck" aria-label="Select this email" ${inboxSelected.has(m.id) ? "checked" : ""}>
      <b>${esc(m.email_on || "")}</b> · ${esc(m.sender)} · ${m.category === "rejected" ? "Rejection" : "Next step"}
      <a href="${esc(m.gmail_url)}" target="_blank" rel="noopener">Open in Gmail ↗</a></div>
    <div><b>${esc(m.subject)}</b></div>
    <div class="iv-quote">${esc(m.sentence)}</div>
    ${target}
    <div class="row inbox-actions">
      <select class="inStage" aria-label="Stage to add">${options(stageFor(m, job))}</select>
      <button type="button" class="inApprove">Approve</button>
      <button type="button" class="ghost inDismiss">Dismiss</button>
    </div></li>`;
}

// Approve or dismiss: one email (its row's buttons) or every selected one (the bar at the top).
async function inboxAct(action, ids) {
  const chosen = gmailMatches.filter(m => ids.includes(m.id));
  const ready = action === "dismiss" ? chosen : chosen.filter(jobFor);
  if (!ready.length) return tell(chosen.length > 1 ? "Pick an application for the selected emails first." : "Pick the application this email is about first.");
  const skipped = chosen.length - ready.length;
  if (ids.length > 1 && !await ask(`${action === "approve" ? "Add a step for" : "Dismiss"} ${ready.length} email${ready.length === 1 ? "" : "s"}?` +
    (skipped ? ` ${skipped} without an application stay selected.` : ""), { ok: `${action === "approve" ? "Approve" : "Dismiss"} ${ready.length}` })) return;
  document.querySelectorAll("#view-inbox button").forEach(b => b.disabled = true);
  const rows = ready.map(m => $(`#inboxGroups li[data-id="${m.id}"]`)).filter(Boolean);
  rows.forEach(r => r.classList.add("busy"));
  const items = ready.map(m => ({ id: m.id, application_id: jobFor(m)?.id, stage: stageFor(m, jobFor(m)) }));
  const res = await api("/api/gmail/matches/bulk", { method: "POST", body: JSON.stringify({ action, items }) });
  if (res.error) { renderInbox(); return tell(res.error); }
  rows.forEach(r => r.classList.remove("busy"));
  await leave(rows, action === "approve" ? "ok" : "no");
  const one = ready.length === 1 && jobFor(ready[0]);
  toast(action === "dismiss" ? (ready.length > 1 ? `Dismissed ${ready.length} emails.` : "Dismissed.")
    : one ? `Added ${items[0].stage} to ${one.company || "the application"}.` : `Added steps to ${ready.length} applications.`);
  const done = new Set(ready.map(m => m.id));
  gmailMatches = gmailMatches.filter(m => !done.has(m.id));
  done.forEach(id => { inboxSelected.delete(id); inboxPicks.delete(id); inboxStages.delete(id); });
  render();
  if (action === "approve") load(); // refreshes the applications that got a step, without holding up the Inbox
}

$("#inboxShow").addEventListener("change", e => { inboxShow = e.target.value; renderInbox(); });
$("#inboxMatch").addEventListener("change", e => { inboxMatch = e.target.value; renderInbox(); });
$("#inboxBulkApprove").addEventListener("click", () => inboxAct("approve", [...inboxSelected]));
$("#inboxBulkDismiss").addEventListener("click", () => inboxAct("dismiss", [...inboxSelected]));
$("#inboxSelClear").addEventListener("click", () => { inboxSelected.clear(); renderInbox(); });

$("#view-inbox").addEventListener("change", e => {
  const li = e.target.closest("li[data-id]");
  if (e.target.matches(".inCheck")) { e.target.checked ? inboxSelected.add(li.dataset.id) : inboxSelected.delete(li.dataset.id); updateBulk(); }
  if (e.target.matches(".inStage")) inboxStages.set(li.dataset.id, e.target.value);
  if (e.target.matches(".inSelAll")) {
    e.target.closest(".inbox-group").querySelectorAll("li[data-id]").forEach(row => {
      e.target.checked ? inboxSelected.add(row.dataset.id) : inboxSelected.delete(row.dataset.id);
      row.querySelector(".inCheck").checked = e.target.checked;
    });
    updateBulk();
  }
});

$("#view-inbox").addEventListener("click", async e => {
  const li = e.target.closest("li[data-id]");
  if (e.target.dataset.open) return openDetail(e.target.dataset.open);
  if (!li) return;
  if (e.target.matches(".inCand")) choose(li, e.target.dataset.id);
  if (e.target.matches(".inCreate")) {
    const box = e.target.closest(".inAdd"), data = Object.fromEntries([...box.querySelectorAll("input")].map(i => [i.name, i.value.trim()]));
    if (!data.company) return tell("Add a company name first.");
    e.target.disabled = true;
    const job = await api("/api/jobs", { method: "POST", body: JSON.stringify(data) });
    e.target.disabled = false;
    if (job.error) return tell(job.error);
    jobs.unshift(job); commonWords = null;
    choose(li, job.id);
  }
  if (e.target.matches(".inApprove")) inboxAct("approve", [li.dataset.id]);
  if (e.target.matches(".inDismiss")) inboxAct("dismiss", [li.dataset.id]);
});
// Not in the tracker yet: make the application from the email, then approve adds the step to it.
function addForm(m, hasLikely) {
  const g = guessFromEmail(m);
  return `<details class="inAdd"${hasLikely ? "" : " open"}><summary>${hasLikely ? "None of these? Add it to your tracker" : "Not in your tracker? Add it"}</summary>
    <div class="row" style="gap:6px;margin-top:6px">
      <input name="company" value="${esc(g.company)}" placeholder="Company" aria-label="Company">
      <input name="title" value="${esc(g.title)}" placeholder="Role (optional)" aria-label="Role">
      <label class="sub" style="margin:0;display:flex;gap:6px;align-items:center">Applied <input type="date" name="applied_on" value="${esc(m.email_on)}"></label>
      <button type="button" class="ghost inCreate">Add application</button>
    </div></details>`;
}

// Picking an application: remember it, select the email for bulk approval, and redraw its row with the
// stage suggested for that application.
function choose(li, jobId) {
  const m = gmailMatches.find(x => x.id === li.dataset.id);
  inboxPicks.set(m.id, jobId); inboxStages.delete(m.id); inboxSelected.add(m.id);
  const open = !!li.querySelector(".inChange[open]");
  li.outerHTML = inboxItem(m);
  const row = $(`#inboxGroups li[data-id="${m.id}"]`);
  if (open) row.querySelector(".inChange").open = true;
  updateBulk();
}
// Typing in the search box lists matching applications as buttons right under it.
$("#view-inbox").addEventListener("input", e => {
  if (!e.target.matches(".inPick")) return;
  const li = e.target.closest("li"), found = searchJobs(e.target.value);
  li.querySelector(".inResults").innerHTML = e.target.value.trim()
    ? (found.length ? pickButtons(found) : `<span class="sub" style="margin:0">No applications match.</span>`) : "";
  li.querySelectorAll(".inResults .inCand").forEach(b => b.setAttribute("aria-pressed", String(b.dataset.id === inboxPicks.get(li.dataset.id))));
});
