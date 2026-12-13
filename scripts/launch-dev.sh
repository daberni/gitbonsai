#!/bin/zsh
# Builds `GitBonsai Dev.app` and launches it isolated, for checking a change in the real app with a GUI tool (Accessibility tree, screenshots).
# Usage: scripts/launch-dev.sh [--appearance light|dark] [--language en|de] [--default key=value]… [--foreground] [--no-build] [repository]
#   Without a repository it generates a small one: main with a tag, a feature branch merged back and one ahead, and GitHub remotes `origin` (octocat) and `upstream` (github) with remote-tracking branches that are never fetched.
#   The app gets a throwaway home (caches, avatar cache and git configuration live there) and a defaults domain of its own, never the user's: the preferences daemon ignores a changed home, so every launch gets a defaults domain of its own and deletes it afterwards; the copy of the bundle keeps one fixed identifier.
#   It starts in the background, without taking the keyboard focus or showing in front; --foreground brings it to the front.
#   Prints the process id, the repository and the home; `kill <pid>` ends it, and the home is removed when the app quits.
set -euo pipefail

root=${0:A:h:h}
appearance=""
language=""
foreground=0
build=1
defaults=()
repo=""
while (( $# )); do
	case $1 in
		--appearance) appearance=$2; shift 2 ;;
		--language) language=$2; shift 2 ;;
		--default) defaults+=("$2"); shift 2 ;;
		--foreground) foreground=1; shift ;;
		--no-build) build=0; shift ;;
		-*) print -u2 "unknown option $1"; exit 2 ;;
		*) repo=${1:A}; shift ;;
	esac
done

app=$root/.build/app/GitBonsai\ Dev.app
(( build )) && $root/scripts/make-app-bundle.sh >/dev/null

home=$(mktemp -d -t gitbonsai-dev)
cat > $home/.gitconfig <<GITCONFIG
[user]
	name = GitBonsai Dev
	email = dev@example.com
[commit]
	gpgsign = false
GITCONFIG

if [[ -z $repo ]]; then
	repo=$home/garden
	git init -q -b main $repo
	g() { HOME=$home GIT_CONFIG_GLOBAL=$home/.gitconfig git -C $repo "$@" }
	print '# Bonsai' > $repo/README.md
	g add -A && g commit -q -m "Plant the seed" && g tag v0.1
	g checkout -q -b feature/leaves
	print 'struct Leaf {\n\tlet color: String\n}' > $repo/Leaves.swift
	g add -A && g commit -q -m "Grow the first leaves"
	g checkout -q main
	print 'A small tree.' >> $repo/README.md
	g commit -q -am "Describe the tree"
	g merge -q --no-ff -m "Merge feature/leaves" feature/leaves
	g checkout -q feature/leaves
	print 'struct Leaf {\n\tlet color: String  \n\tlet size: Int\n}' > $repo/Leaves.swift
	g commit -q -am "Measure the leaves"
	g checkout -q main
	# Remote-tracking branches set by hand: the remotes show owner pictures and pull requests, and nothing is fetched or pushed.
	g remote add origin https://github.com/octocat/garden.git
	g remote add upstream https://github.com/github/garden.git
	g update-ref refs/remotes/origin/main main
	g update-ref refs/remotes/origin/feature/leaves feature/leaves~1
	g update-ref refs/remotes/upstream/main main~1
	g branch -q --set-upstream-to=origin/main main
	g branch -q --set-upstream-to=origin/feature/leaves feature/leaves
fi

# Launch arguments set preferences for this launch only (NSArgumentDomain); the app ignores `-Key value` pairs when it opens folders.
arguments=($repo)
# AppleInterfaceStyle cannot force light on a system set to dark, so the app's own appearance preference is set instead.
[[ -n $appearance ]] && arguments+=(-appearance $appearance)
[[ -n $language ]] && arguments+=(-AppleLanguages "($language)")
for pair in $defaults; do arguments+=("-${pair%%=*}" "${pair#*=}"); done

# Every launch runs its own copy of the bundle under one fixed identifier, so a GUI tool's access grant holds across launches and checkouts, and each keeps its preferences in a defaults domain of its own, named through GITBONSAI_DEFAULTS_DOMAIN.
bundle_id=app.gitbonsai.dev.check
defaults_domain=$bundle_id.${home:t:e}
copy=$home/GitBonsai\ Check.app
cp -R $app $copy
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" $copy/Contents/Info.plist
# A development certificate keeps the copy's signature the same across builds; without one it is signed ad hoc.
identity=${GITBONSAI_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ {print $2; exit}')}
codesign --force --sign ${identity:--} $copy 2>/dev/null

# GUI tools address the check app by its bundle identifier and so reach only one running copy: a write lock lets one check app run at a time, and further launches wait for it to quit (GITBONSAI_CHECK_WAIT seconds, default 1800).
lock=${TMPDIR:-/tmp/}gitbonsai-check.lock
touch $lock
(
	zmodload zsh/system
	if ! zsystem flock -t ${GITBONSAI_CHECK_WAIT:-1800} $lock; then print timeout >| $home/.lock-state; exit; fi
	print held >| $home/.lock-state
	until [[ -s $home/.pid ]]; do [[ -e $home/.abort ]] && exit; sleep 0.2; done
	app_pid=$(<$home/.pid)
	print $app_pid >| $lock.pid
	while kill -0 $app_pid 2>/dev/null; do sleep 2; done
	# The home and the defaults domain go away with the app; the lock goes with this subshell.
	defaults delete $defaults_domain; rm -f ~/Library/Preferences/$defaults_domain.plist; rm -rf $home
) >/dev/null 2>&1 &!
waited=0
until [[ -s $home/.lock-state ]]; do
	(( waited++ )) || print -u2 "waiting for the running check app to quit (pid $(cat $lock.pid 2>/dev/null))…"
	sleep 0.5
done
[[ $(<$home/.lock-state) == held ]] || { print -u2 "the running check app did not quit in time"; rm -rf $home; exit 1 }

open_options=(-n)
(( foreground )) || open_options+=(-g)
open $open_options --env GITBONSAI_DEFAULTS_DOMAIN=$defaults_domain --env HOME=$home --env CFFIXED_USER_HOME=$home --env GIT_CONFIG_GLOBAL=$home/.gitconfig $copy --args $arguments

# `open` returns before the app is up; its process is the newest one of the bundle.
pid=""
for _ in {1..50}; do
	pid=$(pgrep -n -f "$copy/Contents/MacOS/GitBonsai" || true)
	[[ -n $pid ]] && break
	sleep 0.1
done
[[ -n $pid ]] || { touch $home/.abort; print -u2 "GitBonsai Dev did not start"; exit 1 }
print $pid >| $home/.pid

print "pid:        $pid"
print "repository: $repo"
print "home:       $home"
print "defaults:   $defaults_domain"
print "traces:     /usr/bin/log stream --level debug --predicate 'subsystem == \"app.gitbonsai\"'"
print "quit:       kill $pid"
