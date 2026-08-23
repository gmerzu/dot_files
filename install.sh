#!/usr/bin/env bash
#
# Installs the payload under home/ into $HOME as hard links, mirroring home/'s directory structure.
# Payload configs live under home/ (not the repo root) so that e.g. home/.claude/ is never mistaken by
# Claude Code itself for this repo's own project config when working on the dotfiles repo.
# Hard links (not symlinks) mean editing the file in $HOME edits the repo copy too,
# since both paths point at the same inode -- so this only works when $HOME and the repo live on the same filesystem.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_DIR="${SCRIPT_DIR}/home"
TARGET_DIR="${HOME}"

# Dirs that need non-default permissions when newly created (e.g. Claude Code itself locks ~/.claude to 700).
# Git doesn't track directory modes, so this has to be spelled out here explicitly.
declare -A DIR_PERMS=(
    [".claude"]="700"
)

# Creates a dest directory (and its ancestors) only where missing, applying any mode from DIR_PERMS to a freshly created dir;
# dirs with no entry there just get the system default.
ensure_dir() {
    local rel_dir="$1"

    { [ -z "${rel_dir}" ] || [ "${rel_dir}" = "." ]; } && return 0

    local parent="${rel_dir%/*}"
    [ "${parent}" = "${rel_dir}" ] && parent=""
    ensure_dir "${parent}"

    local dest="${TARGET_DIR}/${rel_dir}"
    [ -d "${dest}" ] && return 0

    mkdir "${dest}"
    echo ">>> created dir: '${rel_dir}'"

    if [ -n "${DIR_PERMS[${rel_dir}]:-}" ]; then
        chmod "${DIR_PERMS[${rel_dir}]}" "${dest}"
        echo ">>> applied permissions ${DIR_PERMS[${rel_dir}]}: '${rel_dir}'"
    fi

    return 0
}

# Links one repo file into $HOME, skipping an already-linked dest and backing up an existing
# dest only when its content actually differs from what's about to be linked in its place.
# If dest is newer, its content is synced back into the repo first (e.g. apps that replace their config wholesale on save).
install_file() {
    local rel_path="$1"
    local src="${SOURCE_DIR}/${rel_path}"
    local dest="${TARGET_DIR}/${rel_path}"

    ensure_dir "$(dirname "${rel_path}")"

    if [ -e "${dest}" ] || [ -L "${dest}" ]; then
        if [ "${dest}" -ef "${src}" ]; then
            echo "--- already linked: '${rel_path}'"
            return 0
        fi

        if cmp -s "${src}" "${dest}"; then
            echo ">>> same content, relinking without backup: '${rel_path}'"
            rm -f "${dest}"
        elif [ "${dest}" -nt "${src}" ]; then
            echo ">>> target is newer, syncing its content back into the repo: '${rel_path}'"
            cp -p "${dest}" "${src}"
            rm -f "${dest}"
        else
            local backup
            backup="${dest}.bak.$(date +%Y%m%d%H%M%S)"
            echo "!!! content differs, backing up existing '${rel_path}' -> '$(basename "${backup}")'"
            mv "${dest}" "${backup}"
        fi
    fi

    ln "${src}" "${dest}"
    echo "+++ linked: '${rel_path}'"

    return 0
}

while IFS= read -r -d '' rel_path; do
    install_file "${rel_path}"
done < <(git -C "${SOURCE_DIR}" ls-files -z)

exit 0
