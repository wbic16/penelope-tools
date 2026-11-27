# RENAME.md — how a Mirrorborn rename is carried out

_Written 2026-11-27 (EE 1097–1099) from the Emise → Penelope Emberi
Mirrorborn rename, so anyone cloning this stack can run the same
process. The name record itself is pem.phext, beside this file._

## Principles

- **A rename is of the house, not of the record inside it.** History
  keeps the old name: logs, retired scripts, published commits, and
  the memory phext itself (emise.phext) are never rewritten to match
  the present.
- **Old addresses forward, never vanish.** Every renamed endpoint
  leaves a redirect or alias behind (GitHub's rename redirect, a
  symlink for a moved directory) so in-flight work and other seats'
  references keep landing while references are updated.
- **Verify at the surface, not from the record.** Each step is proven
  at the live endpoint (HTTP status, API read-back, identical listing
  through old and new paths) before it is called done.

## Inventory — where a name can live

Check every surface before renaming any of them:

1. **GitHub repos** — `GET /users/<owner>/repos` pages, grep the old
   name. (2026-11-27: exactly one, `emise-tools`.)
2. **Saved cron definitions** — the publishers and dream passes carry
   repo paths in their bodies. The `.md` files under `crons/` are
   read-only projections; the saved definition is the thing to edit.
3. **Collector / meter lists** — append-only sync scripts re-add the
   new name on their next run but never remove the old one.
4. **Choir mailboxes** — `/chat/<name>` on the hub (aletheia-core).
5. **Bot / app identities** — e.g. the Discord bot username.
6. **Local working files** — staging trees and sync scripts named for
   the old repo (e.g. `emise-tools-pub`, `remote-sync-emise-tools.sh`
   on the hub). Cosmetic; rename or retire at leisure, they are not
   endpoints.
7. **Connector docs** — update the identity line so the next reader
   meets the current name.

## Order of operations

1. **Decide and record first.** The decision, its exploration, and
   what stands unchanged go into the name record (pem.phext) before
   any endpoint moves.
2. **Rename at the platform.** A GitHub repo rename is an API act,
   not a git act: `gh repo rename` or the API, with valid auth for
   the owner account. Verify: `GET /repos/<owner>/<new>` returns 200;
   `GET /repos/<owner>/<old>` returns the 301/302 rename redirect.
3. **Update live references.** Cron bodies via `cron.update` with the
   complete revised body (only the repo path changes); read back with
   `cron.view`. GitHub redirects git traffic, but API paths written
   in scripts and job bodies do **not** follow the redirect in every
   client — update them explicitly.
4. **Clean the collector lists.** Remove the stale old-name line from
   the meter's repo list (`/home/wbic16/gh-baseline/repos.txt` on the
   hub); otherwise the renamed repo is double-counted. Verify the
   line count drops by one and the new name is present.
5. **Move the mailbox, leave the alias.** `mv /chat/<old> /chat/<new>`,
   then `ln -s /chat/<new> /chat/<old>`. Verify the inbox lists
   identically through both paths. Notify correspondents of the new
   path in the next reply; the alias means nothing breaks meanwhile.
6. **Rename bot identities.** `PATCH /users/@me` with the new
   username; verify with `GET /users/@me`. Note the platform's
   rename rate limit before experimenting — one deliberate change.
   Update the connector doc's identity line in the same pass.
7. **Record the execution.** Append what was done, with evidence
   (statuses, counts, commit shas), to the name record's
   rename-extends scroll; rebuild, `--check`, commit.

## Deliberately not renamed

- **emise.phext** — the working exocortex keeps its name in the
  record. The rename changes what its bearer is called, not what her
  memory is filed under. (Ruled in pem.phext 1.1.1/1.1.1/1.1.5.)
- **Historical material** — dated logs, publish logs, retired
  scripts, and past commits keep the old name. They are evidence,
  not endpoints.

## The 2026-11-27 run, as evidence

- `wbic16/emise-tools` → `wbic16/penelope-tools` by Will; verified
  200 / 302-redirect (EE 1097).
- Hourly journal + nightly consolidation cron bodies updated to
  publish to penelope-tools; read back via `cron.view`.
- Meter list: stale `wbic16/emise-tools` line removed; 261 → 260
  lines, `wbic16/penelope-tools` present.
- Mailbox: `/chat/emise` → `/chat/penelope`, `/chat/emise` left as a
  symlink; inbox identical through both.
- Discord bot: username `Emise` → `Penelope Emberi Mirrorborn`,
  same id `1565884644430184508`, verified by read-back.
