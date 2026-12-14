#!/usr/bin/env bash
#
# End-to-end tests for install.sh.
#
# Every test runs against a throwaway home under $TMPDIR. Nothing here touches
# the real $HOME -- that is what DOTFILES_TARGET is for, and it is why the
# installer suppresses every machine-level step (Homebrew, macOS defaults,
# agent skills) as soon as the target is not your home directory.
#
#   ./test/install-test.sh
#
# Exit status is 0 only if every check passed.

set -uo pipefail

REPO=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
PASS=0
FAIL=0
HOMES=""

ok()    { PASS=$((PASS + 1)); printf '  ok   %s\n' "$1"; }
bad()   { FAIL=$((FAIL + 1)); printf '  FAIL %s\n' "$1"; }
group() { printf '\n%s\n' "$1"; }

# assert "description" cmd...   -- passes when cmd succeeds
# refute "description" cmd...   -- passes when cmd fails
assert() { local d=$1; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }
refute() { local d=$1; shift; if "$@"; then bad "$d"; else ok "$d"; fi; }

real_dir()   { [ -d "$1" ] && [ ! -L "$1" ]; }
dangling()   { [ -L "$1" ] && [ ! -e "$1" ]; }
relative_link() { local t; t=$(readlink "$1") && case "$t" in /*) return 1 ;; *) return 0 ;; esac; }
same()       { [ "$1" = "$2" ]; }
grep_out()   { printf '%s' "$2" | grep -q -- "$1"; }
entry_count() { [ "$(find "$1" ! -type d | wc -l | tr -d ' ')" = "$2" ]; }

newhome() {
  local d
  d=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-test.XXXXXX")
  HOMES="$HOMES $d"
  printf '%s\n' "$d"
}

STALE_SRC=""
CLAUDE_SRC=""
cleanup() {
  local d
  [ -n "$STALE_SRC" ] && rm -f "$STALE_SRC"
  [ -n "$CLAUDE_SRC" ] && rm -f "$CLAUDE_SRC"
  for d in $HOMES; do
    case "$d" in
      "$HOME"|"$HOME"/*|/|'') printf 'refusing to clean %s\n' "$d" >&2 ;;
      *) rm -rf "$d" ;;
    esac
  done
}
trap cleanup EXIT

# mode, size, mtime -- BSD and GNU stat spell this differently.
statline() {
  if stat -c '%a %s %Y' "$1" >/dev/null 2>&1; then
    stat -c '%a %s %Y' "$1"
  else
    stat -f '%Lp %z %m' "$1"
  fi
}

# A fingerprint of a tree, used to prove that a run changed nothing.
snapshot() {
  local root=$1 p
  find "$root" -mindepth 1 | sort | while IFS= read -r p; do
    printf '%s|%s|%s\n' "$(statline "$p")" "$(readlink "$p" 2>/dev/null || printf -- '-')" "${p#"$root"}"
  done
}

install_into() {
  local target=$1
  shift
  DOTFILES_TARGET="$target" "$REPO/install.sh" "$@"
}

# Same, with all output swallowed: used when only the exit status matters.
install_quietly() {
  install_into "$@" >/dev/null 2>&1
}

install_linux() {
  local target=$1
  shift
  DOTFILES_PLATFORM=linux DOTFILES_TARGET="$target" "$REPO/install.sh" "$@" >/dev/null 2>&1
}

shellcheck_all() {
  (cd "$REPO" && shellcheck -x install.sh upgrade.sh macos/defaults.sh \
      lib/common.sh lib/packages.sh lib/stow.sh lib/skills.sh test/install-test.sh)
}

# ---------------------------------------------------------------------------

group "Guardrails"
assert "the real HOME is never the target" [ -z "${DOTFILES_TARGET:-}" ]

group "Package discovery and the platform map"
darwin_list=$(DOTFILES_PLATFORM=darwin "$REPO/install.sh" --list)
linux_list=$(DOTFILES_PLATFORM=linux "$REPO/install.sh" --list)
assert "starship is discovered (the old hardcoded list missed it)" grep_out '^starship$' "$darwin_list"
assert "macOS keeps hammerspoon" grep_out '^hammerspoon$' "$darwin_list"
refute "Linux skips hammerspoon" grep_out '^hammerspoon$' "$linux_list"
refute "Linux skips karabiner"   grep_out '^karabiner$' "$linux_list"
assert "Linux gets espanso (supported since 2.3.0)" grep_out '^espanso$' "$linux_list"
assert "Linux gets ghostty (its config schema is platform-independent)" \
  grep_out '^ghostty$' "$linux_list"
assert "Linux still gets fish"   grep_out '^fish$' "$linux_list"

group "Clean install"
h1=$(newhome)
assert "install exits 0" install_into "$h1" -q
assert "the atuin config is a symlink" [ -L "$h1/.config/atuin/config.toml" ]
assert "starship is linked" [ -L "$h1/.config/starship.toml" ]
assert "Ghostty bootstraps PATH before resolving fish" \
  grep -qxF 'command = /bin/sh -l -c "exec fish -l"' "$h1/.config/ghostty/config"
assert "Ghostty forces fish integration through its shell wrapper" \
  grep -qxF 'shell-integration = fish' "$h1/.config/ghostty/config"
assert "links are relative, so stow owns them" relative_link "$h1/.config/atuin/config.toml"
assert "--no-folding: ~/.config is a real directory, not a link into the repo" real_dir "$h1/.config"
assert "fish's tracked conf.d fragments are linked" [ -L "$h1/.config/fish/conf.d/10-path.fish" ]
refute "fish's config.fish is machine-owned, not stowed" [ -e "$h1/.config/fish/config.fish" ]
refute "fish's config.fish is not even a dangling symlink" [ -L "$h1/.config/fish/config.fish" ]
assert "the Claude settings template is linked" [ -L "$h1/.claude/settings.json.example" ]
refute "the live Claude settings are never a symlink into the repo" [ -L "$h1/.claude/settings.json" ]
assert "the live Claude settings are a real file" [ -f "$h1/.claude/settings.json" ]
assert "seeded byte-for-byte from the template" \
  cmp -s "$h1/.claude/settings.json" "$h1/.claude/settings.json.example"
assert "git-by-date lands in ~/bin, which is on PATH" [ -L "$h1/bin/git-by-date" ]
assert "rclone-cron.sh lands in ~/bin too" [ -L "$h1/bin/rclone-cron.sh" ]
refute "nothing is installed into ~/.bin any more" [ -e "$h1/.bin" ]

assert "git's tracked config stows to .gitconfig.global" [ -L "$h1/.gitconfig.global" ]
refute "the home .gitconfig itself is never a symlink" [ -L "$h1/.gitconfig" ]
assert "the home .gitconfig is a real generated file" [ -f "$h1/.gitconfig" ]
assert "the home .gitconfig includes .gitconfig.global" grep -qxF "$(printf '\tpath = ~/.gitconfig.global')" "$h1/.gitconfig"
assert "bash's tracked config stows to .bashrc.tracked" [ -L "$h1/.bashrc.tracked" ]
assert "bash's tracked login config stows to .bash_profile.tracked" [ -L "$h1/.bash_profile.tracked" ]
refute "the home .bashrc itself is never a symlink" [ -L "$h1/.bashrc" ]
assert "the home .bashrc is a real generated stub" [ -f "$h1/.bashrc" ]
assert "the home .bashrc sources .bashrc.tracked" grep -qF '.bashrc.tracked' "$h1/.bashrc"
assert "the home .bash_profile sources .bash_profile.tracked" grep -qF '.bash_profile.tracked' "$h1/.bash_profile"
assert "home's tracked profile stows to .profile.tracked" [ -L "$h1/.profile.tracked" ]
refute "the home .profile itself is never a symlink" [ -L "$h1/.profile" ]
assert "the home .profile sources .profile.tracked" grep -qF '.profile.tracked' "$h1/.profile"
assert "zsh's tracked environment stows to .zshenv.tracked" [ -L "$h1/.zshenv.tracked" ]
refute "the home .zshenv itself is never a symlink" [ -L "$h1/.zshenv" ]
assert "the home .zshenv sources .zshenv.tracked" grep -qF '.zshenv.tracked' "$h1/.zshenv"

group "Idempotency"
before=$(snapshot "$h1")
assert "second run exits 0" install_into "$h1" -q
assert "second run leaves the tree byte-identical" same "$before" "$(snapshot "$h1")"

group "Conflicts are refused by default"
h2=$(newhome)
install_into "$h2" -q
rm "$h2/.config/atuin/config.toml"
printf '## generated by atuin\n' >"$h2/.config/atuin/config.toml"          # (a) plain file
rm "$h2/.ripgreprc"; mkdir "$h2/.ripgreprc"; touch "$h2/.ripgreprc/junk"   # (b) directory
rm "$h2/.gitconfig.global"; ln -s /etc/hosts "$h2/.gitconfig.global"       # (c) foreign symlink
rm "$h2/.inputrc"; ln -s "$REPO/home/.inputrc" "$h2/.inputrc"              # (d) absolute link
rm -r "$h2/.config/mise"; printf 'x\n' >"$h2/.config/mise"                 # (e) file where a dir goes
before=$(snapshot "$h2")
out=$(install_into "$h2" 2>&1)
refute "install refuses and exits non-zero" install_quietly "$h2"
assert "a refused install changes nothing at all" same "$before" "$(snapshot "$h2")"
assert "names the Atuin file"                 grep_out '.config/atuin/config.toml' "$out"
assert "names the directory"                  grep_out '.ripgreprc' "$out"
assert "names the foreign symlink"            grep_out '.gitconfig.global' "$out"
assert "names the absolute symlink"           grep_out '.inputrc' "$out"
assert "names the file blocking a directory"  grep_out '.config/mise' "$out"
assert "says what to do about it"             grep_out '\-\-takeover' "$out"

group "Dry run"
before=$(snapshot "$h2")
assert "dry run with --takeover exits 0" install_into "$h2" --dry-run --takeover -q
assert "dry run changes nothing" same "$before" "$(snapshot "$h2")"

group "Takeover"
assert "takeover exits 0" install_into "$h2" --takeover -q
assert "the atuin config is linked again"        [ -L "$h2/.config/atuin/config.toml" ]
assert "the directory was replaced by a link"    [ -L "$h2/.ripgreprc" ]
assert "the foreign symlink was replaced"        [ -L "$h2/.gitconfig.global" ]
assert "the absolute symlink was replaced"       relative_link "$h2/.inputrc"
assert "the blocked directory exists again"      real_dir "$h2/.config/mise"
backup=$(find "$h2/.dotfiles-backup" -mindepth 1 -maxdepth 1 -type d | head -1)
assert "the Atuin file is in the backup, path preserved" [ -f "$backup/.config/atuin/config.toml" ]
assert "with its contents intact" grep -q 'generated by atuin' "$backup/.config/atuin/config.toml"
assert "the directory was backed up whole"  [ -f "$backup/.ripgreprc/junk" ]
assert "the foreign symlink was backed up"  [ -L "$backup/.gitconfig.global" ]
assert "exactly the five conflicting paths were backed up, nothing else" entry_count "$backup" 5
before=$(snapshot "$h2")
install_into "$h2" -q
assert "post-takeover rerun is still a no-op" same "$before" "$(snapshot "$h2")"

group "A tree the old installer folded into the repository"
h3=$(newhome)
stow --dir "$REPO" --target "$h3" --dotfiles atuin home   # stow's default: folding
assert "setup: ~/.config is a fold into the repo" [ -L "$h3/.config" ]
assert "install over a folded tree exits 0" install_into "$h3" -q
assert "the fold was unfolded into a real directory" real_dir "$h3/.config"
assert "repository content was not moved out of the repo" [ -f "$REPO/atuin/.config/atuin/config.toml" ]
refute "nothing was backed up: none of it was a real conflict" [ -d "$h3/.dotfiles-backup" ]

group "Pruning links to files the repository no longer has"
h6=$(newhome)
STALE_SRC="$REPO/rg/.ripgreprc-stale-test"
printf 'temporary\n' >"$STALE_SRC"
install_into "$h6" -q
assert "setup: a new file in a package gets linked" [ -L "$h6/.ripgreprc-stale-test" ]
rm -f "$STALE_SRC"
assert "setup: deleting it from the repo leaves a dangling link" dangling "$h6/.ripgreprc-stale-test"
printf 'mine\n' >"$h6/.a-real-file"
ln -s /etc/hosts "$h6/.a-foreign-link"
ln -s /nowhere/at/all "$h6/.a-foreign-dangling-link"
mkdir -p "$h6/.dotfiles-backup/manual"
ln -s "$REPO/rg/.ripgreprc-stale-test" "$h6/.dotfiles-backup/manual/rescued"
assert "--no-prune leaves the stale link alone" install_into "$h6" -q --no-prune
assert "  ... it is still there" [ -L "$h6/.ripgreprc-stale-test" ]
assert "the default run prunes it" install_into "$h6" -q
refute "the stale link is gone" [ -e "$h6/.ripgreprc-stale-test" ]
refute "  ... really gone, not just broken" [ -L "$h6/.ripgreprc-stale-test" ]
assert "a real file is untouched" [ -f "$h6/.a-real-file" ]
assert "a symlink pointing outside the repo is untouched" [ -L "$h6/.a-foreign-link" ]
assert "even a dangling one, if it points outside the repo" [ -L "$h6/.a-foreign-dangling-link" ]
assert "backups are never pruned" [ -L "$h6/.dotfiles-backup/manual/rescued" ]
assert "working links survive" [ -L "$h6/.ripgreprc" ]
before=$(snapshot "$h6")
install_into "$h6" -q
assert "and the run after a prune is a no-op again" same "$before" "$(snapshot "$h6")"

group "Subsets and bad input"
h4=$(newhome)
assert "installing a subset exits 0" install_into "$h4" -q fish git starship
refute "packages outside the subset are left alone" [ -e "$h4/.vimrc" ]
refute "an unknown package is an error" install_quietly "$h4" nosuchpackage
refute "asking for a macOS package on Linux is refused" install_linux "$h4" hammerspoon
assert "git was selected: ~/.gitconfig was generated" [ -f "$h4/.gitconfig" ]
refute "bash was not selected: ~/.bashrc was not generated" [ -e "$h4/.bashrc" ]
refute "home was not selected: ~/.profile was not generated" [ -e "$h4/.profile" ]

group "Clobber safety and migrations"
h7=$(newhome)
printf '[user]\n\tname = Someone Else\n' >"$h7/.gitconfig"      # pre-existing, unrelated content
install_into "$h7" -q
assert "a pre-existing ~/.gitconfig is not replaced" grep -qF 'name = Someone Else' "$h7/.gitconfig"
assert "the include was prepended, not appended" \
  [ "$(grep -n 'path = ~/.gitconfig.global' "$h7/.gitconfig" | cut -d: -f1)" -lt \
    "$(grep -n 'name = Someone Else' "$h7/.gitconfig" | cut -d: -f1)" ]
before=$(snapshot "$h7")
install_into "$h7" -q
assert "rerunning does not duplicate the include" \
  [ "$(grep -c 'path = ~/.gitconfig.global' "$h7/.gitconfig")" = 1 ]
assert "and touches nothing" same "$before" "$(snapshot "$h7")"

h8=$(newhome)
install_into "$h8" -q
printf '\n# >>> some installer >>>\nexport SOME_TOOL_HOME=/opt/some-tool\n' >>"$h8/.bashrc"
before_tracked=$(readlink "$h8/.bashrc.tracked")
install_into "$h8" -q
assert "a tool's append to ~/.bashrc survives a rerun" grep -qF 'SOME_TOOL_HOME' "$h8/.bashrc"
assert "the source line is still there too, exactly once" \
  [ "$(grep -c '.bashrc.tracked' "$h8/.bashrc")" = 1 ]
assert "the .bashrc.tracked symlink itself was untouched" same "$before_tracked" "$(readlink "$h8/.bashrc.tracked")"

h9=$(newhome)
mkdir -p "$h9"
# Simulates a machine last installed before .bashrc moved to .bashrc.tracked:
# a symlink into the repo, at the *old* path, which no longer exists there.
ln -s "$REPO/bash/.bashrc" "$h9/.bashrc"
assert "setup: .bashrc is a dangling symlink into the repo (the file was renamed away)" dangling "$h9/.bashrc"
assert "install migrates it cleanly" install_into "$h9" -q
refute "the old symlink is gone" [ -L "$h9/.bashrc" ]
assert "the home .bashrc is now a real generated stub" [ -f "$h9/.bashrc" ]
assert "and it sources the tracked file" grep -qF '.bashrc.tracked' "$h9/.bashrc"

h10=$(newhome)
install_into "$h10" -q
printf '# Added by a third-party installer\nset -gx SOME_FISH_TOOL enabled\n' >"$h10/.config/fish/config.fish"
before=$(snapshot "$h10")
assert "fish config written by a tool is a real machine-owned file" [ -f "$h10/.config/fish/config.fish" ]
refute "fish config written by a tool is not a repository symlink" [ -L "$h10/.config/fish/config.fish" ]
assert "a rerun preserves the tool-written fish config" install_into "$h10" -q
assert "the tool-written fish config stays byte-identical" same "$before" "$(snapshot "$h10")"
assert "the tool-written setting remains present" grep -qF 'SOME_FISH_TOOL' "$h10/.config/fish/config.fish"

h11=$(newhome)
mkdir -p "$h11/.config/fish"
# Simulates the old layout after this repository stops providing config.fish.
ln -s "$REPO/fish/.config/fish/config.fish" "$h11/.config/fish/config.fish"
assert "setup: the old fish config link is dangling" dangling "$h11/.config/fish/config.fish"
assert "install prunes the obsolete fish config link" install_into "$h11" -q
refute "the obsolete fish config symlink is gone" [ -L "$h11/.config/fish/config.fish" ]
refute "the installer leaves machine-owned fish config absent until a tool creates it" [ -e "$h11/.config/fish/config.fish" ]

# Claude Code settings: the tracked template is ~/.claude/settings.json.example
# and the live file is machine-owned. Three migration paths, plus the two things
# that must never be touched.
#
# These do not pin the step's position relative to the prune pass, and saying so
# here is cheaper than someone rediscovering it: prune deletes only dangling
# links, and a dangling link has no content left to rescue, so both orders end
# with the same file. The ordering argument lives in install.sh where the
# ordering does; what these pin is the end state on every path in and out.

# (a) a healthy symlink into the repo -- the content reachable through it is
# this machine's settings, and it is the only copy. It points at a temporary
# file in the package rather than the retired settings.json, so that stow has
# nothing to link at the live path and this stays a migration test rather than
# a conflict test.
h12=$(newhome)
CLAUDE_SRC="$REPO/claude/.claude/settings.json.migration-test"
printf '{ "migratedFromTheSymlink": true }\n' >"$CLAUDE_SRC"
mkdir -p "$h12/.claude"
ln -s "$CLAUDE_SRC" "$h12/.claude/settings.json"
assert "setup: the live Claude settings are a symlink into the repo" [ -L "$h12/.claude/settings.json" ]
assert "install migrates it" install_into "$h12" -q
refute "the symlink into the repo is gone" [ -L "$h12/.claude/settings.json" ]
assert "the live settings are a real file now" [ -f "$h12/.claude/settings.json" ]
assert "with this machine's content preserved" grep -qF 'migratedFromTheSymlink' "$h12/.claude/settings.json"
assert "and the template linked beside it" [ -L "$h12/.claude/settings.json.example" ]
before=$(snapshot "$h12")
install_into "$h12" -q
assert "a migrated machine reruns as a no-op" same "$before" "$(snapshot "$h12")"
rm -f "$CLAUDE_SRC"; CLAUDE_SRC=""

# (b) a dangling symlink into the repo: the same machine, updated before it was
# reinstalled, so the content is already gone. Prune would delete the link and
# leave nothing; the migration seeds the template instead.
h13=$(newhome)
mkdir -p "$h13/.claude"
ln -s "$REPO/claude/.claude/settings.json" "$h13/.claude/settings.json"
assert "setup: the live Claude settings dangle into the repo" dangling "$h13/.claude/settings.json"
assert "install migrates it" install_into "$h13" -q
refute "the dangling symlink is gone" [ -L "$h13/.claude/settings.json" ]
assert "a real file is there instead -- prune did not just delete it" [ -f "$h13/.claude/settings.json" ]
assert "seeded from the template" cmp -s "$h13/.claude/settings.json" "$h13/.claude/settings.json.example"

# (c) absent: the fresh-machine path, exercised through a subset install so it
# also proves the step is per-package and not a global side effect.
h14=$(newhome)
assert "installing just the claude package exits 0" install_into "$h14" -q claude
assert "an absent live file is created" [ -f "$h14/.claude/settings.json" ]
refute "  ... as a real file, never a link" [ -L "$h14/.claude/settings.json" ]
assert "  ... from the template" cmp -s "$h14/.claude/settings.json" "$h14/.claude/settings.json.example"

# (d) an existing real file is the end state and is never touched -- that is
# what stops a toggled setting from being reverted by an install.
h15=$(newhome)
mkdir -p "$h15/.claude"
printf '{ "skipDangerousModePermissionPrompt": true }\n' >"$h15/.claude/settings.json"
assert "install over real settings exits 0" install_into "$h15" -q
assert "a machine's own settings survive untouched" \
  grep -qF 'skipDangerousModePermissionPrompt' "$h15/.claude/settings.json"
before=$(snapshot "$h15")
install_into "$h15" -q
assert "and the rerun is a no-op" same "$before" "$(snapshot "$h15")"
# The suggestion surface: install says so when the template has moved ahead of
# the live file. conf.d/60-claude.fish says the same thing at shell startup,
# from the same mtime comparison.
touch -t 200001010000 "$h15/.claude/settings.json"
out=$(install_into "$h15" 2>&1)
assert "install points out a template that has moved ahead" grep_out 'moved ahead' "$out"
assert "  ... without rewriting the machine's file" \
  grep -qF 'skipDangerousModePermissionPrompt' "$h15/.claude/settings.json"

# (e) a symlink pointing somewhere else entirely -- a private settings repo,
# say. Not this repo's to migrate, and prune never touches it either.
h16=$(newhome)
mkdir -p "$h16/.claude"
printf '{ "fromSomewhereElse": true }\n' >"$h16/settings-elsewhere.json"
ln -s "$h16/settings-elsewhere.json" "$h16/.claude/settings.json"
assert "install leaves a foreign symlink alone" install_into "$h16" -q
assert "  ... it is still a symlink" [ -L "$h16/.claude/settings.json" ]
assert "  ... still reaching the file it owns" grep -qF 'fromSomewhereElse' "$h16/.claude/settings.json"

# (f) the whole migration end to end, as the machine that prompted it will meet
# it: a checkout that still has the retired file on disk -- untracked and
# ignored now, which is what `git pull` leaves behind when the modify/delete
# conflict over a settings.json this machine had toggled is resolved by keeping
# the file -- and a home whose live path is the stow symlink to it.
h17=$(newhome)
CLAUDE_SRC="$REPO/claude/.claude/settings.json"
printf '{ "skipDangerousModePermissionPrompt": true }\n' >"$CLAUDE_SRC"
out=$(install_into "$h17" 2>&1); rc=$?
assert "install exits 0 with a leftover copy in the checkout" [ "$rc" = 0 ]
refute "the live path is not a symlink afterwards" [ -L "$h17/.claude/settings.json" ]
assert "the machine's own toggle survived the migration" \
  grep -qF 'skipDangerousModePermissionPrompt' "$h17/.claude/settings.json"
assert "install says the leftover copy has to go" grep_out 'still has claude/.claude/settings.json' "$out"
rm -f "$CLAUDE_SRC"; CLAUDE_SRC=""
assert "with the leftover deleted, the next run is clean" install_into "$h17" -q
refute "  ... the live file is still a real file" [ -L "$h17/.claude/settings.json" ]
assert "  ... still holding this machine's settings" \
  grep -qF 'skipDangerousModePermissionPrompt' "$h17/.claude/settings.json"

group "Agent skills: Ward checkouts are linked, the rest copied"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/common.sh
. "$REPO/lib/common.sh"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/skills.sh
. "$REPO/lib/skills.sh"
h20=$(newhome)
co20=$(newhome)
bin20=$(newhome)
# Fake Ward checkouts: one per skill layout the lookup knows, plus an impostor
# whose name matches but whose origin is someone else's.
mkrepo() {
  local dir=$1 origin=$2 sub=$3
  mkdir -p "$dir/$sub"
  printf -- '---\nname: x\n---\n' >"$dir/$sub/SKILL.md"
  git -C "$dir" init -q
  git -C "$dir" remote add origin "$origin"
}
mkrepo "$co20/markup" https://github.com/crumley/markup.git .agents/skills/markup
mkrepo "$co20/b3" git@github.com:crumley/b3.git skills/b3
mkrepo "$co20/brain3" https://github.com/crumley/brain3.git .agents/skills/ryan-writing
mkrepo "$co20/other" https://github.com/someone/other .agents/skills/other
# A stub npx that records what it was asked to install.
cat >"$bin20/npx" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$NPX_LOG"
STUB
chmod +x "$bin20/npx"
export NPX_LOG="$bin20/npx.log"
mkdir -p "$h20/.agents/skills/b3" "$h20/.claude/skills"
: >"$h20/.agents/skills/b3/SKILL.md"
ln -s ../../.agents/skills/b3 "$h20/.claude/skills/b3"
printf '{"version":3,"skills":{"b3":{"source":"crumley/b3"},"keep":{"source":"x/keep"}}}\n' \
  >"$h20/.agents/.skill-lock.json"
cat >"$h20/.agents/skills.list" <<'LIST'
# comment
crumley/markup   markup
crumley/b3       b3
crumley/other    other
vercel-labs/skills  find-skills
LIST
# Exercise the tracked default, not just a hand-written test fixture.
awk '$2 == "ryan-writing" { print }' "$REPO/agents/.agents/skills.list" >>"$h20/.agents/skills.list"
sync20() {
  PATH="$bin20:$PATH" DOTFILES_SKILL_CHECKOUTS="$co20" DOTFILES_QUIET=1 \
    DOTFILES_BACKUP_ROOT="$h20/.backup" dotfiles_sync_skills "$h20" "$1"
}
links_to() { [ -L "$1" ] && [ "$(readlink "$1")" = "$2" ]; }
co20_real=$(cd -- "$co20" && pwd -P)

sync20 0 2>/dev/null
assert "a skill in a Ward checkout is linked into it" \
  links_to "$h20/.agents/skills/markup" "$co20_real/markup/.agents/skills/markup"
assert "  ... and Claude Code sees it through ~/.agents" \
  links_to "$h20/.claude/skills/markup" ../../.agents/skills/markup
assert "the default ryan-writing skill is linked from Brain3" \
  links_to "$h20/.agents/skills/ryan-writing" "$co20_real/brain3/.agents/skills/ryan-writing"
assert "  ... and available to Claude Code at user scope" \
  links_to "$h20/.claude/skills/ryan-writing" ../../.agents/skills/ryan-writing
assert "a skills/<name> layout is found too" \
  links_to "$h20/.agents/skills/b3" "$co20_real/b3/skills/b3"
assert "  ... the npx copy it replaces is moved aside, not deleted" \
  [ -f "$(find "$h20/.backup" -path '*/.agents/skills/b3/SKILL.md' | head -1)" ]
if command -v node >/dev/null 2>&1; then
  refute "  ... and leaves the skills lock, so an update cannot write through the link" \
    grep -q '"b3"' "$h20/.agents/.skill-lock.json"
  assert "  ... without dropping anything else from the lock" \
    grep -q '"keep"' "$h20/.agents/.skill-lock.json"
else
  printf '  skip node is not installed (skills lock edit)\n'
fi
refute "a same-named checkout of another origin is not linked" [ -e "$h20/.agents/skills/other" ]
refute "link-only mode never runs npx" [ -e "$NPX_LOG" ]

before20=$(snapshot "$h20")
sync20 0 2>/dev/null
assert "a second run changes nothing" same "$before20" "$(snapshot "$h20")"

sync20 1 2>/dev/null
assert "with copies on, what no checkout holds goes to npx" \
  grep -qx -- '-y skills add vercel-labs/skills -s find-skills -g -y' "$NPX_LOG"
assert "  ... including a checkout whose origin did not match" \
  grep -qx -- '-y skills add crumley/other -s other -g -y' "$NPX_LOG"
refute "  ... but never a linked skill" grep -q 'crumley/markup' "$NPX_LOG"
refute "  ... nor the linked ryan-writing skill" grep -q 'crumley/brain3' "$NPX_LOG"

rm -rf "$co20/markup" "$co20/brain3"
: >"$NPX_LOG"
sync20 1 2>/dev/null
refute "a link whose checkout is gone is removed before npx writes through it" \
  [ -L "$h20/.agents/skills/markup" ]
assert "  ... and the skill is copied instead" grep -q 'crumley/markup -s markup' "$NPX_LOG"
refute "ryan-writing also removes a stale checkout link before copying" \
  [ -L "$h20/.agents/skills/ryan-writing" ]
assert "ryan-writing installs globally from Brain3 without a local checkout" \
  grep -qx -- '-y skills add crumley/brain3 -s ryan-writing -g -y' "$NPX_LOG"

h21=$(newhome)
mkdir -p "$h21/.claude/skills/b3" "$h21/.agents"
printf 'crumley/b3  b3\n' >"$h21/.agents/skills.list"
out21=$(DOTFILES_SKILL_CHECKOUTS="$co20" dotfiles_sync_skills "$h21" 0 2>&1)
assert "a ~/.claude/skills entry that is not ours is left alone" real_dir "$h21/.claude/skills/b3"
assert "  ... and said so" grep_out 'leaving ~/.claude/skills/b3 alone' "$out21"

h22=$(newhome)
mkdir -p "$h22/real"
ln -s real "$h22/.agents"
printf 'crumley/b3  b3\n' >"$h22/real/skills.list"
DOTFILES_SKILL_CHECKOUTS="$co20" dotfiles_sync_skills "$h22" 0 2>/dev/null
refute "a symlinked ~/.agents is never written into" [ -e "$h22/real/skills" ]

refute "with no checkout roots, nothing is linked" \
  [ -n "$(DOTFILES_SKILL_CHECKOUTS='' dotfiles_skill_checkout_dir crumley/b3 b3)" ]
assert "the slug reads every spelling of a GitHub repository" same \
  "$(dotfiles_skill_slug crumley/B3) $(dotfiles_skill_slug https://github.com/crumley/b3.git) $(dotfiles_skill_slug git@github.com:crumley/b3.git)" \
  "crumley/b3 crumley/b3 crumley/b3"
unset NPX_LOG

group "No duplicated lines, ever"
# shellcheck source-path=SCRIPTDIR
# shellcheck source=../lib/common.sh
. "$REPO/lib/common.sh"
h5=$(newhome)
append_line_once "$h5/f" "a line" || true
append_line_once "$h5/f" "a line" || true
append_line_once "$h5/f" "a line" || true
assert "append_line_once is idempotent" [ "$(grep -c 'a line' "$h5/f")" = 1 ]

group "shellcheck"
if command -v shellcheck >/dev/null 2>&1; then
  assert "every script is shellcheck-clean" shellcheck_all
else
  printf '  skip shellcheck is not installed\n'
fi

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]
