#!/usr/bin/env bash
#
# Tests for statusline.sh. No dependencies, bash 3.2 compatible.
#
#   test/run.sh          both parsers (jq must be installed)
#   test/run.sh jq       only the jq parser
#   test/run.sh nojq     only the built-in parser
#
# statusline.sh runs under the same bash as this script, so
# `/bin/bash test/run.sh` on macOS tests bash 3.2.

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT="$ROOT/statusline.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Keep the developer's own setup out of the results.
unset CCSL_SEGMENTS CCSL_EFFORT CCSL_ICONS CCSL_COLOR CCSL_SEP CCSL_WARN \
  CCSL_CRIT_CTX CCSL_CRIT_LIMIT NO_COLOR BASH_ENV
export HOME="$TMP/home" CLAUDE_CONFIG_DIR="$TMP/claude" CCSL_CONFIG="$TMP/config.sh"
mkdir -p "$HOME" "$CLAUDE_CONFIG_DIR"

# Hides jq from statusline.sh, via BASH_ENV, without touching PATH.
cat > "$TMP/nojq.sh" <<'SH'
command() { [ "${2:-}" = jq ] && return 1; builtin command "$@"; }
SH

PASS=0; FAIL=0; MODE=""

ok() { # $1 name, $2 expected, $3 actual
  if [ "$2" = "$3" ]; then PASS=$(( PASS + 1 )); return; fi
  FAIL=$(( FAIL + 1 ))
  printf 'FAIL [%s] %s\n  expected: %q\n  actual:   %q\n' "$MODE" "$1" "$2" "$3"
}

render() { # $1 payload, then VAR=value overrides; no colour or icons by default
  local payload=$1; shift
  [ "$MODE" = nojq ] && set -- "BASH_ENV=$TMP/nojq.sh" "$@"
  printf '%s' "$payload" |
    env CCSL_COLOR=never CCSL_ICONS=none 'CCSL_SEP=|' "$@" "$BASH" "$SCRIPT" 2>&1
}

reset_config() { rm -f "$CLAUDE_CONFIG_DIR/settings.json" "$CLAUDE_CONFIG_DIR/.claude.json" "$CCSL_CONFIG"; }

ctx() { # $1 tokens, $2 percentage, $3 full window
  printf '{"model":{"id":"claude-opus-5[1m]","display_name":"Opus 5"},"context_window":{"context_window_size":%s,"used_percentage":%s,"current_usage":{"input_tokens":%s,"output_tokens":9999,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}' "$3" "$2" "$1"
}

limit() { # $1 percentage, $2 resets_at
  printf '{"rate_limits":{"five_hour":{"used_percentage":%s,"resets_at":%s}}}' "$1" "$2"
}

run_tests() {
  local now full s
  reset_config
  now=$(date +%s)
  # Resets sit 30s past the minute so a slow run can't change the countdown.
  full='{
  "session_id": "abc",
  "model": {"id": "claude-opus-5", "display_name": "Opus 5"},
  "effort": {"level": "medium"},
  "context_window": {"context_window_size": 200000, "used_percentage": 8.4,
    "current_usage": {"input_tokens": 2, "output_tokens": 393,
      "cache_creation_input_tokens": 448, "cache_read_input_tokens": 16350}},
  "rate_limits": {
    "five_hour": {"used_percentage": 23.5, "resets_at": '$(( now + 16350 ))'},
    "seven_day": {"used_percentage": 41.2, "resets_at": '$(( now + 193230 ))'}}
}'

  ok "full payload" "Opus 5 (med)|8% 17k/200k|5h 24% 4h32m|7d 41% 2d" "$(render "$full")"
  ok "segments: order and selection" "7d 41% 2d|Opus 5 (med)" \
    "$(render "$full" "CCSL_SEGMENTS=seven_day bogus model")"
  ok "effort hidden" "Opus 5" "$(render "$full" CCSL_SEGMENTS=model CCSL_EFFORT=never)"
  echo 'CCSL_SEGMENTS=model' > "$CCSL_CONFIG"
  ok "config file" "Opus 5 (med)" "$(render "$full")"
  reset_config

  # Missing data is dropped, never shown as 0%.
  ok "empty object" "" "$(render '{}')"
  ok "empty input" "" "$(render '')"
  ok "no rate limits, no effort" "Opus 5|8% 17k/200k" "$(render "$(ctx 16800 8.4 200000)")"
  ok "before the first response" "Opus 5" "$(render '{"model":{"id":"claude-opus-5","display_name":"Opus 5"},"context_window":{"context_window_size":200000,"used_percentage":null,"current_usage":null}}')"
  ok "only the 7d limit" "7d 41% 2d" \
    "$(render '{"rate_limits":{"seven_day":{"used_percentage":41.2,"resets_at":'$(( now + 193230 ))'}}}')"
  ok "null 5h limit" "7d 41% 2d" \
    "$(render '{"rate_limits":{"five_hour":null,"seven_day":{"used_percentage":41.2,"resets_at":'$(( now + 193230 ))'}}}')"
  ok "quote in the model name" "It's \$(new)" \
    "$(render '{"model":{"id":"x","display_name":"It'\''s $(new)"}}')"

  # Rounding and countdowns.
  ok "rounds down" "5h 9% 0m" "$(render "$(limit 9.49 1)")"
  ok "rounds up" "5h 10% 0m" "$(render "$(limit 9.5 1)")"
  ok "integer percentage" "5h 5% 0m" "$(render "$(limit 5 1)")"
  ok "zero is shown" "5h 0% 0m" "$(render "$(limit 0 1)")"
  ok "minutes only" "5h 5% 40m" "$(render "$(limit 5 $(( now + 2430 )))")"

  # Colours: green < 60 <= yellow < 80 <= red for limits, 75 for context.
  s=$'\033['
  ok "59 is green"  "${s}2m5h${s}0m ${s}32m59%${s}0m 0m" "$(render "$(limit 59 1)" CCSL_COLOR=auto)"
  ok "60 is yellow" "${s}2m5h${s}0m ${s}33m60%${s}0m 0m" "$(render "$(limit 60 1)" CCSL_COLOR=auto)"
  ok "79 is yellow" "${s}2m5h${s}0m ${s}33m79%${s}0m 0m" "$(render "$(limit 79 1)" CCSL_COLOR=auto)"
  ok "80 is red"    "${s}2m5h${s}0m ${s}31m80%${s}0m 0m" "$(render "$(limit 80 1)" CCSL_COLOR=auto)"
  ok "context 75 is red" "${s}31m75%${s}0m 150k/200k" \
    "$(render "$(ctx 150000 75 200000)" CCSL_COLOR=auto CCSL_SEGMENTS=context)"
  ok "NO_COLOR" "5h 80% 0m" "$(render "$(limit 80 1)" CCSL_COLOR=auto NO_COLOR=1)"

  # Auto-compact window. The lookup needs jq; without it the size is left out.
  s=/600k; [ "$MODE" = nojq ] && s=""
  ok "unknown window" "10% 57k" "$(render "$(ctx 57000 9.5 1000000)" CCSL_SEGMENTS=context)"

  echo '{"modelSettings":{"claude-opus-5":{"autoCompactWindow":600000}},"autoCompactWindow":300000}' \
    > "$CLAUDE_CONFIG_DIR/settings.json"
  ok "window saved for the model" "10% 57k$s" "$(render "$(ctx 57000 9.5 1000000)" CCSL_SEGMENTS=context)"
  ok "saved window that disagrees" "6% 57k/1M" "$(render "$(ctx 57000 5.7 1000000)" CCSL_SEGMENTS=context)"

  echo '{"autoCompactWindow":600000}' > "$CLAUDE_CONFIG_DIR/settings.json"
  ok "window saved for all models" "10% 57k$s" "$(render "$(ctx 57000 9.5 1000000)" CCSL_SEGMENTS=context)"

  reset_config
  echo '{"cachedGrowthBookFeatures":{"a":true,"b":{"windows":{"claude-opus-5":600000}}}}' \
    > "$CLAUDE_CONFIG_DIR/.claude.json"
  ok "auto window" "10% 57k$s" "$(render "$(ctx 57000 9.5 1000000)" CCSL_SEGMENTS=context)"

  echo 'not json' > "$CLAUDE_CONFIG_DIR/.claude.json"
  ok "unreadable cache" "10% 57k" "$(render "$(ctx 57000 9.5 1000000)" CCSL_SEGMENTS=context)"
  reset_config
}

case "${1:-all}" in
  all)     MODES="jq nojq" ;;
  jq|nojq) MODES=$1 ;;
  *)       echo "usage: $0 [jq|nojq]" >&2; exit 64 ;;
esac

for MODE in $MODES; do
  if [ "$MODE" = jq ] && ! command -v jq >/dev/null 2>&1; then
    echo "jq isn't installed; run '$0 nojq' to test without it" >&2; exit 1
  fi
  run_tests
done

MODE=cli
ok "--version" "cc-statusline $(sed -n 's/^CCSL_VERSION="\(.*\)"$/\1/p' "$SCRIPT")" "$("$BASH" "$SCRIPT" --version)"
ok "--demo exits 0" 0 "$("$BASH" "$SCRIPT" --demo >/dev/null 2>&1; echo $?)"

echo "bash $BASH_VERSION: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
