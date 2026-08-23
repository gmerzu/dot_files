#!/bin/bash

set -eu

THIS_SCRIPT_DIR="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"

# Claude Code's own built-in notification channel (iTerm2/Kitty/Ghostty) already sends a real desktop
# notification via each terminal's own escape-sequence protocol. Skip ours on those terminals to avoid
# a duplicate popup.
is_native_channel_active() {
    # preferredNotifChannel lives in settings.json on current versions, but older versions stored it
    # in ~/.claude.json instead, so check both and prefer the current one (settings.json, listed last)
    # when both are set.
    local preferred_channel
    preferred_channel=$(jq -rn '[inputs.preferredNotifChannel] | map(select(. != null)) | (last // "auto")' \
        "${HOME}/.claude.json" "${HOME}/.claude/settings.json" 2>/dev/null || echo "auto")

    # A confirmed VTE/GNOME terminal proves the native channel CANNOT work here, no matter what
    # preferredNotifChannel claims (e.g. a "kitty" setting copied from other dotfiles while actually
    # running in GNOME Terminal) -- terminal reality overrides configuration.
    [ -n "${VTE_VERSION:-}" ] && return 1

    case "${preferred_channel}" in
        iterm2|iterm2_with_bell|kitty|ghostty)
            return 0
            ;;
        auto)
            if [ "${TERM_PROGRAM:-}" = "iTerm.app" ] || [ "${TERM_PROGRAM:-}" = "kitty" ] || [ "${TERM_PROGRAM:-}" = "ghostty" ] || [ -n "${KITTY_WINDOW_ID:-}" ]; then
                return 0
            fi
            ;;
    esac
    return 1
}

is_native_channel_active && exit 0

# Claude Code feeds the Notification hook payload (message, title, ...) on stdin.
INPUT=$(cat)
TRANSCRIPT_PATH=$(echo "${INPUT}" | jq -r '.transcript_path // empty')

IDLE_THRESHOLD_MS=300000 # only a candidate for suppression if input happened within this many ms

# Suppress the popup only when the user is both recently active AND actually looking at the exact
# GNOME Terminal window running this session -- not just any terminal, and not just an idle desktop.
# Needs the "Window Calls" GNOME Shell extension (window-calls@domandoman.xyz) for window/focus info (org.gnome.Shell.Extensions.Windows);
# works on both X11 and Wayland (unlike xprintidle, which is X11-only).
# Fails open (never suppresses) whenever any of this can't be determined -- a missed popup is worse than an occasional unwanted one.
should_suppress_notification() {
    local transcript_path="$1"

    # || true: don't crash if Mutter's IdleMonitor isn't available (e.g. not running GNOME).
    local idle_ms
    idle_ms=$(gdbus call --session \
        --dest org.gnome.Mutter.IdleMonitor \
        --object-path /org/gnome/Mutter/IdleMonitor/Core \
        --method org.gnome.Mutter.IdleMonitor.GetIdletime 2>/dev/null | sed -E 's/.*uint64 ([0-9]+).*/\1/' || true)
    [[ "${idle_ms}" =~ ^[0-9]+$ ]] || idle_ms=""
    [ -z "${idle_ms}" ] && return 1
    [ "${idle_ms}" -ge "${IDLE_THRESHOLD_MS}" ] && return 1

    # || true: don't crash if the Window Calls extension isn't installed/enabled.
    local win_list
    win_list=$(gdbus call --session \
        --dest org.gnome.Shell \
        --object-path /org/gnome/Shell/Extensions/Windows \
        --method org.gnome.Shell.Extensions.Windows.List 2>/dev/null | sed -E "s/^\('//; s/',\)\$//" | sed 's/\\"/"/g' || true)
    [ -z "${win_list}" ] && return 1

    # Single jq call for both fields -- \x01-delimited, not tab: read collapses/trims tab as IFS whitespace.
    local focused_wm_class focused_title
    IFS=$'\x01' read -r focused_wm_class focused_title < <(jq -r '[.[] | select(.focus==true)][0] | [.wm_class, .title] | @tsv' <<< "${win_list}" 2>/dev/null | tr '\t' $'\x01')
    [ "${focused_wm_class}" != "gnome-terminal-server" ] && return 1

    # Prefer an exact match against this session's own title -- custom-title wins over ai-title,
    # same priority Claude Code itself uses when it sets the terminal title.
    # reduce/inputs walks the transcript once, keeping the LATEST value of each type seen (in case
    # of multiple renames or title regenerations), then custom-title wins over ai-title if both exist.
    local default_claude_title="Claude Code"
    local session_title=""
    if [ -f "${transcript_path}" ]; then
        session_title=$(jq -n -r '
            reduce inputs as $e ({custom: null, ai: null};
                if $e.type=="custom-title" then .custom=$e.customTitle
                elif $e.type=="ai-title" then .ai=$e.aiTitle
                else . end)
            | (.custom // .ai // empty)
        ' "${transcript_path}" 2>/dev/null)
    fi
    # No title generated yet for this session (still very early in its life) -- fall back to a coarser check:
    # any Claude Code window still showing the default, not-yet-titled state is close enough.
    [ -z "${session_title}" ] && session_title="${default_claude_title}"

    if [[ "${focused_title}" == *"${session_title}"* ]]; then
        return 0
    else
        return 1
    fi
}

should_suppress_notification "${TRANSCRIPT_PATH}" && exit 0

# Notification IDs only live for the current notification-daemon session (reset on logout/reboot),
# so this state belongs in the runtime dir, not ~/.claude.
STATE_FILE="${XDG_RUNTIME_DIR:-/tmp}/claude-notify-last-id"

REPLACES_ID=$(cat "${STATE_FILE}" 2>/dev/null || echo 0)
[[ "${REPLACES_ID}" =~ ^[0-9]+$ ]] || REPLACES_ID=0

APP_NAME="Claude Code"
ICON="${THIS_SCRIPT_DIR}/notify_icon.png"
TITLE=$(echo "${INPUT}" | jq -r '.title // "Claude Code"')
BODY=$(echo "${INPUT}" | jq -r '.message // "Claude Code needs your attention"')
ACTIONS="[]"
HINTS="{}"
EXPIRE_TIMEOUT_MS=5000

REPLY=$(gdbus call --session \
    --dest org.freedesktop.Notifications \
    --object-path /org/freedesktop/Notifications \
    --method org.freedesktop.Notifications.Notify \
    "${APP_NAME}" "${REPLACES_ID}" "${ICON}" "${TITLE}" "${BODY}" "${ACTIONS}" "${HINTS}" "${EXPIRE_TIMEOUT_MS}" 2>/dev/null) || exit 0

NEW_ID=$(echo "${REPLY}" | sed -E 's/.*uint32 ([0-9]+).*/\1/')
if [[ "${NEW_ID}" =~ ^[0-9]+$ ]]; then
    # Write-then-rename so a concurrent reader never sees a torn/partial write.
    STATE_TMP="${STATE_FILE}.tmp.$$"
    echo "${NEW_ID}" > "${STATE_TMP}"
    mv -f "${STATE_TMP}" "${STATE_FILE}"
fi

exit 0
