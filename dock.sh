#!/usr/bin/env bash
# MB - Claude code container environment
# Used with Podman on Ubuntu Linux
#
# Usage: ./dock.sh [options] [-- docker run arguments...]
#   --build              rebuild the image (and remove the old container)
#   --recreate           remove the container and create it again (options
#                        below only apply when the container is created)
#   --ro HOST:CONTAINER  mount a host folder read-only (repeatable), e.g.
#                        --ro /mnt/windows/Music/Projects:/music
#   --mount HOST:CONTAINER
#                        mount a host folder read-write (repeatable)
#   -h, --help           this help
# Arguments after `--` go to `docker run` as they are (only when creating).
# Folders this machine always mounts go in ~/.mb-sound-mounts, a line each
# (read when a container is created; # starts a comment):
#   ~/devel/my-notes   /notes     rw
#   "~/My Samples"     /samples   ro
# --ro and --mount add to them, or replace the line with the same container path.
# Containers run in Mountain Time (TZ=America/Denver); switch an existing one
# without recreating it: ln -sfn /usr/share/zoneinfo/America/Denver /etc/localtime && echo America/Denver > /etc/timezone
# CPU weight: a new container is created with --cpu-shares $CPU_SHARES (default
# 256, a quarter of the normal 1024; CPU_SHARES=0 leaves it out): the weight
# of the container's cgroup when CPUs are contended; it limits nothing while
# CPUs are idle.  An existing container takes it without being recreated:
#   podman update --cpu-shares 256 mb-sound
# A cgroup's weight only counts against its SIBLINGS.  A rootless Podman
# container usually sits in the user manager's user.slice, beside other
# containers, while desktop programs (a console playing live audio) sit in
# app.slice and the sound server in session.slice, so the container's own
# weight ranks it among containers only; the slice's weight is what ranks
# containers against the desktop.  See where things are with `systemd-cgls`
# or `cat /proc/PID/cgroup`, and lower every rootless container at once with
#   systemctl --user set-property user.slice CPUWeight=20
# (kept across logins; `systemctl --user revert user.slice` undoes it).  This
# script never changes the slice: that reaches beyond this container.

APPNAME=mb-sound

set -eu

# Claude Code's config is split in two so two machines can share one repo
# (e.g. the Mac's checkout, sshfs-mounted on Linux):
# - LOCAL_CLAUDE (per machine, never shared): credentials, .claude.json,
#   sessions, daemon sockets and PIDs, history, transcripts, caches.  Mounted
#   at /claude, which is CLAUDE_CONFIG_DIR in the container.
# - SHARED_CLAUDE (in the repo, gitignored): memory, skills, plans, rules,
#   commands, agents, output-styles, and workflows, bind-mounted over those
#   folders inside /claude.  Directories only (single files like
#   settings.json, keybindings.json, and the user CLAUDE.md stay per machine;
#   put shared personal instructions in rules/ instead).  plugins/ stays per
#   machine too: it holds install caches and paths.
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
LOCAL_CLAUDE="${LOCAL_CLAUDE:-$HOME/.mb-sound-claude}"
SHARED_CLAUDE="${SHARED_CLAUDE:-$REPO_DIR/.claude-shared}"
SHARED_DIRS="memory:projects/-mb-sound/memory skills:skills plans:plans rules:rules commands:commands agents:agents output-styles:output-styles workflows:workflows"
# GitHub CLI config (gh's login token and settings), per machine and never
# shared, like LOCAL_CLAUDE: mounted at /gh, which is GH_CONFIG_DIR in the
# container.  It used to live in the repo's gitignored .gh-user (visible to
# every machine sharing the repo); a new LOCAL_GH starts as a copy of it.
LOCAL_GH="${LOCAL_GH:-$HOME/.mb-sound-gh}"

# Folders of this machine to mount besides the ones above, read whenever a
# container is created; no file is fine.  Columns with spaces or tabs between
# them, quotes around a path with spaces (the help at the top has an example).
LOCAL_MOUNTS="${LOCAL_MOUNTS:-$HOME/.mb-sound-mounts}"

usage()
{
	sed -n '4,19p' "$0" | sed 's/^# \{0,1\}//'
}

build=0
recreate=0
extra_mounts=()
run_args=()
while [[ $# -gt 0 ]]; do
	case "$1" in
		--build) build=1 ;;
		--recreate) recreate=1 ;;
		--ro|--mount)
			if [[ $# -lt 2 || "$2" != *:* ]]; then
				echo "$1 needs HOST:CONTAINER"
				exit 1
			fi
			[[ "$1" = --ro ]] && extra_mounts+=("$2:ro") || extra_mounts+=("$2")
			shift ;;
		--ro=*) extra_mounts+=("${1#--ro=}:ro") ;;
		--mount=*) extra_mounts+=("${1#--mount=}") ;;
		--) shift; run_args=("$@"); break ;;
		-h|--help) usage; exit 0 ;;
		*) echo "Unknown option: $1"; echo; usage; exit 1 ;;
	esac
	shift
done

trap echo EXIT

hl()
{
	msg="$*"
	printf "\n\033[1;33m%s\n" "$msg"
	printf "=%.0s" `seq 1 ${#msg}`
	printf "\033[0m\n\n"
}

# True if the container is running, or with -a, if it exists at all.
exists()
{
	docker ps "$@" --format '{{.Names}}' 2>/dev/null | grep -qx "$APPNAME"
}

# Prints a string without the quotes around it, if there are any.
unquote()
{
	if [[ "$1" = [\"\']* ]]; then
		printf '%s' "${1:1:${#1}-2}"
	else
		printf '%s' "$1"
	fi
}

# Prints HOST:CONTAINER:MODE for each line of $LOCAL_MOUNTS that isn't replaced
# by a command line option.
listed_mounts()
{
	local line host ctr mode spec number=0
	local path="(\"[^\"]*\"|'[^']*'|[^[:space:]\"']+)"
	local format="^${path}[[:space:]]+${path}[[:space:]]+(ro|rw)([[:space:]]+#.*)?\$"
	[[ -f "$LOCAL_MOUNTS" ]] || return 0
	while read -r line || [[ -n "$line" ]]; do
		number=$((number + 1))
		host='' ctr='' mode=''
		[[ -z "$line" || "$line" = \#* ]] && continue
		if [[ "$line" =~ $format ]]; then
			host="$(unquote "${BASH_REMATCH[1]}")"
			ctr="$(unquote "${BASH_REMATCH[2]}")"
			mode="${BASH_REMATCH[3]}"
		fi
		# Colons separate the parts of a mount, so they can't be in a path
		if [[ "$host" != [/~]* || "$ctr" != /* || "$host$ctr" = *:* ]]; then
			echo "$LOCAL_MOUNTS line $number should be: HOST_FOLDER CONTAINER_PATH ro|rw" >&2
			echo "(with quotes around paths that have spaces, and no colons)" >&2
			return 1
		fi
		for spec in ${extra_mounts[@]+"${extra_mounts[@]}"}; do
			spec="${spec#*:}"
			spec="${spec%%:*}"
			[[ "${spec%/}" = "${ctr%/}" ]] && continue 2
		done
		echo "${host/#\~/$HOME}:$ctr:$mode"
	done < "$LOCAL_MOUNTS"
}

stop()
{
	echo "$*  Nothing was changed."
	exit 1
}

# True if Claude Code has conversations for a project, whose folder is named
# after its path in the container (-app, -mb-sound).
conversations()
{
	compgen -G "$LOCAL_CLAUDE/projects/$1/*.jsonl" > /dev/null
}

# The repo was at /app in the container before.  A container and Claude's
# folder that don't agree would start Claude without its conversations, and
# without saying so.  Looked at while the old container is still there.
if [[ $build = 1 || $recreate = 1 ]] || ! exists -a; then
	if conversations -app; then
		stop "$LOCAL_CLAUDE/projects/-app has conversations from when the repo was at /app.  With the container stopped, move them with rename_app.rb (in the shared notes, scripts/rename-app), not by hand."
	fi
	# An image from before has a copy of the repo at /app and starts there.
	if [[ $build = 0 && "$(docker image inspect --format '{{.Config.WorkingDir}}' "$APPNAME" 2>/dev/null)" != /mb-sound ]]; then
		stop "There is no image with the repo at /mb-sound yet: add --build."
	fi
else
	at="$(docker inspect --format '{{.Config.WorkingDir}}' "$APPNAME" 2>/dev/null || true)"
	if [[ "$at" = /app ]] && conversations -mb-sound && ! conversations -app; then
		stop "This container has the repo at /app, and Claude's conversations have moved to /mb-sound's folder.  Make a new one with --build, or move them back with rename_app.rb --undo."
	elif [[ "$at" = /mb-sound ]] && conversations -app && ! conversations -mb-sound; then
		stop "This container has the repo at /mb-sound, and Claude's conversations are still in /app's folder.  Stop it and move them with rename_app.rb."
	fi
fi

# Checks the folders to mount before anything is built or removed: what
# `docker run` would refuse, it refuses after the old container is gone.  A
# missing folder would be created empty, and a disk that isn't mounted looks
# empty.  Leaves HOST:CONTAINER:MODE for each in all_mounts.
if [[ $build = 1 || $recreate = 1 ]] || ! exists -a; then
	all_mounts=()
	taken=" /mb-sound /app /claude /gh "
	for pair in $SHARED_DIRS; do taken="$taken/claude/${pair#*:} "; done
	read_only=()
	listed="$(listed_mounts)" || exit 1
	while IFS= read -r spec; do
		[[ -n "$spec" ]] || continue
		IFS=: read -r src ctr mode rest <<< "$spec"
		ctr="${ctr%/}"
		mode="${mode:-rw}"
		if [[ -z "$src" || "$ctr" != /* || -n "$rest" || "$ctr/" = *//* || "$ctr/" = */./* || "$ctr/" = */../* ]]; then
			stop "$spec should be HOST_FOLDER:/CONTAINER/PATH."
		fi
		[[ -d "$src" ]] || stop "$src is not a directory (is the disk mounted?)."
		[[ -r "$src" && -x "$src" ]] || stop "$src can't be read by this user."
		src="$(cd "$src" && pwd)" # (docker takes a relative one for a volume's name)
		if [[ -z "$(ls -A "$src")" ]]; then
			[[ "$mode" = ro ]] && stop "$src is empty (is the disk mounted?)."
			echo "Note: $src is empty."
		fi
		[[ "$taken" != *" $ctr "* ]] || stop "$ctr in the container is taken: mount $src somewhere else."
		for arg in ${run_args[@]+"${run_args[@]}"}; do
			[[ "$arg:" != *":$ctr:"* && "$arg:" != *":$ctr/:"* ]] || stop "$ctr is also in the arguments after --: give it once."
		done
		taken="$taken$ctr "
		[[ "$mode" = ro ]] && read_only+=("$ctr")
		all_mounts+=("$src:$ctr:$mode")
	done <<< "$(printf '%s\n' ${extra_mounts[@]+"${extra_mounts[@]}"}; echo "$listed")"

	# (no mount point can be made inside a read-only folder)
	for spec in ${all_mounts[@]+"${all_mounts[@]}"}; do
		ctr="${spec#*:}"
		for over in ${read_only[@]+"${read_only[@]}"}; do
			[[ "${ctr%%:*}" != "$over"/* ]] || stop "${ctr%%:*} is inside $over, which is read-only: mount it somewhere else."
		done
	done
fi

if [[ $build = 1 ]]; then
	hl "Building"
	# (from the repo, not the current directory: run from elsewhere, `.` built
	# the wrong context; mb-landscape's note, 2026-11-04)
	docker build "$REPO_DIR" -f "$REPO_DIR/Dockerfile" -t $APPNAME \
		--build-arg GIT_USER_NAME="$(git -C "$REPO_DIR" config user.name || true)" \
		--build-arg GIT_USER_EMAIL="$(git -C "$REPO_DIR" config user.email || true)"
	recreate=1
fi

if [[ $recreate = 1 ]] && docker ps -a 2>&1 | grep -q $APPNAME; then
	hl "Removing old container"
	docker rm -f $APPNAME
fi

if docker ps -a 2>&1 | grep -q $APPNAME && [[ ${#extra_mounts[@]} -gt 0 || ${#run_args[@]} -gt 0 ]]; then
	echo "The container exists, so --ro/--mount/-- arguments don't apply; add --recreate."
	exit 1
fi

if docker ps 2>&1 | grep -q $APPNAME; then
	hl "Attaching"
	docker exec -it $APPNAME /bin/bash

elif docker ps -a 2>&1 | grep -q $APPNAME; then
	hl "Resuming"
	docker restart $APPNAME
	docker attach $APPNAME

else
	hl "Creating"

	if [[ -d "$REPO_DIR/.claude-user" && ! -e "$LOCAL_CLAUDE" ]]; then
		echo "Found the old $REPO_DIR/.claude-user but no $LOCAL_CLAUDE."
		echo "Move its shared folders into $SHARED_CLAUDE and the rest to"
		echo "$LOCAL_CLAUDE first (see the comment at the top of dock.sh)."
		exit 1
	fi

	if [[ ! -e "$LOCAL_GH" ]]; then
		if [[ -d "$REPO_DIR/.gh-user" ]]; then
			echo "Copying $REPO_DIR/.gh-user to $LOCAL_GH (gh's config is per machine now;"
			echo "delete the old folder once every machine has its own copy)."
			cp -a "$REPO_DIR/.gh-user" "$LOCAL_GH"
		else
			mkdir -p "$LOCAL_GH"
		fi
		chmod 700 "$LOCAL_GH"
	fi

	# Create the mount points ourselves so they belong to this user, not
	# root.  Nested bind mounts: the shared folders cover their mount points
	# inside the local config.
	mounts=(-v "$REPO_DIR":/mb-sound -v "$LOCAL_CLAUDE":/claude -v "$LOCAL_GH":/gh)
	for pair in $SHARED_DIRS; do
		src="$SHARED_CLAUDE/${pair%%:*}"
		dst="${pair#*:}"
		mkdir -p "$src" "$LOCAL_CLAUDE/$dst"
		mounts+=(-v "$src":"/claude/$dst")
	done
	# (looked at above, before anything was removed)
	for spec in ${all_mounts[@]+"${all_mounts[@]}"}; do
		echo "Mounting $spec"
		mounts+=(-v "$spec")
	done

	# --shm-size: every JACK2 server maps ~40 MB of /dev/shm, and Docker's
	# default 64 MB holds only one, so a second dummy server (another
	# session's specs, a benchmark) died with SIGBUS (2026-10-14).  Applies
	# when the container is created; an existing container keeps its size.
	# --cap-add SYS_NICE: lets the render and latency probe threads get
	# SCHED_FIFO/nice priority (maintainer's OK, 2026-10-25); also only for
	# new containers.
	# --cpu-shares: the container's CPU weight against everything else on the
	# machine (the maintainer, 2026-12-06: test suites and agents in the
	# container caused dropouts in his live audio on the same desktop).  It
	# is the cgroup's cpu.weight: a share under contention among sibling
	# cgroups (see the header: usually other containers, not the desktop's
	# programs), not a cap and not a latency guarantee (the test runner
	# also leaves cores free).
	# Rootless Podman can only set it when systemd delegates the cpu
	# controller to the user; without that `run` would fail, so it is left
	# out with a note saying how to turn it on.
	cpu_args=()
	cpu_shares="${CPU_SHARES:-256}"
	if [[ "$cpu_shares" != 0 ]]; then
		delegated="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/cgroup.controllers"
		if [[ "$(uname)" != Linux || "$(id -u)" = 0 ]] || { [[ -r "$delegated" ]] && grep -qw cpu "$delegated"; }; then
			cpu_args=(--cpu-shares "$cpu_shares")
		else
			echo "Note: the cpu cgroup controller isn't delegated to this user, so the container"
			echo "keeps the normal CPU weight.  To delegate it (once, as root), then log in again:"
			echo "  mkdir -p /etc/systemd/system/user@.service.d"
			echo "  printf '[Service]\nDelegate=cpu cpuset io memory pids\n' > /etc/systemd/system/user@.service.d/delegate.conf"
			echo "  systemctl daemon-reload"
		fi
	fi

	# -p 127.0.0.1:3000:3000: a port for a future web interface, reachable
	# from this machine only (the maintainer, 2026-11-04); never mount the
	# Docker or Podman socket into the container.
	docker run --name $APPNAME -it -p 127.0.0.1:3000:3000 \
		--shm-size=512m \
		--cap-add SYS_NICE \
		${cpu_args[@]+"${cpu_args[@]}"} \
		"${mounts[@]}" \
		-e CLAUDE_CONFIG_DIR=/claude \
		-e GH_CONFIG_DIR=/gh \
		-e TZ=America/Denver \
		-e MB_SOUND_GOLDEN_DIR=/mb-sound/workbench/data/sound-design/sound-guards \
		${run_args[@]+"${run_args[@]}"} \
		$APPNAME /bin/bash
fi
