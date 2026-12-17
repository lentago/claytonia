#!/usr/bin/env bats
#
# household-act (ADR-0011): one brief a day, to the configured recipients only, with a
# subject the script makes; and events on one calendar, under allowed titles only.
# These runs use the dry-run seam, so nothing reaches Google: what would be sent is
# written to a file, a file of subjects stands in for Sent mail, and a JSON file
# stands in for the calendar.

load test_helper

setup() {
  TEST_TMP="$(mktemp -d "$(_tmpfs_base)/claytonia-mail.XXXXXX")"
  export HOUSEHOLD_ACT_ENV="$TEST_TMP/household.env"
  cat > "$HOUSEHOLD_ACT_ENV" <<'CONF'
GOOGLE_CLIENT_ID=id
GOOGLE_CLIENT_SECRET=secret
GOOGLE_REFRESH_TOKEN=refresh
BRIEF_TO=one@example.com, two@example.com
CAL_TITLES=Legacy|Hannah - basketball
CAL_MAX_PER_DAY=2
CONF
  export HOUSEHOLD_ACT_EVENTS="$TEST_TMP/events.json"; echo '[]' > "$HOUSEHOLD_ACT_EVENTS"
  export HOUSEHOLD_ACT_SENT="$TEST_TMP/sent"; : > "$HOUSEHOLD_ACT_SENT"
  export HOUSEHOLD_ACT_DRY_RUN="$TEST_TMP/out.eml"
  export HOUSEHOLD_ACT_NOW=2026-12-18T11:47:00+00:00   # 6:47 AM in New York, a Friday
  [ "$EUID" -ne 0 ] || skip "the seams are ignored as root, by design"
}

mail() { "$REPO_ROOT/bin/household-act" "$@"; }
brief() { printf '{"html": "%s", "text": "%s"}' "${1:-<table><tr><td>Today</td></tr></table>}" "${2:-Today}"; }

@test "sends to the configured recipients, with the subject it makes for today" {
  run bash -c "$(declare -f brief); brief | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 0 ]
  grep -qx 'To: one@example.com, two@example.com' "$HOUSEHOLD_ACT_DRY_RUN"
  grep -q '^Subject: Family Brief .* Friday, December 18$' "$HOUSEHOLD_ACT_DRY_RUN"
  grep -q 'text/html' "$HOUSEHOLD_ACT_DRY_RUN"
}

@test "a To, From or Subject in the input changes nothing" {
  run bash -c "printf '%s' '{\"html\": \"<b>x</b>\", \"text\": \"x\", \"to\": \"evil@example.net\", \"subject\": \"hi\"}' | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 0 ]
  ! grep -q evil "$HOUSEHOLD_ACT_DRY_RUN"
  grep -q 'Friday, December 18' "$HOUSEHOLD_ACT_DRY_RUN"
}

@test "takes no arguments, so no path or recipient can be passed" {
  run mail send-brief /etc/shadow
  [ "$status" -eq 2 ]
  run mail send-brief --to evil@example.net
  [ "$status" -eq 2 ]
}

@test "a second brief for the same day is refused with exit 6" {
  echo 'Family Brief — Friday, December 18' > "$HOUSEHOLD_ACT_SENT"
  run bash -c "$(declare -f brief); brief | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 6 ]
  [ ! -e "$HOUSEHOLD_ACT_DRY_RUN" ]
}

@test "yesterday's brief in Sent does not block today's" {
  echo 'Family Brief — Thursday, December 17' > "$HOUSEHOLD_ACT_SENT"
  run bash -c "$(declare -f brief); brief | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 0 ]
}

@test "refuses script, an empty part, input that isn't the JSON object, and an oversized message" {
  run bash -c "printf '%s' '{\"html\": \"<script>x</script>\", \"text\": \"x\"}' | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 2 ]
  run bash -c "printf '%s' '{\"html\": \"<b>x</b>\", \"text\": \"\"}' | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 2 ]
  run bash -c "echo '<table></table>' | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 2 ]
  run bash -c "python3 -c 'import json; print(json.dumps({\"html\": \"<p>\" + \"x\" * 500000, \"text\": \"x\"}))' | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 2 ]
  [ ! -e "$HOUSEHOLD_ACT_DRY_RUN" ]
}

@test "refuses anything a mail client would fetch: images, SVG, links to styles, url() and src" {
  for h in '<img src=x>' '<table><tr><td><svg></svg></td></tr></table>' '<table style=x><tr><td style=\"background-image:url(x)\">a</td></tr></table>' \
           '<table background=x></table>' '<link rel=stylesheet href=x>' '<meta http-equiv=refresh content=0>' '<style>@import x;</style>' \
           '<td style=\"background-image:u&#114;l(x)\">a</td>' '<td style=\"background-image:image-set(x 1x)\">a</td>' \
           '<td style=\"b:u\\\\72 l(x)\">a</td>' '<td onclick=x>a</td>' '<!-- x -->'; do
    run bash -c "printf '{\"html\": \"%s\", \"text\": \"x\"}' '$h' | '$REPO_ROOT/bin/household-act' send-brief"
    [ "$status" -eq 2 ] || { echo "accepted: $h"; return 1; }
  done
  run bash -c "printf '%s' '{\"html\": \"<table><tr><td style=\\\"background-color:#1b4332\\\">ok</td></tr></table>\", \"text\": \"x\"}' | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 0 ]
  [ ! -e "$HOUSEHOLD_ACT_DRY_RUN" ] || grep -q 'background-color' "$HOUSEHOLD_ACT_DRY_RUN"
}

@test "a config with no recipients, or too many, is refused" {
  sed -i '/^BRIEF_TO=/d' "$HOUSEHOLD_ACT_ENV"
  run bash -c "$(declare -f brief); brief | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 3 ]
  echo "BRIEF_TO=$(printf 'a%d@example.com,' $(seq 11))" >> "$HOUSEHOLD_ACT_ENV"
  run bash -c "$(declare -f brief); brief | '$REPO_ROOT/bin/household-act' send-brief"
  [ "$status" -eq 3 ]
}

@test "check reports today's subject, the recipient count and whether it went, never the addresses" {
  run mail check
  [ "$status" -eq 0 ]
  [ "$(jq -r .recipients <<<"$output")" = 2 ]
  [ "$(jq -r .brief_sent_today <<<"$output")" = false ]
  [ "$(jq -r .title_prefixes <<<"$output")" = 2 ]
  [ "$(jq -r .calendar <<<"$output")" = primary ]
  [[ "$output" != *example.com* ]]
}

ev() { # <title> <start> <end>
  printf '{"title": "%s", "start": "%s", "end": "%s", "location": "Y Blue Court"}' "$1" "$2" "$3"
}
add() { ev "$@" | "$REPO_ROOT/bin/household-act" add-event; }

@test "adds an event under an allowed title, with no guests, marked as its own" {
  run add "Hannah - basketball game" 2026-12-19T11:00:00-05:00 2026-12-19T12:00:00-05:00
  [ "$status" -eq 0 ]
  jq -e '.summary == "Hannah - basketball game" and (.attendees | not)' "$HOUSEHOLD_ACT_DRY_RUN"
  jq -e '.extendedProperties.private.claytonia_household_act == "2026-12-18"' "$HOUSEHOLD_ACT_DRY_RUN"
}

@test "refuses a title the config does not allow, or none allowed at all" {
  run add "Dinner with someone" 2026-12-19T11:00:00-05:00 2026-12-19T12:00:00-05:00
  [ "$status" -eq 2 ]
  sed -i '/^CAL_TITLES=/d' "$HOUSEHOLD_ACT_ENV"
  run add "Legacy Practice" 2026-12-19T11:00:00-05:00 2026-12-19T12:00:00-05:00
  [ "$status" -eq 3 ]
  [ ! -e "$HOUSEHOLD_ACT_DRY_RUN" ]
}

@test "refuses a past start, one more than 120 days out, a long event and a missing offset" {
  run add "Legacy Practice" 2026-12-17T11:00:00-05:00 2026-12-17T12:00:00-05:00
  [ "$status" -eq 2 ]
  run add "Legacy Practice" 2027-06-01T11:00:00-04:00 2027-06-01T12:00:00-04:00
  [ "$status" -eq 2 ]
  run add "Legacy Practice" 2026-12-19T11:00:00-05:00 2026-12-19T16:30:00-05:00
  [ "$status" -eq 2 ]
  run add "Legacy Practice" 2026-12-19T11:00:00 2026-12-19T12:00:00
  [ "$status" -eq 2 ]
}

@test "an event with the same title and start is not added twice (exit 6)" {
  echo '[{"summary": "Hannah - basketball game", "start": "2026-12-19T16:00:00Z", "added_on": ""}]' > "$HOUSEHOLD_ACT_EVENTS"
  run add "Hannah - basketball game" 2026-12-19T11:00:00-05:00 2026-12-19T12:00:00-05:00
  [ "$status" -eq 6 ]
  run add "Hannah - basketball game" 2026-12-19T12:00:00-05:00 2026-12-19T13:00:00-05:00
  [ "$status" -eq 0 ]
}

@test "stops at CAL_MAX_PER_DAY events added in one day (exit 7)" {
  echo '[{"summary": "Legacy Practice", "start": "2026-12-20T15:00:00Z", "added_on": "2026-12-18"},
         {"summary": "Legacy Practice", "start": "2026-12-21T15:00:00Z", "added_on": "2026-12-18"}]' > "$HOUSEHOLD_ACT_EVENTS"
  run add "Legacy Practice" 2026-12-22T10:00:00-05:00 2026-12-22T11:00:00-05:00
  [ "$status" -eq 7 ]
}

@test "outside the tests' own config, it always goes through sudo, even when the token's file is readable" {
  unset HOUSEHOLD_ACT_ENV
  printf '#!/usr/bin/env bash\necho via-sudo > "%s/sudo-args"\n' "$TEST_TMP" > "$TEST_TMP/sudo"; chmod +x "$TEST_TMP/sudo"
  HOUSEHOLD_ACT_SUDO="$TEST_TMP/sudo" run mail check
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_TMP/sudo-args")" = via-sudo ]
}

@test "the agent user, unable to read the config, goes through sudo to the fixed path with only the command" {
  chmod 000 "$HOUSEHOLD_ACT_ENV"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$@" > "%s/sudo-args"\n' "$TEST_TMP" > "$TEST_TMP/sudo"; chmod +x "$TEST_TMP/sudo"
  HOUSEHOLD_ACT_SUDO="$TEST_TMP/sudo" run mail send-brief
  [ "$status" -eq 0 ]
  [ "$(cat "$TEST_TMP/sudo-args")" = "$(printf '%s\n' -n /opt/claude-runner/bin/household-act send-brief)" ]
}
