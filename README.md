# All-in-One-Job-App
A job application meant to streamline the process of applying for roles. I found the whole setup frustrating after a while in term of how I was approaching it. I wanted to just be able to place a link and have all my needed info filled out with a lot of metrics and data to see where I am successful and not. 

## Stack

Ruby, [Roda](https://roda.jeremyevans.net) (web routing), [Sequel](https://sequel.jeremyevans.net) (database), [Rodauth](https://rodauth.jeremyevans.net) (accounts) and PostgreSQL.

## Running it locally

Needs Ruby 3.4 and PostgreSQL running locally.

```sh
bundle install
bundle exec rake setup    # one time: database users, dev + test databases, .env files with random secrets
bundle exec puma -b tcp://127.0.0.1:4570 config.ru
```

Open http://localhost:4570 and create an account. In development, emails such as the verification link print to the terminal running the server.

Run the tests with `bundle exec rake`, and check the gems for known security problems with `bundle exec rake audit`.

### Importing data from the old local app

New accounts start empty. To copy the old app's `jobs.json` and `referrals.json` into one account, sign up and verify first, then run:

```sh
bundle exec rake import EMAIL=you@example.com FROM=~/Desktop/Zanes/job-tracker
```

The import only reads the old files. Running it again syncs the account: edited entries update and new ones get added. Anything deleted in the old app has to be deleted here too. If any count doesn't match, nothing is saved.

## Hosting

It runs on [Render](https://render.com)'s free web plan with a free [Neon](https://neon.com) Postgres database. `render.yaml` describes the service.

1. In Neon, create a project and copy its connection string (the owner's).
2. Locally, run `bundle exec rake setup_production ADMIN_DATABASE_URL='<that string>'`. It creates the database users, runs the migrations, and writes every setting the app needs to a git-ignored `.env.production`. Back up `COLUMN_KEY`: without it the data can't be read.
3. In Render, create a Blueprint from this repo and paste in the values `render.yaml` asks for.

Schema changes in `migrate/` apply themselves: the service runs `rake migrate:app` each time it starts. Changes to the password table (`migrate_password/`) still need `RACK_ENV=production bundle exec rake migrate` from your machine. Sign-ups stay closed unless `SIGNUPS_OPEN=true` is set.

### Backups

`.github/workflows/backup.yml` dumps the database every night, encrypts it with a passphrase, and keeps it as a workflow artifact for 14 days. Add two repo secrets: `DATABASE_URL` (from `.env.production`) and `BACKUP_PASSPHRASE` (keep a copy next to `COLUMN_KEY`; both are needed to read a backup). Password hashes aren't backed up.

To undo bad changes in the live database, download an artifact and replace the tracker's tables with the backup's (accounts and logins stay as they are). `pg_restore` must be version 18 or newer: `brew install libpq`.

```sh
gpg -d -o db.dump backup-YYYY-MM-DD.dump.gpg
URL='<DATABASE_URL from .env.production>'
T="resumes resume_files applications application_events companies email_matches gmail_tokens prep_notes referrals"  # parents first
psql "$URL" -c "truncate ${T// /,}"
for t in $T; do pg_restore --data-only --no-owner --no-privileges -t $t -d "$URL" db.dump; done
rm db.dump
```

GitHub pauses scheduled workflows after 60 days with no repo activity; re-enable it from the Actions tab.

## Privacy and security

- **Your data is encrypted.** Everything you type is encrypted before it's stored, so it can't be read straight out of the database. That covers companies, roles, links, notes and referral contacts.
- **Only you see your data.** Every account is separate, and the tests check that no account can read or change another's.
- **Deleting your account deletes your data.** All of it, right away.
- **Found a security problem?** Please report it privately, as [SECURITY.md](SECURITY.md) explains, not in a public issue.
