#!/bin/bash

# shellcheck disable=SC2034  # *_SYM/*_GRADE_SYMS vars are read indirectly via get_sym_pfx()'s ${!...} lookup

set -eu

# Claude Code feeds the statusline JSON payload (model, context, cost, rate limits, ...) on stdin.
INPUT=$(cat)

USE_COLORS=true                  # false = no ANSI colors at all (plain text)
USE_FANCY_SYMS=false             # true = colorful "image-like" Unicode emoji; false = simple Nerd Font icons (needs a patched font)
USE_SYMS=true                    # false = no icon prefixes at all (plain text labels only)
USE_GRADE_SYMS=true              # true = symbols with a defined *_GRADE_SYMS hash change appearance based on their current grade (mostly Simple set); false = always use the fixed icon
USE_SHORT_STYLE=false            # true = hide version/git info/token usage/cost+duration (keeps model, context, rate limits)
USE_HALF_SHORT_STYLE=false       # true = hide version/token usage/tok-per-sec only (lighter than USE_SHORT_STYLE -- keeps git info/cost)
USE_VERSION=true                 # false = hide the Claude Code version bracket
USE_MODEL_DISPLAY_NAME=true      # true = show the model's display name (lower-case, spaces -> '-') instead of its id
USE_OUTPUT_STYLE=true            # false = hide the current output style
USE_OUTPUT_STYLE_HIDE_DEF=true   # false = still show the output style even when it's "default"
USE_SESSION_NAME=true            # false = hide the session name/link
USE_GIT_INFO=true                # false = hide git branch/status/diff info
USE_AI_CHANGES=true              # false = hide AI-tracked lines-changed info
USE_AI_CHANGES_AS_FALLBACK=false # false = always show AI-changes info; true = only show it when there's no git info
USE_PROMPT_CACHE=true            # false = hide the prompt cache state (time left or cold)
USE_TOKEN_USAGE=true             # false = hide token usage count
USE_TOK_PER_SEC=false            # false = hide the estimated tokens/sec throughput
USE_TOK_PER_SEC_AVG=true         # false = hide the cumulative session-average tok/s (secondary figure)
USE_COST=true                    # false = hide cost + duration (kept together -- never shown independently)
USE_RATE_LIMIT_INFO=true         # false = hide the rate-limit windows entirely
USE_RATE_LIMIT_PACE=true         # false = hide the on-track/over-budget marker before each rate-limit window
USE_RATE_LIMIT_PACE_SIMPLE=true  # true = use a shorter version of the rate-limit segment
USE_FORTUNE_IF_POSSIBLE=true     # false = never show a random adage; true = show one if the `fortune` command is installed
USE_MULTILINE=true               # true = support multiline status line (e.g. print fortune on its own extra line)

COLLAPSE_CWD=40                  # 0 = never collapse; otherwise max chars before powerline-style path collapsing kicks in
COLLAPSE_SESSION_NAME=30         # 0 = never collapse; otherwise max chars before truncating with "..."

PROMPT_CACHE_SOON_PCT=25         # turn yellow when this percent of the cache lifetime is left; 0 = never

FORTUNE_LENGTH=60                # max chars for the fortune adage (passed to `fortune -n`)
FORTUNE_REFRESH_SECONDS=10       # min seconds between picking a new fortune, so it doesn't change on every fast render
FORTUNE_MODULES=(computers bofh-excuses)

DEBUG=1                          # 1 = save the last input JSON for each session; 0 = off

CHECK_COLUMNS=true  # false = skip the terminal-width checks below entirely, manual USE_* values stand as-is
TERM_WIDTH="${COLUMNS:-80}"
if [ "${CHECK_COLUMNS}" = "true" ]; then
    if [ "${TERM_WIDTH}" -lt 200 ]; then
        USE_SHORT_STYLE=true
    elif [ "${TERM_WIDTH}" -lt 300 ]; then
        USE_HALF_SHORT_STYLE=true
    fi
fi

# USE_SHORT_STYLE/USE_HALF_SHORT_STYLE are shortcuts for turning off several other USE_* flags at once --
# do it here, once, so the rest of the script can just check each flag on its own, no need to also check these.
# USE_SHORT_STYLE always includes everything USE_HALF_SHORT_STYLE turns off, plus more.
if [ "${USE_SHORT_STYLE}" = "true" ] || [ "${USE_HALF_SHORT_STYLE}" = "true" ]; then
    USE_VERSION=false
    USE_TOKEN_USAGE=false
    USE_TOK_PER_SEC=false
fi
if [ "${USE_SHORT_STYLE}" = "true" ]; then
    USE_GIT_INFO=false
    USE_AI_CHANGES=false
    USE_COST=false
fi

NOW_EPOCH=$(date +%s)

if [ "${USE_COLORS}" = "true" ]; then
    RED_COLOR="\e[0;31m"
    GREEN_COLOR="\e[0;32m"
    # YELLOW_COLOR="\e[0;33m"
    YELLOW_COLOR="\e[93m"  # 33 looks greyed-brown here; 93 is bright yellow
    BLUE_COLOR="\e[0;34m"
    MAGENTA_COLOR="\e[0;35m"
    CYAN_COLOR="\e[0;36m"
    ORANGE_COLOR="\e[38;5;166m"  # 256-color code 166, picked over other oranges as most natural-looking
    NC="\e[39m"
else
    RED_COLOR=""
    GREEN_COLOR=""
    YELLOW_COLOR=""
    BLUE_COLOR=""
    MAGENTA_COLOR=""
    CYAN_COLOR=""
    ORANGE_COLOR=""
    NC=""
fi

BAR_FILL_SYM="▓"    # U+2593 DARK SHADE
BAR_EMPTY_SYM="░"   # U+2591 LIGHT SHADE

GIT_CLEAN_SYM="✓"     # U+2713 CHECK MARK
GIT_DIRTY_SYM="✗"     # U+2717 BALLOT X
GIT_AHEAD_SYM="↑"     # U+2191 UPWARDS ARROW
GIT_BEHIND_SYM="↓"    # U+2193 DOWNWARDS ARROW
GIT_ADDED_SYM="+"     # U+002B PLUS SIGN
GIT_REMOVED_SYM="-"   # U+002D HYPHEN-MINUS
GIT_UNTRACKED_SYM="?" # U+003F QUESTION MARK

SEP_SYM="•"   # U+2022 BULLET
ARROW_SYM="→" # U+2192 RIGHTWARDS ARROW

AI_DIFF_ADDED_SYM="${GIT_ADDED_SYM}"     # defaults to the same glyph as GIT_ADDED_SYM
AI_DIFF_REMOVED_SYM="${GIT_REMOVED_SYM}" # defaults to the same glyph as GIT_REMOVED_SYM

RATE_LIMIT_PACE_GOOD_SYM="✓" # U+2713 CHECK MARK
RATE_LIMIT_PACE_BAD_SYM="✗"  # U+2717 BALLOT X

if [ "${USE_FANCY_SYMS}" = "true" ]; then
    # Fancy set: plain Unicode emoji -- renders everywhere, no special font needed.
    AI_SYM="✳️"           # U+2733 EIGHT SPOKED ASTERISK + U+FE0F variation selector
    MODEL_SYM="🤖"        # U+1F916 ROBOT FACE
    EFFORT_SYM="🎚️"       # U+1F39A LEVEL SLIDER + U+FE0F variation selector
    THINKING_SYM="🧠"     # U+1F9E0 BRAIN
    FAST_SYM="⚡"         # U+26A1 HIGH VOLTAGE SIGN
    CONTEXT_SYM="📄"      # U+1F4C4 PAGE FACING UP
    OUTPUT_STYLE_SYM="🎨" # U+1F3A8 ARTIST PALETTE
    PROMPT_CACHE_SYM="💾" # U+1F4BE FLOPPY DISK
    TOKENS_SYM="🔢"       # U+1F522 INPUT SYMBOL FOR NUMBERS
    DURATION_SYM="⏱️"     # U+23F1 STOPWATCH + U+FE0F variation selector
    FOLDER_SYM="📁"       # U+1F4C1 FILE FOLDER
    GIT_BRANCH_SYM="🌿"   # U+1F33F HERB
    AI_DIFF_SYM="✨"      # U+2728 SPARKLES
    TOK_PER_SEC_SYM="🚀"  # U+1F680 ROCKET
    COST_SYM="💰"         # U+1F4B0 MONEY BAG
    LINK_SYM="🔗"         # U+1F517 LINK SYMBOL
    RATE_LIMIT_SYM="🚦"   # U+1F6A6 VERTICAL TRAFFIC LIGHT
    COUNTDOWN_SYM="⏳"    # U+23F3 HOURGLASS WITH FLOWING SAND
    FORTUNE_SYM="💬"      # U+1F4AC SPEECH BALLOON

    # Per-grade icon overrides (see USE_GRADE_SYMS) -- the Fancy/emoji set has them only for the prompt cache, the rest are empty.
    declare -A MODEL_GRADE_SYMS=()
    declare -A EFFORT_GRADE_SYMS=()
    declare -A PROMPT_CACHE_GRADE_SYMS=(
        ["warm"]="🔥"            # U+1F525 FIRE
        ["soon"]="⏰"            # U+23F0 ALARM CLOCK (expires soon)
        ["cold"]="🧊"            # U+1F9CA ICE CUBE
    )
    declare -A TOKENS_GRADE_SYMS=()
    declare -A COUNTDOWN_GRADE_SYMS=()
else
    # Simple set: Nerd Font icons (Font Awesome / Octicons via Nerd Fonts)
    # -- needs a "Nerd Font" patched terminal font, e.g. "FiraCode Nerd Font" or "SauceCodePro Nerd Font" (patched Source Code Pro).
    AI_SYM=""           # U+F4F5 oct-north_star
    MODEL_SYM="󰚩"        # U+F06A9 md-robot
    EFFORT_SYM=""       # U+EEB2 fa-gauge
    THINKING_SYM=""     # U+EE9C fa-brain
    FAST_SYM=""         # U+F0E7 fa-bolt
    CONTEXT_SYM=""      # U+F15C fa-file_text
    OUTPUT_STYLE_SYM="󰏘" # U+F03D8 md-palette
    PROMPT_CACHE_SYM="󰆼" # U+F01BC md-database
    TOKENS_SYM=""       # U+F463 oct-meter
    # TOKENS_SYM="󰘨"     # U+F0628 md-matrix
    DURATION_SYM=""     # U+F017 fa-clock
    FOLDER_SYM=""       # U+F07B fa-folder
    GIT_BRANCH_SYM=""   # U+F418 oct-git_branch
    AI_DIFF_SYM="󰙴"      # U+F0674 md-creation
    TOK_PER_SEC_SYM=""  # U+F520 oct-stopwatch
    COST_SYM=""         # U+EDE8 fa-coins
    LINK_SYM=""         # U+F44C oct-link
    RATE_LIMIT_SYM=""   # U+EEB7 fa-traffic_light
    COUNTDOWN_SYM="󰔟"    # U+F051F md-timer_sand
    FORTUNE_SYM=""      # U+EB33 cod-quote

    # Per-grade icon overrides (see USE_GRADE_SYMS).
    declare -A MODEL_GRADE_SYMS=(
        ["haiku"]="󱜙"           # U+F1719 md-robot_happy (cheapest tier)
        ["sonnet"]="󰚩"          # U+F06A9 md-robot (same as plain fallback; default model)
        ["opus"]="󱚟"            # U+F169F md-robot_confused (pricier tier)
        ["fable"]="󱚝"           # U+F169D md-robot_angry (priciest tier)
    )
    declare -A EFFORT_GRADE_SYMS=(
        ["low"]=""             # U+F244 fa-battery_0 (empty)
        ["medium"]=""          # U+F243 fa-battery_1 (quarter)
        ["high"]=""            # U+F242 fa-battery_2 (half)
        ["xhigh extra"]=""     # U+F241 fa-battery_3 (three_quarters)
        ["max"]=""             # U+F240 fa-battery_4 (full)
    )
    declare -A PROMPT_CACHE_GRADE_SYMS=(
        ["warm"]="󱠇"            # U+F1807 md-fire_circle
        ["soon"]="󱗗"            # U+F15D7 md-fire_alert (expires soon)
        ["cold"]="󰜗"            # U+F0717 md-snowflake
    )
    declare -A TOKENS_GRADE_SYMS=(
        ["1"]="󰪞"               # U+F0A9E md-circle_slice_1 (~12% filled)
        ["2"]="󰪟"               # U+F0A9F md-circle_slice_2 (~25% filled)
        ["3"]="󰪠"               # U+F0AA0 md-circle_slice_3 (~37% filled)
        ["4"]="󰪡"               # U+F0AA1 md-circle_slice_4 (~50% filled)
        ["5"]="󰪢"               # U+F0AA2 md-circle_slice_5 (~62% filled)
        ["6"]="󰪣"               # U+F0AA3 md-circle_slice_6 (~75% filled)
        ["7"]="󰪤"               # U+F0AA4 md-circle_slice_7 (~87% filled)
        ["8"]="󰪥"               # U+F0AA5 md-circle_slice_8 (100% filled)
    )
    declare -A COUNTDOWN_GRADE_SYMS=(
        ["begin"]="󰞌"           # U+F078C md-timer_sand_full (long wait until reset)
        ["middle"]="󰔟"          # U+F051F md-timer_sand (same as plain fallback; midway so far)
        ["end"]="󰚭"             # U+F06AD md-timer_sand_empty (reset imminent)
    )
fi

# Returns "<icon> " for a symbol base name (e.g. `$(get_sym_pfx FOLDER)`), or for a graded symbol
# (e.g. `$(get_sym_pfx EFFORT "${EFFORT_LEVEL}")`) looks up level against <NAME>_GRADE_SYMS keys
# (each key may be a space-separated list of grade names sharing one icon). Falls back to the
# plain <NAME>_SYM when grading is off, unsupported here, or the level doesn't match any key.
get_sym_pfx() {
    local name="${1}" level="${2:-}"
    local sym_var="${name}_SYM"
    local grade_hash_name="${name}_GRADE_SYMS"
    local sym

    [ "${USE_SYMS}" != "true" ] && return

    sym="${!sym_var}"

    if [ "${USE_GRADE_SYMS}" = "true" ] && [ -n "${level}" ] && declare -p "${grade_hash_name}" &>/dev/null; then
        local -n grade_map="${grade_hash_name}"
        if [ "${#grade_map[@]}" -gt 0 ]; then
            local key
            for key in "${!grade_map[@]}"; do
                if [[ " ${key} " == *" ${level} "* ]]; then
                    sym="${grade_map[${key}]}"
                    break
                fi
            done
        fi
    fi

    printf '%s ' "${sym}"
}

# Strips SGR color codes and OSC 8 hyperlink text (both invisible once rendered) for width measurement.
strip_escapes() {
    sed -E 's/\\e\[[0-9;]+m//g; s/\\e\]8;;[^\\]*\\a//g' <<< "${1}"
}

format_token_count() {
    awk -v n="${1}" 'BEGIN {
        if (n >= 1000000) printf "%.1fM", n / 1000000
        else if (n >= 1000) printf "%.1fk", n / 1000
        else printf "%d", n
    }'
}

format_countdown() {
    local target_epoch="${1}" now_epoch="${2}"
    local diff=$((target_epoch - now_epoch))
    if [ "${diff}" -le 0 ]; then
        printf "%s" "now"
        return
    fi
    local days=$((diff / 86400))
    local hours=$(((diff % 86400) / 3600))
    local minutes=$(((diff % 3600) / 60))
    if [ "${days}" -gt 0 ]; then
        printf "%dd" "${days}"
    elif [ "${hours}" -gt 0 ]; then
        printf "%dh" "${hours}"
    else
        printf "%dm" "${minutes}"
    fi
}

format_duration() {
    local total_ms="${1}"
    local total_seconds=$((total_ms / 1000))
    local hours=$((total_seconds / 3600))
    local minutes=$(((total_seconds % 3600) / 60))
    if [ "${hours}" -gt 0 ]; then
        printf "%dh%dm" "${hours}" "${minutes}"
    else
        printf "%dm" "${minutes}"
    fi
}

# Truncates to the first N chars and appends "..." if longer; 0 = never truncate.
collapse_end() {
    local text="${1}" max_len="${2}"
    [ "${max_len}" -eq 0 ] && { printf '%s' "${text}"; return; }
    [ "${#text}" -le "${max_len}" ] && { printf '%s' "${text}"; return; }
    printf '%s...' "${text:0:max_len}"
}

# Powerline-style path collapse: every "/"-separated component becomes just its first character,
# except the last component (current dir) and, if different, the component matching anchor_path
# (the project root) -- both stay fully spelled out. 0 = never collapse.
collapse_path() {
    local display_path="${1}" anchor_path="${2}" max_len="${3}"
    [ "${max_len}" -eq 0 ] && { printf '%s' "${display_path}"; return; }
    [ "${#display_path}" -le "${max_len}" ] && { printf '%s' "${display_path}"; return; }

    local -a parts
    IFS='/' read -ra parts <<< "${display_path}"
    local last_index=$((${#parts[@]} - 1))

    local anchor_index=-1
    if [ -n "${anchor_path}" ] && [ "${anchor_path}" != "${display_path}" ]; then
        local -a anchor_parts
        IFS='/' read -ra anchor_parts <<< "${anchor_path}"
        anchor_index=$((${#anchor_parts[@]} - 1))
    fi

    local i part result=""
    for i in "${!parts[@]}"; do
        part="${parts[i]}"
        [ "${i}" -ne "${last_index}" ] && [ "${i}" -ne "${anchor_index}" ] && [ "${#part}" -gt 1 ] && part="${part:0:1}"
        result="${result}${part}/"
    done
    printf '%s' "${result%/}"
}

# Converts a spelled-out number word ("one".."twelve","thirty") to its numeric value;
# passes through anything else unchanged (e.g. an already-numeric key segment).
word_to_number() {
    case "${1}" in
        one) echo 1 ;;
        two) echo 2 ;;
        three) echo 3 ;;
        four) echo 4 ;;
        five) echo 5 ;;
        six) echo 6 ;;
        seven) echo 7 ;;
        eight) echo 8 ;;
        nine) echo 9 ;;
        ten) echo 10 ;;
        eleven) echo 11 ;;
        twelve) echo 12 ;;
        thirty) echo 30 ;;
        *) echo "${1}" ;;
    esac
}

# Derives a short label from a rate_limits key name,
# e.g. "five_hour" -> "5h", "seven_day" -> "7d":
# adapts automatically if the window names/durations change.
rate_limit_window_label() {
    local key="${1}"
    local number
    number=$(word_to_number "${key%%_*}")
    local unit
    case "${key#*_}" in
        minute|minutes) unit=m ;;
        hour|hours) unit=h ;;
        day|days) unit=d ;;
        week|weeks) unit=w ;;
        month|months) unit=mo ;;
        year|years) unit=y ;;
        *) unit="${key#*_}" ;;
    esac
    printf "%s%s" "${number}" "${unit}"
}

# Total seconds in a rate_limits window ("five_hour" -> 18000); 0 for an unrecognized unit,
# handled gracefully by the COUNTDOWN grade calculation below (no division-by-zero, no forced grade).
rate_limit_window_seconds() {
    local key="${1}"
    local number
    number=$(word_to_number "${key%%_*}")
    [[ "${number}" =~ ^[0-9]+$ ]] || number=0
    local unit_seconds
    case "${key#*_}" in
        minute|minutes) unit_seconds=60 ;;
        hour|hours) unit_seconds=3600 ;;
        day|days) unit_seconds=86400 ;;
        week|weeks) unit_seconds=604800 ;;
        month|months) unit_seconds=2592000 ;;
        year|years) unit_seconds=31536000 ;;
        *) unit_seconds=0 ;;
    esac
    printf "%d" "$((number * unit_seconds))"
}

# Single jq call for every dynamic field: scalar row, then one row per rate-limit window.
# Note: tab is IFS whitespace -- read collapses/trims it, so remap to 0x01 first.
{
    IFS=$'\x01' read -r CURRENT_PATH PROJECT_DIR SESSION_ID SESSION_NAME CLAUDE_VERSION MODEL MODEL_DISPLAY_NAME OUTPUT_STYLE EFFORT_LEVEL THINKING_LABEL FAST_MODE EXCEEDS_200K_TOKENS CONTEXT_USED_PCT TOK_USAGE SESSION_COST_USD SESSION_DURATION_MS SESSION_API_DURATION_MS LAST_OUTPUT_TOKENS SESSION_LINES_ADDED SESSION_LINES_REMOVED PROMPT_CACHE_OBSERVED PROMPT_CACHE_TTL PROMPT_CACHE_EXPIRES_AT

    RATE_LIMIT_KEYS=()
    RATE_LIMIT_PCTS=()
    RATE_LIMIT_RESET_ATS=()
    while IFS=$'\x01' read -r RATE_LIMIT_KEY RATE_LIMIT_PCT RATE_LIMIT_RESET_AT; do
        [ -z "${RATE_LIMIT_KEY}" ] && continue
        RATE_LIMIT_KEYS+=("${RATE_LIMIT_KEY}")
        RATE_LIMIT_PCTS+=("${RATE_LIMIT_PCT}")
        RATE_LIMIT_RESET_ATS+=("${RATE_LIMIT_RESET_AT}")
    done
} < <(jq -r '
    (
        [
            (.cwd // ""),
            (.workspace.project_dir // ""),
            (.session_id // ""),
            (.session_name // ""),
            (.version // ""),
            (.model.id // "?"),
            (.model.display_name // ""),
            (.output_style.name // ""),
            (.effort.level // ""),
            (if .thinking.enabled then "thinking" else "no-thinking" end),
            (.fast_mode // false),
            (.exceeds_200k_tokens // false),
            (.context_window.used_percentage // 0 | floor),
            # Last API call: input + output + cache write + cache read.
            ((.context_window.current_usage.input_tokens // 0)
                + (.context_window.current_usage.output_tokens // 0)
                + (.context_window.current_usage.cache_creation_input_tokens // 0)
                + (.context_window.current_usage.cache_read_input_tokens // 0)),
            (.cost.total_cost_usd // 0),
            (.cost.total_duration_ms // 0 | floor),
            (.cost.total_api_duration_ms // 0 | floor),
            (.context_window.current_usage.output_tokens // 0),
            (.cost.total_lines_added // 0 | floor),
            (.cost.total_lines_removed // 0 | floor),
            (.prompt_cache.caching_observed // false),
            (.prompt_cache.ttl // ""),
            (.prompt_cache.expires_at // 0 | floor)
        ] | @tsv
    ),
    (
        .rate_limits // {} | to_entries[] |
        [.key, (.value.used_percentage // 0 | floor), (.value.resets_at // 0)] | @tsv
    )
' <<< "${INPUT}" | tr '\t' $'\x01')

if [ "${DEBUG}" = "1" ]; then
    DEBUG_INPUT_FILE="/tmp/claude-${UID}/statusline-input-${SESSION_ID}.json"
    DEBUG_INPUT_TMP="${DEBUG_INPUT_FILE}.tmp.$$"
    { printf '%s\n' "${INPUT}" > "${DEBUG_INPUT_TMP}" && mv -f "${DEBUG_INPUT_TMP}" "${DEBUG_INPUT_FILE}"; } 2>/dev/null || true
fi

[ -z "${CURRENT_PATH}" ] && CURRENT_PATH=$(pwd)
RAW_CWD="${CURRENT_PATH}"
CURRENT_PATH="${CURRENT_PATH/#${HOME}/\~}"

if [ "${COLLAPSE_CWD}" -gt 0 ]; then
    PROJECT_ROOT_ABS=$(git -C "${RAW_CWD}" rev-parse --show-toplevel 2>/dev/null || true)
    [ -z "${PROJECT_ROOT_ABS}" ] && PROJECT_ROOT_ABS="${PROJECT_DIR}"
    PROJECT_ROOT_DISPLAY=""
    # Only trust it as an anchor if it's actually an ancestor of the real cwd.
    if [ -n "${PROJECT_ROOT_ABS}" ] && { [ "${RAW_CWD}" = "${PROJECT_ROOT_ABS}" ] || [[ "${RAW_CWD}" == "${PROJECT_ROOT_ABS}/"* ]]; }; then
        PROJECT_ROOT_DISPLAY="${PROJECT_ROOT_ABS/#${HOME}/\~}"
    fi
    CURRENT_PATH=$(collapse_path "${CURRENT_PATH}" "${PROJECT_ROOT_DISPLAY}" "${COLLAPSE_CWD}")
fi
CURRENT_PATH_URL="\e]8;;file://${RAW_CWD}\a${CURRENT_PATH}\e]8;;\a"

SESSION_NAME_MAYBE_URL=""
if [ "${USE_SESSION_NAME}" = "true" ]; then
    SESSION_NAME_DISPLAY="${SESSION_NAME}"
    [ "${COLLAPSE_SESSION_NAME}" -gt 0 ] && SESSION_NAME_DISPLAY=$(collapse_end "${SESSION_NAME}" "${COLLAPSE_SESSION_NAME}")
    SESSION_NAME_MAYBE_URL="${SESSION_NAME_DISPLAY}"
    [ -n "${SESSION_NAME}" ] && [ -n "${SESSION_ID}" ] && SESSION_NAME_MAYBE_URL="\e]8;;claude-session://${SESSION_ID}\a${SESSION_NAME_DISPLAY}\e]8;;\a"
fi

GIT_INFO=""
if [ "${USE_GIT_INFO}" = "true" ]; then
    GIT_BRANCH=$(git -C "${RAW_CWD}" symbolic-ref --short HEAD 2>/dev/null || git -C "${RAW_CWD}" rev-parse --short HEAD 2>/dev/null || true)
    if [ -n "${GIT_BRANCH}" ]; then
        GIT_PORCELAIN=$(git -C "${RAW_CWD}" status --porcelain 2>/dev/null)
        if [ -n "${GIT_PORCELAIN}" ]; then
            GIT_DIRTY_MARK="${RED_COLOR}${GIT_DIRTY_SYM}${NC}"
        else
            GIT_DIRTY_MARK="${GREEN_COLOR}${GIT_CLEAN_SYM}${NC}"
        fi
        GIT_UNTRACKED_COUNT=$(grep -c '^??' <<< "${GIT_PORCELAIN}" || true)

        GIT_SYNC=""
        GIT_AHEAD_BEHIND=$(git -C "${RAW_CWD}" rev-list --left-right --count '@{upstream}...HEAD' 2>/dev/null || true)
        if [ -n "${GIT_AHEAD_BEHIND}" ]; then
            GIT_BEHIND="${GIT_AHEAD_BEHIND%%$'\t'*}"
            GIT_AHEAD="${GIT_AHEAD_BEHIND##*$'\t'}"
            [ "${GIT_AHEAD}" -gt 0 ] && GIT_SYNC="${GIT_SYNC}${GIT_AHEAD_SYM}${GIT_AHEAD}"
            [ "${GIT_BEHIND}" -gt 0 ] && GIT_SYNC="${GIT_SYNC}${GIT_BEHIND_SYM}${GIT_BEHIND}"
        fi

        GIT_DIFF_SHORTSTAT=$(LC_ALL=C git -C "${RAW_CWD}" diff HEAD --shortstat 2>/dev/null || true)
        GIT_INSERTIONS=0
        GIT_DELETIONS=0
        [[ "${GIT_DIFF_SHORTSTAT}" =~ ([0-9]+)[[:space:]]insertion ]] && GIT_INSERTIONS="${BASH_REMATCH[1]}"
        [[ "${GIT_DIFF_SHORTSTAT}" =~ ([0-9]+)[[:space:]]deletion ]] && GIT_DELETIONS="${BASH_REMATCH[1]}"

        GIT_DIFF_STAT=""
        [ "${GIT_INSERTIONS}" -gt 0 ] || [ "${GIT_DELETIONS}" -gt 0 ] && GIT_DIFF_STAT="${GREEN_COLOR}${GIT_ADDED_SYM}${GIT_INSERTIONS}${NC}/${RED_COLOR}${GIT_REMOVED_SYM}${GIT_DELETIONS}${NC}"
        [ "${GIT_UNTRACKED_COUNT}" -gt 0 ] && GIT_DIFF_STAT="${GIT_DIFF_STAT:+${GIT_DIFF_STAT} }${ORANGE_COLOR}${GIT_UNTRACKED_SYM}${GIT_UNTRACKED_COUNT}${NC}"

        GIT_INFO="$(get_sym_pfx GIT_BRANCH)${GIT_BRANCH} ${GIT_DIRTY_MARK}"
        [ -n "${GIT_SYNC}" ] && GIT_INFO="${GIT_INFO} ${GIT_SYNC}"
        [ -n "${GIT_DIFF_STAT}" ] && GIT_INFO="${GIT_INFO} ${GIT_DIFF_STAT}"
    fi
fi

AI_DIFF_INFO=""
if [ "${USE_AI_CHANGES}" = "true" ] \
    && { [ "${USE_AI_CHANGES_AS_FALLBACK}" != "true" ] || [ -z "${GIT_INFO}" ]; }; then
    [ "${SESSION_LINES_ADDED}" -gt 0 ] || [ "${SESSION_LINES_REMOVED}" -gt 0 ] && AI_DIFF_INFO="$(get_sym_pfx AI_DIFF)${GREEN_COLOR}${AI_DIFF_ADDED_SYM}${SESSION_LINES_ADDED}${NC}/${RED_COLOR}${AI_DIFF_REMOVED_SYM}${SESSION_LINES_REMOVED}${NC}"
fi

if [ "${EXCEEDS_200K_TOKENS}" = "true" ]; then CONTEXT_PCT_SEGMENT="${ORANGE_COLOR}${CONTEXT_USED_PCT}%${NC}"
else CONTEXT_PCT_SEGMENT="${CONTEXT_USED_PCT}%"; fi

CONTEXT_BAR_WIDTH=10
CONTEXT_BAR_FILLED=$((CONTEXT_USED_PCT * CONTEXT_BAR_WIDTH / 100))
CONTEXT_BAR_EMPTY=$((CONTEXT_BAR_WIDTH - CONTEXT_BAR_FILLED))
CONTEXT_BAR=""
[ "${CONTEXT_BAR_FILLED}" -gt 0 ] && printf -v FILL "%${CONTEXT_BAR_FILLED}s" && CONTEXT_BAR="${FILL// /${BAR_FILL_SYM}}"
[ "${CONTEXT_BAR_EMPTY}" -gt 0 ] && printf -v PAD_CHARS "%${CONTEXT_BAR_EMPTY}s" && CONTEXT_BAR="${CONTEXT_BAR}${PAD_CHARS// /${BAR_EMPTY_SYM}}"

if [ "${CONTEXT_USED_PCT}" -ge 90 ]; then CONTEXT_BAR_COLOR="${RED_COLOR}"
elif [ "${CONTEXT_USED_PCT}" -ge 70 ]; then CONTEXT_BAR_COLOR="${YELLOW_COLOR}"
else CONTEXT_BAR_COLOR="${GREEN_COLOR}"; fi

# Buckets CONTEXT_USED_PCT into 1..N (N = however many grades TOKENS_GRADE_SYMS defines).
# Clamped on both ends so an empty hash or an out-of-range percentage can't produce a bad grade.
CONTEXT_GRADE=$(( (n=${#TOKENS_GRADE_SYMS[@]}) == 0 ? 0 : ((v=(CONTEXT_USED_PCT*n+50)/100) < 1 ? 1 : (v > n ? n : v)) ))

# Prompt cache state: time left, or cold. Hidden when there is no cache data.
PROMPT_CACHE_SEGMENT=""
if [ "${USE_PROMPT_CACHE}" = "true" ] && [ "${PROMPT_CACHE_OBSERVED}" = "true" ]; then
    case "${PROMPT_CACHE_TTL}" in
        5m) PROMPT_CACHE_TTL_SECONDS=300 ;;
        1h) PROMPT_CACHE_TTL_SECONDS=3600 ;;
        *) PROMPT_CACHE_TTL_SECONDS=0 ;; # unknown lifetime: never yellow
    esac
    PROMPT_CACHE_LEFT_SECONDS=$((PROMPT_CACHE_EXPIRES_AT - NOW_EPOCH))
    if [ "${PROMPT_CACHE_LEFT_SECONDS}" -le 0 ]; then
        PROMPT_CACHE_GRADE="cold"
        PROMPT_CACHE_COLOR="${RED_COLOR}"
        PROMPT_CACHE_LABEL="cold"
    else
        PROMPT_CACHE_GRADE="warm"
        PROMPT_CACHE_COLOR="${GREEN_COLOR}"
        if [ "$((PROMPT_CACHE_LEFT_SECONDS * 100))" -le "$((PROMPT_CACHE_TTL_SECONDS * PROMPT_CACHE_SOON_PCT))" ]; then
            PROMPT_CACHE_GRADE="soon"
            PROMPT_CACHE_COLOR="${YELLOW_COLOR}"
        fi
        PROMPT_CACHE_LABEL=$(format_countdown "${PROMPT_CACHE_EXPIRES_AT}" "${NOW_EPOCH}")
        [ "${PROMPT_CACHE_LEFT_SECONDS}" -lt 60 ] && PROMPT_CACHE_LABEL="<1m"
    fi
    PROMPT_CACHE_SEGMENT="${PROMPT_CACHE_COLOR}$(get_sym_pfx PROMPT_CACHE "${PROMPT_CACHE_GRADE}")${PROMPT_CACHE_LABEL}${NC}"
fi

RATE_LIMIT_SEGMENTS=""
if [ "${USE_RATE_LIMIT_INFO}" = "true" ]; then
    for i in "${!RATE_LIMIT_KEYS[@]}"; do
        RATE_LIMIT_KEY="${RATE_LIMIT_KEYS[i]}"
        RATE_LIMIT_PCT="${RATE_LIMIT_PCTS[i]}"
        RATE_LIMIT_RESET_AT="${RATE_LIMIT_RESET_ATS[i]}"
        RATE_LIMIT_RESET_FMT=$(format_countdown "${RATE_LIMIT_RESET_AT}" "${NOW_EPOCH}")
        RATE_LIMIT_LABEL=$(rate_limit_window_label "${RATE_LIMIT_KEY}")
        RATE_LIMIT_WINDOW_SECONDS=$(rate_limit_window_seconds "${RATE_LIMIT_KEY}")
        RATE_LIMIT_REMAINING_PCT=$(( RATE_LIMIT_WINDOW_SECONDS == 0 ? -1 : ((r=RATE_LIMIT_RESET_AT-NOW_EPOCH) < 0 ? 0 : r*100/RATE_LIMIT_WINDOW_SECONDS) ))
        COUNTDOWN_GRADE=""
        if [ "${RATE_LIMIT_REMAINING_PCT}" -ge 50 ]; then COUNTDOWN_GRADE="begin"
        elif [ "${RATE_LIMIT_REMAINING_PCT}" -ge 20 ]; then COUNTDOWN_GRADE="middle"
        elif [ "${RATE_LIMIT_REMAINING_PCT}" -ge 0 ]; then COUNTDOWN_GRADE="end"; fi
        # On-track vs over-budget: compares used% against a straight-line pace (elapsed% of the window).
        RATE_LIMIT_PACE_MARK=""
        RATE_LIMIT_PACE_COLOR="${MAGENTA_COLOR}"
        if [ "${USE_RATE_LIMIT_PACE}" = "true" ] && [ "${RATE_LIMIT_REMAINING_PCT}" -ge 0 ]; then
            RATE_LIMIT_ELAPSED_PCT=$((100 - RATE_LIMIT_REMAINING_PCT))
            RATE_LIMIT_PACE_TOLERANCE_PCT=5 # extra percent still OK; 0 = strict
            if [ "${RATE_LIMIT_PCT}" -le "$((RATE_LIMIT_ELAPSED_PCT + RATE_LIMIT_PACE_TOLERANCE_PCT))" ]; then
                RATE_LIMIT_PACE_COLOR="${GREEN_COLOR}"
                RATE_LIMIT_PACE_MARK="${RATE_LIMIT_PACE_COLOR}${RATE_LIMIT_PACE_GOOD_SYM}${NC} "
            else
                RATE_LIMIT_PACE_COLOR="${RED_COLOR}"
                RATE_LIMIT_PACE_MARK="${RATE_LIMIT_PACE_COLOR}${RATE_LIMIT_PACE_BAD_SYM}${NC} "
            fi
        fi
        if [ "${USE_RATE_LIMIT_PACE_SIMPLE}" = "true" ]; then
            RATE_LIMIT_SEGMENT="${RATE_LIMIT_PACE_COLOR}$(get_sym_pfx COUNTDOWN "${COUNTDOWN_GRADE}")${NC}${MAGENTA_COLOR}${RATE_LIMIT_PCT}% ${RATE_LIMIT_LABEL}${ARROW_SYM}${RATE_LIMIT_RESET_FMT}${NC}"
        else
            RATE_LIMIT_SEGMENT="${RATE_LIMIT_PACE_MARK}${MAGENTA_COLOR}$(get_sym_pfx RATE_LIMIT)${RATE_LIMIT_PCT}% $(get_sym_pfx COUNTDOWN "${COUNTDOWN_GRADE}")${RATE_LIMIT_LABEL}${ARROW_SYM}${RATE_LIMIT_RESET_FMT}${NC}"
        fi
        if [ -z "${RATE_LIMIT_SEGMENTS}" ]; then
            RATE_LIMIT_SEGMENTS="${RATE_LIMIT_SEGMENT}"
        else
            RATE_LIMIT_SEGMENTS="${RATE_LIMIT_SEGMENTS} ${MAGENTA_COLOR}${SEP_SYM}${NC} ${RATE_LIMIT_SEGMENT}"
        fi
    done
fi

TOK_USAGE_FMT=$(format_token_count "${TOK_USAGE}")
SESSION_COST_FMT=$(printf "\$%.2f" "${SESSION_COST_USD}")
SESSION_DURATION_FMT=$(format_duration "${SESSION_DURATION_MS}")

# Estimated tok/s since last render: no cumulative output-token counter is exposed, only the last call's output_tokens,
# paired against the *delta* of cumulative total_api_duration_ms.
# Assumes one API call per render gap; undercounts if several land in one gap.
# Duration also includes prefill/network, not just generation (usually minor -- prefill is fast/parallel/cached, decode dominates).
# State lives in the runtime dir; missing/reset file skips one reading instead of dividing against a false zero.
TOK_PER_SEC_FMT=""
if [ "${USE_TOK_PER_SEC}" = "true" ] && [ -n "${SESSION_ID}" ]; then
    TPS_STATE_FILE="${XDG_RUNTIME_DIR:-/tmp}/claude-tps-${SESSION_ID}"
    PREV_API_DURATION_MS=""
    PREV_TOK_PER_SEC=""
    PREV_OUTPUT_TOKENS=""
    PREV_CUM_OUTPUT_TOKENS=""
    PREV_START_API_DURATION_MS=""
    # 0x01-delimited, not space: an empty field (e.g. on the first-ever render) would otherwise collapse with its neighboring separator and shift every later field.
    [ -f "${TPS_STATE_FILE}" ] && { IFS=$'\x01' read -r PREV_API_DURATION_MS PREV_TOK_PER_SEC PREV_OUTPUT_TOKENS PREV_CUM_OUTPUT_TOKENS PREV_START_API_DURATION_MS < "${TPS_STATE_FILE}" || true; }
    # Reject non-numeric state: bad arithmetic would crash set -eu before the rewrite below, so a corrupt file would brick every future render until manually deleted.
    [[ "${PREV_API_DURATION_MS}" =~ ^[0-9]+$ ]] || PREV_API_DURATION_MS=""
    [[ "${PREV_TOK_PER_SEC}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || PREV_TOK_PER_SEC=""
    [[ "${PREV_OUTPUT_TOKENS}" =~ ^[0-9]+$ ]] || PREV_OUTPUT_TOKENS=""
    [[ "${PREV_CUM_OUTPUT_TOKENS}" =~ ^[0-9]+$ ]] || PREV_CUM_OUTPUT_TOKENS=""
    [[ "${PREV_START_API_DURATION_MS}" =~ ^[0-9]+$ ]] || PREV_START_API_DURATION_MS=""
    TOK_PER_SEC="${PREV_TOK_PER_SEC}"
    USED_OUTPUT_TOKENS="${PREV_OUTPUT_TOKENS}"
    CUM_OUTPUT_TOKENS="${PREV_CUM_OUTPUT_TOKENS:-0}"
    START_API_DURATION_MS="${PREV_START_API_DURATION_MS}"
    if [ -n "${PREV_API_DURATION_MS}" ]; then
        BASELINE_API_DURATION_MS="${PREV_API_DURATION_MS}"
        DELTA_API_DURATION_MS=$((SESSION_API_DURATION_MS - PREV_API_DURATION_MS))
        # The total_api_duration_ms field can keep growing across renders with output_tokens unchanged (deferred calculation in the CLI).
        # Recompute against the pre-message baseline each time so this refines the same message's estimate; baseline only advances on genuinely new tokens.
        if [ "${DELTA_API_DURATION_MS}" -gt 0 ] && [ "${LAST_OUTPUT_TOKENS}" -gt 0 ]; then
            TOK_PER_SEC=$(awk -v tok="${LAST_OUTPUT_TOKENS}" -v ms="${DELTA_API_DURATION_MS}" 'BEGIN { printf "%.1f", tok/(ms/1000) }')
            if [ "${LAST_OUTPUT_TOKENS}" != "${PREV_OUTPUT_TOKENS}" ]; then
                USED_OUTPUT_TOKENS="${LAST_OUTPUT_TOKENS}"
                BASELINE_API_DURATION_MS="${SESSION_API_DURATION_MS}"
                # Cumulative sum of every new call's tokens, for the session-average figure below.
                CUM_OUTPUT_TOKENS=$((CUM_OUTPUT_TOKENS + LAST_OUTPUT_TOKENS))
            fi
        fi
    else
        BASELINE_API_DURATION_MS="${SESSION_API_DURATION_MS}"
        # First-ever render: no duration delta exists yet, so seed the average's start point but accumulate nothing.
        START_API_DURATION_MS="${SESSION_API_DURATION_MS}"
    fi
    # Write-then-rename so a concurrent reader never sees a torn/partial write.
    TPS_STATE_TMP="${TPS_STATE_FILE}.tmp.$$"
    printf '%s\x01%s\x01%s\x01%s\x01%s\n' "${BASELINE_API_DURATION_MS}" "${TOK_PER_SEC}" "${USED_OUTPUT_TOKENS}" "${CUM_OUTPUT_TOKENS}" "${START_API_DURATION_MS}" > "${TPS_STATE_TMP}"
    mv -f "${TPS_STATE_TMP}" "${TPS_STATE_FILE}"
    [ -n "${TOK_PER_SEC}" ] && TOK_PER_SEC_FMT="~${TOK_PER_SEC} tok/s"

    # Session-average tok/s: total accumulated tokens over total elapsed duration since tracking started, a stabler figure than the per-call estimate above.
    AVG_TOK_PER_SEC=""
    if [ -n "${START_API_DURATION_MS}" ]; then
        AVG_DELTA_MS=$((SESSION_API_DURATION_MS - START_API_DURATION_MS))
        [ "${AVG_DELTA_MS}" -gt 0 ] && [ "${CUM_OUTPUT_TOKENS}" -gt 0 ] && AVG_TOK_PER_SEC=$(awk -v tok="${CUM_OUTPUT_TOKENS}" -v ms="${AVG_DELTA_MS}" 'BEGIN { printf "%.1f", tok/(ms/1000) }')
    fi
    # Only append if the instantaneous figure is actually showing -- never emit a bare "(avg ...)" with nothing in front of it.
    [ "${USE_TOK_PER_SEC_AVG}" = "true" ] && [ -n "${TOK_PER_SEC_FMT}" ] && [ -n "${AVG_TOK_PER_SEC}" ] && TOK_PER_SEC_FMT="${TOK_PER_SEC_FMT} (avg ${AVG_TOK_PER_SEC})"
fi

IFS='-' read -r _ MODEL_FAMILY _ <<< "${MODEL}"
MODEL_LABEL="${MODEL}"
if [ "${USE_MODEL_DISPLAY_NAME}" = "true" ] && [ -n "${MODEL_DISPLAY_NAME}" ]; then
    MODEL_LABEL="${MODEL_DISPLAY_NAME}"
    MODEL_LABEL="${MODEL_LABEL% (*)}" # drop a trailing " (...)" annotation, e.g. "Sonnet 4.6 (1M context)" -> "Sonnet 4.6"
    MODEL_LABEL="${MODEL_LABEL,,}"
    MODEL_LABEL="${MODEL_LABEL// /-}"
fi
MODEL_BRACKET="$(get_sym_pfx MODEL "${MODEL_FAMILY}")${MODEL_LABEL}"
[ -n "${EFFORT_LEVEL}" ] && MODEL_BRACKET="${MODEL_BRACKET} $(get_sym_pfx EFFORT "${EFFORT_LEVEL}")${EFFORT_LEVEL}"
MODEL_BRACKET="${MODEL_BRACKET} $(get_sym_pfx THINKING)${THINKING_LABEL}"
[ "${FAST_MODE}" = "true" ] && MODEL_BRACKET="${MODEL_BRACKET} $(get_sym_pfx FAST)fast"
[ "${USE_OUTPUT_STYLE_HIDE_DEF}" = "true" ] && [ "${OUTPUT_STYLE,,}" = "default" ] && OUTPUT_STYLE=""
[ "${USE_OUTPUT_STYLE}" = "true" ] && [ -n "${OUTPUT_STYLE}" ] && MODEL_BRACKET="${MODEL_BRACKET} $(get_sym_pfx OUTPUT_STYLE)${OUTPUT_STYLE}"

LEFT=""
[ "${USE_VERSION}" = "true" ] && [ -n "${CLAUDE_VERSION}" ] && LEFT="${ORANGE_COLOR}[$(get_sym_pfx AI)${CLAUDE_VERSION}]${NC} "
LEFT="${LEFT}${BLUE_COLOR}$(get_sym_pfx FOLDER)${CURRENT_PATH_URL}${NC}"
[ "${USE_GIT_INFO}" = "true" ] && [ -n "${GIT_INFO}" ] && LEFT="${LEFT} [${GIT_INFO}]"
[ "${USE_AI_CHANGES}" = "true" ] && [ -n "${AI_DIFF_INFO}" ] && LEFT="${LEFT} [${AI_DIFF_INFO}]"
[ "${USE_SESSION_NAME}" = "true" ] && [ -n "${SESSION_NAME_MAYBE_URL}" ] && LEFT="${LEFT} | $(get_sym_pfx LINK)${SESSION_NAME_MAYBE_URL}"

RIGHT=""
RIGHT="${RIGHT}${CYAN_COLOR}[${MODEL_BRACKET}]${NC} ${CONTEXT_BAR_COLOR}$(get_sym_pfx CONTEXT)${CONTEXT_BAR}${NC} ${CONTEXT_PCT_SEGMENT}"
[ "${USE_PROMPT_CACHE}" = "true" ] && [ -n "${PROMPT_CACHE_SEGMENT}" ] && RIGHT="${RIGHT} | ${PROMPT_CACHE_SEGMENT}"
[ "${USE_TOKEN_USAGE}" = "true" ] && RIGHT="${RIGHT} | $(get_sym_pfx TOKENS "${CONTEXT_GRADE}")${TOK_USAGE_FMT} tok usage"
[ "${USE_TOK_PER_SEC}" = "true" ] && [ -n "${TOK_PER_SEC_FMT}" ] && RIGHT="${RIGHT} | $(get_sym_pfx TOK_PER_SEC)${TOK_PER_SEC_FMT}"
[ "${USE_COST}" = "true" ] && RIGHT="${RIGHT} | ${YELLOW_COLOR}$(get_sym_pfx COST)${SESSION_COST_FMT} / $(get_sym_pfx DURATION)${SESSION_DURATION_FMT}${NC}"
[ "${USE_RATE_LIMIT_INFO}" = "true" ] && [ -n "${RATE_LIMIT_SEGMENTS}" ] && RIGHT="${RIGHT} | ${RATE_LIMIT_SEGMENTS}"

LEFT_PLAIN=$(strip_escapes "${LEFT}")
RIGHT_PLAIN=$(strip_escapes "${RIGHT}")

# Calculate max display width required: bash's ${#str} counts characters, not terminal columns -- wide glyphs (most emoji)
# render as 2 columns but count as 1 char. `wc -L` reports real display width instead.
LEFT_WIDTH=$(printf "%s" "${LEFT_PLAIN}" | wc -L)
RIGHT_WIDTH=$(printf "%s" "${RIGHT_PLAIN}" | wc -L)

# Calculate width correction: `wc -L` undercounts VS16 (emoji modifier, UTF-8 "ef b8 8f") by 1 col each.
VS16_WIDTH_CORRECTION=0
[ "${USE_SYMS}" = "true" ] && [ "${USE_FANCY_SYMS}" = "true" ] && VS16_WIDTH_CORRECTION=$(od -An -tx1 -w4096 <<< "${LEFT_PLAIN}${RIGHT_PLAIN}" | grep -o 'ef b8 8f' | wc -l)

MARGIN=4
HOLE_BETWEEN=10
NEEDED=$((LEFT_WIDTH + RIGHT_WIDTH + MARGIN + VS16_WIDTH_CORRECTION))
NEEDED_WITH_HOLE=$((NEEDED + HOLE_BETWEEN))
LEFT_RIGHT_SPLIT="\t"
FORTUNE_SEGMENT=""
if [ "${TERM_WIDTH}" -ge "${NEEDED_WITH_HOLE}" ]; then
    PAD_LEN=$((TERM_WIDTH - NEEDED))
    printf -v GAP "%${PAD_LEN}s" ""
    LEFT_RIGHT_SPLIT="${GAP}"
    # LEFT/RIGHT already fit on one line, so there's room to add a fortune on its own extra line.
    if [ "${USE_FORTUNE_IF_POSSIBLE}" = "true" ] && [ "${USE_MULTILINE}" = "true" ] && [ -n "${SESSION_ID}" ] && command -v fortune &>/dev/null; then
        # Re-roll at most once per FORTUNE_REFRESH_SECONDS -- otherwise it changes on every fast render during active tool use.
        FORTUNE_STATE_FILE="${XDG_RUNTIME_DIR:-/tmp}/claude-fortune-${SESSION_ID}"
        PREV_FORTUNE_EPOCH=""
        PREV_FORTUNE_TEXT=""
        [ -f "${FORTUNE_STATE_FILE}" ] && { IFS=$'\x01' read -r PREV_FORTUNE_EPOCH PREV_FORTUNE_TEXT < "${FORTUNE_STATE_FILE}" || true; }
        [[ "${PREV_FORTUNE_EPOCH}" =~ ^[0-9]+$ ]] || PREV_FORTUNE_EPOCH=""

        FORTUNE_TEXT="${PREV_FORTUNE_TEXT}"
        FORTUNE_EPOCH="${PREV_FORTUNE_EPOCH}"
        if [ -z "${PREV_FORTUNE_EPOCH}" ] || [ "$((NOW_EPOCH - PREV_FORTUNE_EPOCH))" -ge "${FORTUNE_REFRESH_SECONDS}" ]; then
            # || true: don't crash if the fortune modules we ask for aren't installed on this machine.
            NEW_FORTUNE_TEXT=$(fortune -n "${FORTUNE_LENGTH}" -s -a "${FORTUNE_MODULES[@]}" 2>/dev/null | sed ':a;N;$!ba; s/[ \t\n]\+/ /g; s/^ *//; s/ *$//' || true)
            [ -n "${NEW_FORTUNE_TEXT}" ] && FORTUNE_TEXT="${NEW_FORTUNE_TEXT}"
            FORTUNE_EPOCH="${NOW_EPOCH}"
        fi

        FORTUNE_STATE_TMP="${FORTUNE_STATE_FILE}.tmp.$$"
        printf '%s\x01%s\n' "${FORTUNE_EPOCH}" "${FORTUNE_TEXT}" > "${FORTUNE_STATE_TMP}"
        mv -f "${FORTUNE_STATE_TMP}" "${FORTUNE_STATE_FILE}"

        [ -n "${FORTUNE_TEXT}" ] && FORTUNE_SEGMENT="$(get_sym_pfx FORTUNE)${FORTUNE_TEXT}"
    fi
else
    # LEFT/RIGHT already need two lines -- no room left for a third fortune line.
    LEFT_RIGHT_SPLIT="\n"
fi

STATUS_LINE="${LEFT}${LEFT_RIGHT_SPLIT}${RIGHT}"
STATUS_LINE2="${FORTUNE_SEGMENT}"

if [ -n "${STATUS_LINE2}" ]; then
    exec printf "%b\n%b\n" "${STATUS_LINE}" "${STATUS_LINE2}"
else
    exec printf "%b\n" "${STATUS_LINE}"
fi
