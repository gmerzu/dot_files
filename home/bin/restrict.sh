#!/bin/bash

set -eu

USE_MEM_PERCENT_OF_AVAIL="${RESTRICT_MEM_PERCENT_OF_AVAIL:-80}"

USE_MEM_MB=$(awk -v percent="${USE_MEM_PERCENT_OF_AVAIL}" '/^MemAvailable:/ { printf "%d", $2/1024*percent/100 }' /proc/meminfo)

if [ "${USE_MEM_MB}" -lt 64 ]; then
	echo "restrict.sh: only ${USE_MEM_MB}MB available, refusing to run '$*'" >&2
	exit 1
fi

# make us the preferred OOM victim
echo 1000 > /proc/self/oom_score_adj

BACKEND="${RESTRICT_BACKEND:-auto}"

# under systemd only a dedicated scope is safe: the manager stops a whole scope on any OOM inside it
if [ "${BACKEND}" = systemd ] || { [ "${BACKEND}" = auto ] && [ -d /run/systemd/system ] && command -v systemd-run >/dev/null; }; then
	RAND_VALUE="$(dd if=/dev/urandom bs=16 count=1 2>/dev/null | xxd -p -c16)"
	exec systemd-run --quiet --user --scope --unit="run-restrict-${RAND_VALUE}" -p MemoryMax="${USE_MEM_MB}M" -p MemorySwapMax=0 "$@"
fi

try_cgroup() {
	# no systemd -> nobody supervises our cgroup, so a memcg OOM kills only the command
	[ "${BACKEND}" = cgroup ] || { [ "${BACKEND}" = auto ] && [ ! -d /run/systemd/system ]; } || return 1
	[ "$(stat -fc %T /sys/fs/cgroup 2>/dev/null)" = cgroup2fs ] || return 1
	CG_BASE="/sys/fs/cgroup$(sed -n 's/^0:://p' /proc/self/cgroup)"
	CG_BASE="${CG_BASE%/}"; CG_BASE="${CG_BASE%/restrict_hold}"; CG_BASE="${CG_BASE%/restrict_limit}"
	grep -qw memory "${CG_BASE}/cgroup.controllers" 2>/dev/null || return 1
	[ -w "${CG_BASE}/cgroup.procs" ] && [ -w "${CG_BASE}/cgroup.subtree_control" ] || return 1

	HOLD_CG="${CG_BASE}/restrict_hold"
	LIMIT_CG="${CG_BASE}/restrict_limit"

	# "no internal processes" rule: enabling a controller is EBUSY until every proc is evacuated one level down; retried since procs can appear concurrently
	for _ in 1 2 3; do
		grep -qw memory "${CG_BASE}/cgroup.subtree_control" 2>/dev/null && break
		echo "+memory" > "${CG_BASE}/cgroup.subtree_control" 2>/dev/null && break
		mkdir -p "${HOLD_CG}" || return 1
		for pid in $(< "${CG_BASE}/cgroup.procs"); do
			echo "${pid}" > "${HOLD_CG}/cgroup.procs" 2>/dev/null || true
		done
		echo "+memory" > "${CG_BASE}/cgroup.subtree_control" 2>/dev/null && break
	done
	grep -qw memory "${CG_BASE}/cgroup.subtree_control" 2>/dev/null || return 1

	mkdir -p "${LIMIT_CG}" || return 1
	echo "${USE_MEM_MB}M" > "${LIMIT_CG}/memory.max" || return 1
	[ ! -f "${LIMIT_CG}/memory.swap.max" ] || echo 0 > "${LIMIT_CG}/memory.swap.max" || return 1
	echo $$ > "${LIMIT_CG}/cgroup.procs" || return 1
}

# any failed probe falls back to plain rlimit
if try_cgroup; then
	exec "$@"
fi

# RLIMIT_AS: caps address space per process (no RSS), needs nothing from the kernel
ulimit -v $(( USE_MEM_MB * 1024 ))
exec "$@"
