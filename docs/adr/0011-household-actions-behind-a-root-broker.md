# ADR-0011: Household actions go through a root broker with fixed limits

**Status:** Accepted (2026-12-17). Extends [ADR-0010](0010-read-only-google-credential-on-workers.md);
uses the root boundary from #177.

## Context

A daily household brief ran as a hosted routine. Each morning it read the
maintainer's mail, calendars and texts, emailed one brief to the household, and
added new practice and game times to the maintainer's calendar. On 2026-12-16 the
routine had to be recreated, and a routine created outside the hosted app's own
interface was refused at run time. The maintainer decided to run it on the fleet
instead, as the professional-endeavors routines already do (ADR-0009, ADR-0010).

The fleet can read Google (ADR-0010) but has no way to write. The brief needs two
writes: one email a day to a fixed set of household addresses, and new calendar
events. ADR-0010 accepted a credential that every job can read only because it
can do nothing but disclose. A credential that can send mail or change a
calendar, readable by every job, would let any job, including one steered by a
planted instruction in a mail it reads, send mail as the maintainer to anyone.

On 2026-12-17 the maintainer approved this plan: the agent decides what should
happen, and a fixed script with its own credential does it, within limits the
agent cannot change.

## Decision

**A second root broker, `bin/household-act`, holds a write token that only root
can read. It does two things, each bounded in code: send today's brief to the
configured recipients, and add an event to one calendar under allowed titles.**

- The token is minted once on a desktop with `google-auth --household`, which
  requests exactly `gmail.send` and `calendar.events` and refuses to save a token
  carrying any other scope. It lives in `/etc/claude-runner/household.env`,
  `root:root 0600`, with the settings below. `cr-harden` holds that mode.
- The agent user reaches the broker the way it reaches `gh-token` (#177): the
  sudoers rule `cr-harden` holds now names both commands, and nothing else.
  Input goes on stdin, never as a path, so root never opens a file the caller
  names. As root the broker ignores every seam and fixes `PATH` and `HOME`.
- **`send-brief`** takes the brief's HTML and text and nothing else. The
  recipients come from `BRIEF_TO` in the root file. The subject is
  `<BRIEF_SUBJECT> — <Weekday, Month D>` for today in `BRIEF_TZ`. A second
  brief on the same day is refused, checked against the account's own Sent mail
  through the ADR-0010 read token, so a rerun on any worker sees an earlier
  send. If that check cannot run, nothing is sent. The HTML is parsed, with
  entities decoded, and may hold no script, style, form, frame, image, media,
  SVG, link or meta tag, no fetching attribute or event handler, no inline
  style that can name a resource (`url()`, `image-set`, a CSS escape), no
  `@import` and no comment. Opening the brief fetches nothing: a planted
  instruction cannot hide mail contents in an image address.
- **`add-event`** writes only to `CAL_ID`. The title must start with one of the
  prefixes in `CAL_TITLES`. The event has no guests and sends no notifications.
  It must start between now and 120 days out and last at most four hours. An
  event with the same title and start already on the calendar is refused, and
  so is an event past `CAL_MAX_PER_DAY` added in one day. Each event the broker
  adds carries a private property naming it and the day, which is how both
  checks find it. The broker never changes or deletes an event.
- The broker's only writes are `messages/send` and `events` insert. Every other
  call is a GET or the token refresh, and it refuses any other URL.
- The settings, not this repository, name the recipients, the calendar and the
  titles. This repository is public, and nothing in it names the household.

## Alternatives

- **The write token readable by every job, as ADR-0010's read token is.**
  Rejected: send and calendar write are not limited to disclosure, and these jobs
  read mail from outside senders.
- **A post-step in `run-job` that acts on intent files after the agent exits.**
  Lateral. It keeps the agent from calling the broker mid-run, but the agent can
  still write any intent file, so the limits in the broker are the real boundary
  either way. A broker the job calls is simpler and needs no change to `run-job`.
- **A broker service on the LAN.** Lateral, as in ADR-0010: a new service to run,
  and any job could still ask it for the same actions.
- **Keep the routine hosted.** Rejected by the maintainer on 2026-12-16.

## Consequences

- Any job on any worker can still ask the broker for today's brief or a calendar
  event. What a planted instruction can do is bounded: the brief goes only to the
  configured household addresses, once a day; an event lands only on one calendar,
  under an allowed title, without guests, a few a day at most. It can still put
  misleading text in that one brief or those events, and a link in the brief
  could carry data out if someone in the household clicks it. Because the
  once-a-day limit counts any brief sent that day, a job that sends first also
  blocks the real brief until the next morning; the household then sees that
  day's brief is wrong or missing, and the fix is to find the job that sent it.
- The once-a-day, duplicate-event and daily-cap checks read before they write,
  with no lock. Two calls racing within the same seconds could both pass. For
  the brief, the scheduler queues each run once (`mkdir` claim), so that takes a
  second copy of a run already sending, such as a requeue of a run that died
  mid-send; the next rerun sees the earlier send in Sent mail and stops. For
  events, two jobs on different workers could each add one past the cap or the
  same one twice: at worst an extra event on the one calendar, under an allowed
  title.
- As the agent user, `household-act` always goes through sudo. It never reads the
  token itself, even if the file's mode drifts before `cr-harden` repairs it.
- Revoking is one click at myaccount.google.com/permissions, or deleting the line
  from the root file. Removing `CAL_TITLES` alone stops all calendar writes.
- A rebuilt worker needs `household.env` like its other secrets (the rebuild
  runbook carries it). Until it is installed, `household-act` fails with exit 3
  and the brief is not sent.
- kalmia's runner image writes the old one-command sudoers rule. `cr-harden`
  replaces it within a minute of first boot, and kalmia's image check expects the
  old grant until it is updated to match.
