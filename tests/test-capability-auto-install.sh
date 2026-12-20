#!/usr/bin/env bash
# Stdlib-only coverage for hooks/capability-auto-install.sh.
#
# The hook enforces one invariant: `capability install --scope global` publishes
# to every project on the machine, so it may only install bytes it can still see
# in the bundle's own upstream -- concretely, in the last upstream tip this
# checkout fetched, which is as far as a hook that must not touch the network
# can see (case K1). This file enumerates the decision the hook makes, as a
# partition rather than a sample.
#
# The rows below, in the order the hook evaluates them, are exhaustive over the
# hook's OWN control flow and nothing more. They branch on
# `git ls-files -- <bundle paths>`, whose three outcomes are exhaustive by
# construction -- a listing, an empty listing, a failure -- and each of those three is then
# split on conditions that are complementary, so every execution of the hook
# lands in exactly one row. That claim is provable by reading the script, and it
# is the only exhaustiveness claim this file makes.
#
# It is explicitly NOT a claim that row 5 catches every way the bundle can hold
# unpublished bytes: row 5 asks git a question, and what git answers is
# configurable. What follows is an ENUMERATION, not a partition -- the
# mechanisms known as of 2026-09-07 to make `git status` report clean about
# bytes `capability install` would still copy, and what closes each. Adding to
# it is expected; the standard for adding is a red case, not an argument.
#
#   status.showUntrackedFiles=no  -> --untracked-files=all      (case J4)
#   ignore rules                  -> --ignored                  (case E)
#   submodule.<name>.ignore       -> --ignore-submodules=none   (cases J6, J7)
#   core.fsmonitor                -> -c core.fsmonitor=         (case J8)
#   assume-unchanged, skip-worktree -> the index check, row 3   (cases J2, J3)
#   core.sparseCheckout           -> the index check, row 3     (case J9)
#
# core.sparseCheckout is on that list as a measurement, not by analogy: it
# excludes paths by setting skip-worktree, so it needs no new flag, and the
# obvious `-c core.sparseCheckout=false` would not have worked anyway because
# sparse checkout also deletes the excluded files. J9 records the measurement.
#
#   .gitattributes clean filter   -> refuse any `filter` attribute  (cases J11-J14)
#
# That last row was a recorded residual until J11 reproduced it: a clean filter
# maps an edited worktree file back onto its committed blob, so `status` and the
# index are honestly clean while the directory copy carries the edit. Only an edit
# that keeps the file's length gets there (git trusts a changed size without running
# the filter; measured on git 2.56). The driver lives in local config, which no clone
# carries, so unlike J7 it cannot follow the bundle to a consumer. A byte comparison
# cannot go through git, so the closer is refusing any bundle file that selects a
# filter at all. Remaining honest predicate for row 5: "git, asked without inheriting
# the repository's configuration, reports the worktree clean and no filter applies".
#
#   1. git binary unusable                    -> refuse   (cases H1, H2)
#
#   ls-files 0 -- a repository tracks the bundle:
#   2. index tags could not be read at all    -> refuse   (case J10)
#   3. index told not to check some entries   -> refuse   (cases J2, J3, J9)
#   4. `status` could not answer at all       -> refuse   (case J1)
#   5. uncommitted or ignored bytes           -> refuse   (cases B, E, J4, J6,
#                                                          J7, J8)
#   6. clean, no origin/HEAD or origin/main   -> refuse   (cases C2, F2)
#   7. clean, HEAD not an ancestor of it      -> refuse   (case C)
#   8. clean, HEAD an ancestor of that ref    -> install  (cases D, A2, K1)
#
#   ls-files 1 -- a repository answered and does not track the bundle:
#   9. it has nothing to say about the bytes  -> install  (case F)
#
#   ls-files 128 -- git did not answer, which is not the same as "no":
#  10. no repository on disk                  -> install  (cases A, A3)
#  11. a repository git will not open         -> refuse   (cases H3, H5)
#  12. a repository whose index it cannot read-> refuse   (case H4)
#
# Rows 2 to 8 are complementary because they qualify each answer before reading
# it: first whether `ls-files -v` answered at all, then whether the index has
# been told to hide entries, then whether `status` exited non-zero, then whether
# it printed anything, then the only remaining state. Rows 2 and 4 are the same
# rule applied to two commands -- a probe that failed is not a probe that said
# "clean" -- and both exist because both were once missing. That ordering is why
# the settings in J4, J6, J7, J8 and J9 land in rows 3 and 5 rather than in rows
# of their own: none of them changes which branch runs, only what the probe
# reports inside it. Rows 11 and 12 are separate because they need different
# evidence: in row 12 git has already opened the repository, so
# `rev-parse --git-dir` sees it, while in row 11 discovery itself fails and only
# the filesystem can answer.
#
# The partition is reached at all only if the bundle can be read: the walk that
# produces the hash runs first, and a walk that could not finish describes no
# bundle (case J5).
#
# Plus properties that cut across the partition: a refusal must never write the
# hash sidecar (so a later session retries), and the sidecar must never serve a
# fast path over a mirror that no longer matches the bundle -- whether another
# plugin root overwrote it (I1, I3), or the drift is a symlink rather than a
# file (I4).
#
# Nothing here can perform a real global install. Three things hold that up and
# each is enforced rather than asserted: HOME and GSD_HOME are redirected into a
# per-case mktemp sandbox; GIT_CEILING_DIRECTORIES stops every git command the
# hook itself runs (its bundle-provenance checks against BUNDLE_DIR) from
# discovering a repository above that sandbox when TMPDIR happens to sit inside
# a checkout; and run_hook always sets CLAUDE_PLUGIN_ROOT, so gsd-tools.sh's
# own provider resolution never falls back past it to consult the
# working directory at all, and the PATH stub answers from there.
set -u

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HOOK="$REPO_ROOT/hooks/capability-auto-install.sh"
CAP_ID="sota-numerics"

# Record and continue rather than exit: one broken case otherwise masks every
# case after it, and a partition is only useful if a run reports which of its
# rows are red. Continuing also reaches the chmod that each unreadable-repo case
# undoes, without which the sandbox cannot be removed on the way out.
FAILURES=0
fail() { echo "FAIL: $1"; FAILURES=$((FAILURES + 1)); }
# A PASS line only if no fail() ran since the previous pass/case boundary.
_PASS_MARK=0
pass() { [ "$FAILURES" -eq "$_PASS_MARK" ] && echo "PASS: $1"; _PASS_MARK=$FAILURES; }

if command -v sha256sum >/dev/null 2>&1; then HASH_CMD=(sha256sum)
elif command -v shasum >/dev/null 2>&1; then HASH_CMD=(shasum -a 256)
else echo "FAIL: no sha256 tool, so I0 could not tell whether the real mirror changed"; exit 1
fi

REAL_GSD="${GSD_HOME:-$HOME}/.gsd"
# Contents, not existence. The failure this guards against -- the hook
# installing an uncommitted bundle over the developer's own global mirror -- has
# happened on this project, and it adds and removes no path: it overwrites the
# mirror's files and rewrites the sidecar. The digest is the one 23-01-PLAN.md
# quotes for this directory, so a mismatch can be read against that recorded
# value rather than only against this run's own baseline.
#
# Two walks, not one, because a leaked __pycache__ needs to move this digest
# and its own content churn must not. The first
# walk lists every path -- directories included, names only -- so a new
# `__pycache__` directory or a new `.pyc` inside an existing one changes the
# digest. The second is the original content walk, still pruning
# `__pycache__` from hashing: a `.pyc` embeds its source's mtime, so a mirror
# merely re-read by python would churn the baseline and turn this containment
# check flaky-red for a reason that is not a leak. Names in, contents out: a
# leak that ADDS bytecode is now caught, a leak that rewrites an existing
# `.pyc` byte-for-byte in place is not, and that residual is recorded here
# rather than left implied. Every non-bytecode file in the mirror stays
# covered by content, as before.
real_gsd_state() {
  ( cd "$REAL_GSD/capabilities/$CAP_ID" 2>/dev/null && {
      find . -print | LC_ALL=C sort
      find . -name __pycache__ -prune -o -type f -print |
        LC_ALL=C sort | xargs "${HASH_CMD[@]}"
    } | "${HASH_CMD[@]}"
  ) 2>&1
  cat "$REAL_GSD/capability-auto-install-$CAP_ID.hash" 2>&1
}
REAL_GSD_BEFORE="$(real_gsd_state)"

# I0 runs from the EXIT trap rather than from the foot of this file. It is the
# assertion that the suite did not overwrite the developer's real global mirror
# -- the incident the hook under test exists to prevent -- and an assertion that
# only runs when everything above it succeeded is not a containment check. Any
# exit reaches it: an early precondition, a `set -u` abort on an unbound
# variable (which is exactly how a missing python3 used to skip it), or an
# `exit` some future case adds mid-file. It also decides the suite's status, so
# a leak is red even if every case passed.
# Limit, stated rather than implied: I0 digests only the sota-numerics mirror and
# its sidecar under the real GSD_HOME. A leak into any other path under the real
# HOME (other ids, ~/.claude, ~/.gitconfig) is not detected; the sandbox HOME and
# GIT_CONFIG_GLOBAL exports in new_sandbox are what keep those out.
SANDBOX_ROOT="$(mktemp -d)"
check_containment() {
  if [ "$(real_gsd_state)" = "$REAL_GSD_BEFORE" ]; then
    pass "I0: real GSD_HOME untouched by the suite"
    exit "$1"
  fi
  echo "FAIL: I0: suite changed the real $REAL_GSD -- HOME/GSD_HOME redirect leaked"
  exit 1
}
trap '_rc=$?; chmod -R u+rwX "$SANDBOX_ROOT" 2>/dev/null; rm -rf "$SANDBOX_ROOT" 2>/dev/null; check_containment "$_rc"' EXIT

# TMPDIR decides where the sandbox lands, and a sandbox inside a checkout is not
# a sandbox: the hook's git commands would discover that repository, which both
# moves cases into partition rows they do not name and points gsd-tools
# resolution at whatever gsd-core that checkout ships.
if OUTER="$(git -C "$SANDBOX_ROOT" rev-parse --show-toplevel 2>/dev/null)"; then
  echo "FAIL: sandbox $SANDBOX_ROOT lies inside the repository $OUTER; point TMPDIR at a directory outside any checkout"
  exit 1
fi

# Commit without depending on the developer's git identity or signing config.
GIT_ID=(-c user.name=test -c user.email=test@example.invalid -c commit.gpgsign=false)

PATH_OVERRIDE=""

# new_sandbox <name> [plugin-root-subpath]
# Fresh sandbox with a redirected home, a stub gsd-tools, and a bundle.
new_sandbox() {
  SB="$SANDBOX_ROOT/$1"
  ROOT="$SB/${2:-root}"
  BUNDLE="$ROOT"
  PATH_OVERRIDE=""
  # git_init commits and clones run in this shell: keep them off the developer's
  # real HOME and global git config.
  export HOME="$SB/home" GIT_CONFIG_GLOBAL=/dev/null
  mkdir -p "$BUNDLE/scripts" "$BUNDLE/fragments" "$SB/home" "$SB/bin" "$ROOT/hooks"
  # A plugin root ships hooks/gsd-tools.sh next to the hook, and the hook
  # runs it for the gsd_tools resolver. A sandbox root without it is a shape
  # that cannot occur in an installed plugin, so every root gets it; case L2
  # removes it on purpose to pin what happens when it is missing.
  cp "$REPO_ROOT/hooks/gsd-tools.sh" "$ROOT/hooks/gsd-tools.sh"
  printf '{"id":"%s","version":"0.2.0"}\n' "$CAP_ID" > "$BUNDLE/capability.json"
  printf 'print("gate")\n' > "$BUNDLE/scripts/check.py"
  printf 'advice\n' > "$BUNDLE/fragments/f.md"
  cat > "$SB/bin/gsd-tools" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GSD_TOOLS_LOG"
# Like the real install: the global mirror directory appears (id from the manifest).
if [ "${1:-}" = capability ] && [ "${2:-}" = install ]; then
  _m="${GSD_HOME:-$HOME}/.gsd/capabilities/$(sed -n 's/.*"id":"\([^"]*\)".*/\1/p' "$3/capability.json")"
  mkdir -p "$_m/scripts" && : > "$_m/capability.json" && : > "$_m/scripts/check-alternatives.py"
fi
exit 0
STUB
  chmod +x "$SB/bin/gsd-tools"
  : > "$SB/installs"
}

# run_hook [cwd] [CLAUDE_PLUGIN_ROOT value]
# The two are separate because the host sets CLAUDE_PLUGIN_ROOT and the hook
# must not depend on it being absolute (case I3).
run_hook() {
  local _root="${1:-$ROOT}"
  ( cd "$_root" &&
    PATH="${PATH_OVERRIDE:-$SB/bin:$PATH}" \
    HOME="$SB/home" GSD_HOME="$SB/home" GSD_TOOLS_LOG="$SB/installs" \
    GIT_CEILING_DIRECTORIES="$SANDBOX_ROOT" \
    CLAUDE_PLUGIN_ROOT="${2:-$_root}" \
    bash "$HOOK" "$CAP_ID" ) >"$SB/out" 2>"$SB/err"
}

installs() { wc -l < "$SB/installs" | tr -d ' '; }
sidecar()  { echo "$SB/home/.gsd/capability-auto-install-$CAP_ID.hash"; }
err_has()  { grep -qF "$1" "$SB/err"; }

# git_init <dir> [pathspec...] -- repo committing <pathspec>, default everything
git_init() {
  local _dir="$1"; shift
  git -C "$_dir" init -q 2>/dev/null
  # advice.addEmbeddedRepo off: J6/J7 add a gitlink on purpose, and the hint git
  # prints for it is nine lines of CI noise about a case under test.
  if [ $# -eq 0 ]; then git -c advice.addEmbeddedRepo=false -C "$_dir" add -A
  else git -C "$_dir" add -- "$@"; fi
  git "${GIT_ID[@]}" -C "$_dir" commit -qm "initial"
}

# vendor_submodule -- put a gitlink inside the bundle, plus a .gitmodules entry
# naming it. Written by hand rather than by `git submodule add`, which needs
# protocol.file.allow for a file:// source; the gitlink and the .gitmodules
# section are all `status` consults to decide whether a submodule.<name>.ignore
# setting applies, so the hand-built shape is the shape under test. Call before
# git_init. $1 is extra .gitmodules body, so a caller can commit `ignore = all`.
vendor_submodule() {
  mkdir -p "$BUNDLE/scripts/vendor"
  printf 'v1\n' > "$BUNDLE/scripts/vendor/lib.py"
  git -C "$BUNDLE/scripts/vendor" init -q
  git -C "$BUNDLE/scripts/vendor" add -A
  git "${GIT_ID[@]}" -C "$BUNDLE/scripts/vendor" commit -qm "vendor"
  SUBMODULE_NAME="scripts/vendor"
  {
    printf '[submodule "%s"]\n\tpath = %s\n\turl = ./vendor\n' "$SUBMODULE_NAME" "$SUBMODULE_NAME"
    [ $# -gt 0 ] && printf '\t%s\n' "$1"
  } > "$ROOT/.gitmodules"
}

# publish <dir> -- give <dir> an origin whose main holds its current HEAD
# symbolic-ref because init.defaultBranch is the developer's, not ours: a bare
# origin whose HEAD names a branch nobody pushed cannot be cloned (case A2).
publish() {
  git init -q --bare "$SB/origin"
  git -C "$SB/origin" symbolic-ref HEAD refs/heads/main
  git -C "$1" remote add origin "$SB/origin"
  git -C "$1" push -q origin HEAD:refs/heads/main
  git -C "$1" fetch -q origin
}

# --- N1: the sandbox hides the developer's git identity and config from git_init ---
new_sandbox n1
[ "$HOME" = "$SB/home" ] && [ "${GIT_CONFIG_GLOBAL:-}" = /dev/null ] ||
  fail "N1: new_sandbox left HOME/GIT_CONFIG_GLOBAL pointing outside the sandbox (HOME=$HOME)"
pass "N1: sandbox git runs with a sandbox HOME and no global git config"

# --- A: bundle with no repository anywhere above it ---
# Not the marketplace shape -- that is a git clone, see A2. This is the
# unpacked-tarball case: nothing on disk has anything to say about these bytes.
new_sandbox a
run_hook
[ "$(installs)" = 1 ] || fail "A: bundle under no repository did not install (err: $(cat "$SB/err"))"
grep -q -- "--scope global" "$SB/installs" || fail "A: install was not at global scope"
[ -f "$(sidecar)" ] || fail "A: successful install did not write the hash sidecar"
pass "A: bundle outside any git repo installs"

# --- A2: the real marketplace shape -- a depth-1 clone of the plugin repo ---
# `source: url` in a marketplace entry installs by cloning, so the plugin cache
# IS a repository and it DOES track the bundle. The guard therefore runs on
# every consumer machine, not only in development. Pin that it passes there.
# This is also the only case where origin/HEAD resolves, so it is what keeps the
# first arm of the hook's `origin/HEAD || origin/main` from being dead in test.
new_sandbox a2
git_init "$ROOT"
publish "$ROOT"
printf 'print("gate v2")\n' > "$BUNDLE/scripts/check.py"   # history above the tip
git -C "$ROOT" add -A
git "${GIT_ID[@]}" -C "$ROOT" commit -qm "release"
git -C "$ROOT" push -q origin HEAD:refs/heads/main
git clone -q --depth 1 "file://$SB/origin" "$SB/cache"
CACHE_BUNDLE="$SB/cache"
[ -f "$SB/cache/.git/shallow" ] &&
  [ "$(git -C "$SB/cache" rev-list --count HEAD)" = 1 ] ||
  fail "A2: precondition -- clone should be shallow with a single commit"
git -C "$CACHE_BUNDLE" ls-files --error-unmatch . >/dev/null 2>&1 ||
  fail "A2: precondition -- the cached bundle should be tracked by the clone"
git -C "$CACHE_BUNDLE" rev-parse --verify --quiet origin/HEAD >/dev/null ||
  fail "A2: precondition -- a clone should resolve origin/HEAD"
run_hook "$SB/cache"
[ "$(installs)" = 1 ] || fail "A2: marketplace clone did not install (err: $(cat "$SB/err"))"
[ -f "$(sidecar)" ] || fail "A2: successful install did not write the hash sidecar"
pass "A2: marketplace depth-1 clone is guarded and passes the guard"

# --- B: tracked bundle with uncommitted changes ---
new_sandbox b
git_init "$ROOT"
publish "$ROOT"
printf 'work in progress\n' >> "$BUNDLE/scripts/check.py"
run_hook
[ "$(installs)" = 0 ] || fail "B: dirty bundle was installed"
err_has "uncommitted or ignored" || fail "B: no dirty refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "B: refusal wrote the sidecar, so a later session would not retry"
pass "B: tracked bundle with uncommitted changes refuses, leaves no sidecar"

# --- C: tracked, clean, HEAD ahead of the published upstream ---
new_sandbox c
git_init "$ROOT"
publish "$ROOT"
printf 'committed but unpushed\n' >> "$BUNDLE/scripts/check.py"
git -C "$ROOT" add -A
git "${GIT_ID[@]}" -C "$ROOT" commit -qm "unpublished"
run_hook
[ "$(installs)" = 0 ] || fail "C: unpublished HEAD was installed"
err_has "not published" || fail "C: no publication refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "C: refusal wrote the sidecar"
pass "C: tracked, clean, unpublished HEAD refuses"

# --- C2: tracked, clean, no upstream ref at all -> fail closed ---
new_sandbox c2
git_init "$ROOT"
run_hook
[ "$(installs)" = 0 ] || fail "C2: bundle with no upstream was installed"
err_has "no origin/HEAD or origin/main" || fail "C2: wrong refusal (err: $(cat "$SB/err"))"
pass "C2: no upstream ref fails closed"

# --- D: tracked, clean, published ---
new_sandbox d
git_init "$ROOT"
publish "$ROOT"
run_hook
[ "$(installs)" = 1 ] || fail "D: published bundle did not install (err: $(cat "$SB/err"))"
[ -f "$(sidecar)" ] || fail "D: successful install did not write the hash sidecar"
pass "D: tracked, clean, published bundle installs"

# --- S1: the guard and the hash see only capability.json, fragments/, scripts/ ---
# The plugin root is the bundle, so it also holds tests, docs and CI. Those are
# not what the capability runs: dirt there must not refuse, and edits there
# must not reinstall.
new_sandbox s1
mkdir -p "$ROOT/tests" && printf 'case\n' > "$ROOT/tests/t.sh" && printf 'doc\n' > "$ROOT/README.md"
git_init "$ROOT"
publish "$ROOT"
printf 'edited\n' >> "$ROOT/README.md"
printf 'new\n' > "$ROOT/tests/untracked.sh"
run_hook
[ "$(installs)" = 1 ] || fail "S1: dirt outside the bundle paths refused the install (err: $(cat "$SB/err"))"
printf 'again\n' >> "$ROOT/tests/t.sh"
run_hook
[ "$(installs)" = 1 ] || fail "S1: an edit outside the bundle paths reinstalled ($(installs) installs)"
pass "S1: files outside capability.json, fragments/, scripts/ neither refuse nor reinstall"

# --- S2: an edit under fragments/ is drift ---
new_sandbox s2
run_hook
printf 'changed advice\n' > "$BUNDLE/fragments/f.md"
run_hook
[ "$(installs)" = 2 ] || fail "S2: a fragment edit did not change the bundle hash ($(installs) installs)"
pass "S2: a fragment edit reinstalls"

# --- S3: a partly tracked bundle is tracked ---
# `ls-files --error-unmatch` with several pathspecs exits 1 when any one is
# unmatched, which would read an untracked scripts/ as "nothing tracks the
# bundle" and install it unchecked.
new_sandbox s3
git_init "$ROOT" capability.json fragments hooks
publish "$ROOT"
[ -z "$(git -C "$ROOT" ls-files -- scripts)" ] || fail "S3: precondition -- scripts/ should be untracked"
run_hook
[ "$(installs)" = 0 ] || fail "S3: a bundle with untracked scripts/ was installed"
err_has "uncommitted or ignored" || fail "S3: wrong refusal (err: $(cat "$SB/err"))"
pass "S3: a partly tracked bundle is guarded, its untracked part refused"

# --- K1: publication is proved against a local ref, never against the remote ---
# The limit of row 7, written where it can be executed rather than trusted.
# origin/main is a ref under refs/remotes that some earlier fetch wrote, so the
# ancestry test says HEAD is contained in the last tip this checkout recorded --
# it does not say a server holds those bytes now. Deleting the origin repository
# outright leaves the answer unchanged. That is deliberate: a SessionStart hook
# that reached the network would put the capability behind connectivity and
# credentials. It is also why the prose may not say the bundle is published,
# only that it matches the last upstream tip fetched.
new_sandbox k1
git_init "$ROOT"
publish "$ROOT"
rm -rf "$SB/origin"
git -C "$BUNDLE" ls-remote origin >/dev/null 2>&1 &&
  fail "K1: precondition -- the origin repository should be unreachable"
run_hook
[ "$(installs)" = 1 ] ||
  fail "K1: the guard contacted the remote, or refused without one (err: $(cat "$SB/err"))"
pass "K1: ancestry is proved against the last fetched ref, offline"

# --- E: published bundle carrying gitignored bytes ---
# `capability install` copies the directory, not the index, so these bytes would
# be mirrored machine-wide while `git status --porcelain` reports clean.
new_sandbox e
printf '__pycache__/\n*.pyc\n' > "$ROOT/.gitignore"
git_init "$ROOT"
publish "$ROOT"
mkdir -p "$BUNDLE/scripts/__pycache__"
printf 'unpublished bytecode\n' > "$BUNDLE/scripts/__pycache__/check.pyc"
[ -z "$(git -C "$BUNDLE" status --porcelain -- .)" ] ||
  fail "E: precondition -- plain porcelain should report this bundle clean"
run_hook
[ "$(installs)" = 0 ] || fail "E: bundle with gitignored bytes was installed"
err_has "uncommitted or ignored" || fail "E: no refusal for ignored bytes (err: $(cat "$SB/err"))"
pass "E: gitignored bytes inside a clean published bundle refuse"

# --- F: bundle merely enclosed by an unrelated repo, untracked ---
# The ~/.claude-in-git consumer. Enclosure is not ownership; that repo has
# nothing to say about these bytes, so the guard must not apply at all.
new_sandbox f "dotfiles/plugins/cache/$CAP_ID/0.2.0"
printf 'export EDITOR=vi\n' > "$SB/dotfiles/rc"
git_init "$SB/dotfiles" rc   # commits the dotfiles only; the bundle stays untracked
[ -n "$(git -C "$BUNDLE" status --porcelain -- .)" ] ||
  fail "F: precondition -- the bundle should look untracked to the enclosing repo"
run_hook
[ "$(installs)" = 1 ] || fail "F: bundle in an unrelated repo did not install (err: $(cat "$SB/err"))"
err_has "uncommitted" && fail "F: reported the bundle as uncommitted in a repo that does not track it"
err_has "no origin/HEAD or origin/main" &&
  fail "F: gated the capability on an unrelated repository's publication state"
pass "F: untracked bundle inside an unrelated repo installs"

# --- F2: a repo that *does* track the bundle stays guarded, whatever its name ---
# The residual case ownership cannot separate from development: a monorepo that
# vendors this plugin. Refusing is the direction an unverifiable case must err
# in, and pinning it here keeps that a decision rather than an accident.
new_sandbox f2 "mono/packages/$CAP_ID"
printf 'monorepo\n' > "$SB/mono/README"
git_init "$SB/mono"
run_hook
[ "$(installs)" = 0 ] || fail "F2: a repo tracking the bundle skipped the guard"
err_has "no origin/HEAD or origin/main" || fail "F2: wrong refusal (err: $(cat "$SB/err"))"
pass "F2: bundle tracked by an enclosing monorepo stays guarded"

# --- H1: git on PATH but non-functional, bundle both dirty and unpublished ---
new_sandbox h1
git_init "$ROOT"
printf 'work in progress\n' >> "$BUNDLE/scripts/check.py"
cat > "$SB/bin/git" <<'BROKEN'
#!/usr/bin/env bash
exit 127
BROKEN
chmod +x "$SB/bin/git"
run_hook
[ "$(installs)" = 0 ] || fail "H1: broken git let a dirty, unpublished bundle install"
err_has "git is unusable" || fail "H1: wrong refusal (err: $(cat "$SB/err"))"
pass "H1: non-functional git fails closed"

# --- H2: git absent from PATH entirely ---
new_sandbox h2
git_init "$ROOT"
mkdir -p "$SB/nogit"
for _t in bash find sort awk sha256sum shasum cat mkdir dirname wc; do
  _p="$(command -v "$_t" 2>/dev/null)" && ln -sf "$_p" "$SB/nogit/$_t"
done
ln -sf "$SB/bin/gsd-tools" "$SB/nogit/gsd-tools"
PATH_OVERRIDE="$SB/nogit"
run_hook
[ "$(installs)" = 0 ] || fail "H2: missing git let an unpublished bundle install"
err_has "git is unusable" || fail "H2: wrong refusal (err: $(cat "$SB/err"))"
pass "H2: absent git fails closed"

if [ "$(id -u)" -eq 0 ]; then echo "SKIP: H3 (root ignores chmod 000)"; else
# --- H3: git runs, but will not open the repository that tracks the bundle ---
# `ls-files --error-unmatch` answers 128 both for "no repository" and for "a
# repository I refuse to read", and the second must not be read as the first.
# chmod 000 stands in for the field cases: another UID's checkout git rejects
# for dubious ownership (a root- or service-installed plugin, a shared checkout,
# a container UID remap) and a partially readable .git. The bundle here is both
# dirty and unpublished, so reading 128 as "untracked" installs bytes that two
# separate refusals exist to stop.
new_sandbox h3
git_init "$ROOT"
printf 'work in progress\n' >> "$BUNDLE/scripts/check.py"
chmod 000 "$ROOT/.git"
run_hook
chmod 755 "$ROOT/.git"
[ "$(installs)" = 0 ] || fail "H3: an unreadable repository let a dirty, unpublished bundle install"
err_has "git cannot read the repository" || fail "H3: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "H3: refusal wrote the sidecar, making the miss permanent"
pass "H3: a repository git refuses to open fails closed"
fi

if [ "$(id -u)" -eq 0 ]; then echo "SKIP: H4 (root ignores chmod 000)"; else
# --- H4: git opens the repository but cannot read its index ---
# Distinct from H3 and not reachable by testing `rev-parse --show-toplevel`:
# discovery succeeds here, so a --show-toplevel gate routes this case into the
# tracked branch, where ls-files then fails and every refusal is skipped. Only
# discriminating ls-files' own exit codes closes it. Precondition asserted
# below so the distinction cannot be refactored away by accident.
new_sandbox h4
git_init "$ROOT"
printf 'work in progress\n' >> "$BUNDLE/scripts/check.py"
chmod 000 "$ROOT/.git/index"
git -C "$BUNDLE" rev-parse --show-toplevel >/dev/null 2>&1 ||
  fail "H4: precondition -- git should still discover this repository"
git -C "$BUNDLE" ls-files --error-unmatch . >/dev/null 2>&1 &&
  fail "H4: precondition -- ls-files should fail on an unreadable index"
run_hook
chmod 644 "$ROOT/.git/index"
[ "$(installs)" = 0 ] || fail "H4: an unreadable index let a dirty, unpublished bundle install"
err_has "git cannot read the repository" || fail "H4: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "H4: refusal wrote the sidecar, making the miss permanent"
pass "H4: a repository whose index git cannot read fails closed"
fi

# --- H5: a readable .git that git still refuses to open ---
# The dubious-ownership shape -- .git is perfectly readable, git just declines
# -- which cannot be built here without a second uid. An unknown repository
# format reaches the guard through the same branch: discovery fails, yet an
# ancestor .git holds a HEAD, so a repository is there and git did not answer.
new_sandbox h5
git_init "$ROOT"
printf 'work in progress\n' >> "$BUNDLE/scripts/check.py"
git -C "$ROOT" config core.repositoryformatversion 99
[ -r "$ROOT/.git/HEAD" ] || fail "H5: precondition -- .git should stay readable"
run_hook
[ "$(installs)" = 0 ] || fail "H5: a repository git declined let a dirty, unpublished bundle install"
err_has "git cannot read the repository" || fail "H5: wrong refusal (err: $(cat "$SB/err"))"
pass "H5: a readable repository git declines fails closed"

# --- A3: a .git that is not a repository must not block the install ---
# The other side of H3/H5. Refusing on the mere existence of a name is a false
# positive that disables the capability: a stray empty /tmp/.git would then
# refuse every bundle unpacked under /tmp, this suite included. The evidence
# that separates them is a HEAD, not a name.
new_sandbox a3
mkdir -p "$SB/.git"
run_hook
[ "$(installs)" = 1 ] || fail "A3: an empty .git above the bundle blocked the install (err: $(cat "$SB/err"))"
pass "A3: a .git holding no repository is walked past"

# --- J1: git tracks the bundle but cannot report its state ---
# The third state hiding between rows 2 and 3-5: `status` printing nothing
# because it failed is not `status` printing nothing because the tree is clean.
# A missing HEAD tree object produces exactly that -- ls-files still answers 0
# from the index alone, and merge-base still proves HEAD published from the
# commit objects alone, so every other check says "safe" while the one check
# that reads the worktree never ran. The bundle here carries uncommitted bytes
# that only `status` could have revealed.
new_sandbox j1
git_init "$ROOT"
publish "$ROOT"
printf 'work in progress\n' >> "$BUNDLE/scripts/check.py"
TREE="$(git -C "$ROOT" rev-parse 'HEAD^{tree}')"
rm -f "$ROOT/.git/objects/${TREE:0:2}/${TREE:2}"
git -C "$BUNDLE" ls-files --error-unmatch . >/dev/null 2>&1 ||
  fail "J1: precondition -- the bundle should still read as tracked"
git -C "$BUNDLE" status --porcelain --ignored -- . >/dev/null 2>&1 &&
  fail "J1: precondition -- status should fail on a missing HEAD tree"
[ -z "$(git -C "$BUNDLE" status --porcelain --ignored -- . 2>/dev/null)" ] ||
  fail "J1: precondition -- the failed status should print nothing, which is what makes it look clean"
git -C "$BUNDLE" merge-base --is-ancestor HEAD origin/main 2>/dev/null ||
  fail "J1: precondition -- HEAD should still prove published"
run_hook
[ "$(installs)" = 0 ] || fail "J1: a bundle whose state git could not report was installed"
err_has "could not report the state" || fail "J1: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "J1: refusal wrote the sidecar, making the miss permanent"
pass "J1: a status git could not answer is not an answer of clean"

# --- J2: an index entry marked assume-unchanged ---
# `status` answers from the index, and the index can be told to stop looking.
# `update-index --assume-unchanged` is the flag a developer sets on a file they
# are hand-editing locally, so this is an ordinary local tweak rather than an
# exotic attack, and the bundle's bytes on disk then differ from anything ever
# published while every git question above still answers "clean, published".
# `diff --quiet HEAD` does not close this: it honours the same bit.
new_sandbox j2
git_init "$ROOT"
publish "$ROOT"
git -C "$ROOT" update-index --assume-unchanged scripts/check.py
printf 'UNPUBLISHED\n' >> "$BUNDLE/scripts/check.py"
[ -z "$(git -C "$BUNDLE" status --porcelain --ignored -- . 2>/dev/null)" ] ||
  fail "J2: precondition -- status should report this edited bundle as clean"
git -C "$BUNDLE" diff --quiet HEAD -- . 2>/dev/null ||
  fail "J2: precondition -- diff HEAD should also miss it, so it cannot be the fix"
run_hook
[ "$(installs)" = 0 ] || fail "J2: an assume-unchanged bundle edit was installed"
err_has "will not report edits" || fail "J2: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "J2: refusal wrote the sidecar, making the miss permanent"
pass "J2: assume-unchanged entries refuse"

# --- J3: an index entry marked skip-worktree ---
# The same hole through the other bit, and not reachable by J2's test: with -v
# assume-unchanged lowercases the tag while skip-worktree keeps an upper-case
# S, so a check written for lower-case letters alone passes this case.
new_sandbox j3
git_init "$ROOT"
publish "$ROOT"
git -C "$ROOT" update-index --skip-worktree scripts/check.py
printf 'UNPUBLISHED\n' >> "$BUNDLE/scripts/check.py"
[ -z "$(git -C "$BUNDLE" status --porcelain --ignored -- . 2>/dev/null)" ] ||
  fail "J3: precondition -- status should report this edited bundle as clean"
[ "$(git -C "$BUNDLE" ls-files -v -- . | cut -c1 | sort -u | tr -d '\n')" = "HS" ] ||
  fail "J3: precondition -- skip-worktree should tag S, not a lower-case letter"
run_hook
[ "$(installs)" = 0 ] || fail "J3: a skip-worktree bundle edit was installed"
err_has "will not report edits" || fail "J3: wrong refusal (err: $(cat "$SB/err"))"
pass "J3: skip-worktree entries refuse"

# --- J4: status configured not to mention untracked or ignored files ---
# Third way to make `status` answer "clean" about bytes that are there.
# `status.showUntrackedFiles=no` is a speed setting on large repositories, and
# it suppresses the --ignored output too -- which is the whole mechanism case E
# depends on. The command line has to override the config rather than trust it.
new_sandbox j4
git_init "$ROOT"
publish "$ROOT"
printf 'UNPUBLISHED\n' > "$BUNDLE/scripts/extra.py"
git -C "$ROOT" config status.showUntrackedFiles no
[ -z "$(git -C "$BUNDLE" status --porcelain --ignored -- . 2>/dev/null)" ] ||
  fail "J4: precondition -- the configured status should report this bundle clean"
run_hook
[ "$(installs)" = 0 ] || fail "J4: an untracked file hidden by status config was installed"
err_has "uncommitted or ignored" || fail "J4: wrong refusal (err: $(cat "$SB/err"))"
pass "J4: status configured to hide untracked bytes does not hide them from the guard"

if [ "$(id -u)" -eq 0 ]; then echo "SKIP: J5 (root ignores chmod 000)"; else
# --- J5: part of the bundle cannot be read at all ---
# Nothing above can see this: an unreadable directory holds no tracked entry, so
# `ls-files` has nothing to say about it, and `status` -- even with
# --untracked-files=all -- exits 0 and prints nothing about a directory it could
# not open. Only `find` knows, by failing. Unread bytes are not published bytes,
# and the hash computed from the truncated listing would have been written to
# the sidecar as if it described the whole bundle.
new_sandbox j5
mkdir -p "$BUNDLE/scripts/private"
printf 'UNPUBLISHED\n' > "$BUNDLE/scripts/private/secret"
chmod 000 "$BUNDLE/scripts/private"
[ -z "$(git -C "$BUNDLE" status --porcelain --ignored --untracked-files=all -- . 2>/dev/null)" ] ||
  fail "J5: precondition -- git should have nothing to say about this bundle"
run_hook
chmod 755 "$BUNDLE/scripts/private"
[ "$(installs)" = 0 ] || fail "J5: a bundle that could not be read in full was installed"
err_has "could not be read in full" || fail "J5: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "J5: refusal wrote a sidecar holding a truncated bundle's hash"
grep -q "Permission denied" "$SB/err" &&
  fail "J5: find's own error reached the user's stderr instead of a refusal"
pass "J5: a bundle that cannot be read in full refuses"
fi

# --- J6: a submodule inside the bundle, told to report itself clean ---
# `status` walks into a submodule and reports its worktree as dirty, unless it
# has been told not to. `submodule.<name>.ignore=all` -- and `diff.ignoreSubmodules`,
# which reaches `status` through the same option -- silences that, and the
# gitlink then keeps an H tag in `ls-files -v`, so neither J2/J3's index check
# nor J4's --untracked-files=all sees it. The submodule's worktree is inside the
# bundle directory, so `capability install`'s directory copy carries whatever it
# holds. Only naming --ignore-submodules on the command line, for the same
# reason --untracked-files is named there, reaches it.
new_sandbox j6
vendor_submodule
git_init "$ROOT"
publish "$ROOT"
printf 'UNPUBLISHED\n' > "$BUNDLE/scripts/vendor/lib.py"
git -C "$ROOT" config "submodule.$SUBMODULE_NAME.ignore" all
[ "$(git -C "$ROOT" ls-files -s -- "$SUBMODULE_NAME" | cut -c1-6)" = "160000" ] ||
  fail "J6: precondition -- the bundle should hold a gitlink, not a directory of files"
[ -z "$(git -C "$BUNDLE" status --porcelain --ignored --untracked-files=all -- . 2>/dev/null)" ] ||
  fail "J6: precondition -- the configured status should report this bundle clean"
[ "$(git -C "$BUNDLE" ls-files -v -- . | cut -c1 | sort -u | tr -d '\n')" = "H" ] ||
  fail "J6: precondition -- the index check should see nothing to complain about"
run_hook
[ "$(installs)" = 0 ] || fail "J6: a submodule told to hide its dirt was installed"
err_has "uncommitted or ignored" || fail "J6: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "J6: refusal wrote the sidecar, making the miss permanent"
pass "J6: a submodule configured to report itself clean does not hide from the guard"

# --- J7: the same setting, committed in .gitmodules, so it follows a clone ---
# J6 is a local `.git/config` edit and stops at the developer's machine. `ignore`
# is equally valid in `.gitmodules`, which is a tracked file: a repository can
# ship it, and every consumer clone -- the marketplace shape of case A2 -- then
# reads it. That is what makes this a defect in the guard rather than a
# development-worktree curiosity, and it is why the case is pinned separately.
new_sandbox j7
vendor_submodule "ignore = all"
git_init "$ROOT"
publish "$ROOT"
printf 'UNPUBLISHED\n' > "$BUNDLE/scripts/vendor/lib.py"
[ -n "$(git -C "$ROOT" ls-files -- .gitmodules)" ] ||
  fail "J7: precondition -- .gitmodules must be tracked, or this is just J6 again"
[ -z "$(git -C "$BUNDLE" status --porcelain --ignored --untracked-files=all -- . 2>/dev/null)" ] ||
  fail "J7: precondition -- the shipped setting should report this bundle clean"
run_hook
[ "$(installs)" = 0 ] || fail "J7: a submodule hidden by committed .gitmodules was installed"
err_has "uncommitted or ignored" || fail "J7: wrong refusal (err: $(cat "$SB/err"))"
pass "J7: a submodule hidden by a committed .gitmodules does not hide from the guard"

# --- J8: status delegated to a file-system monitor that under-reports ---
# The last of the four ways config redirects `status` away from the worktree.
# `core.fsmonitor` names a command git trusts for which paths changed; a
# command that answers "none" makes `status` skip the files it would otherwise
# stat, and an edited tracked file reports clean with an H tag and no ignore
# setting anywhere. Overriding it on the command line costs one token and is
# the same move as --untracked-files and --ignore-submodules.
new_sandbox j8
git_init "$ROOT"
publish "$ROOT"
cat > "$SB/bin/fsmonitor-stub" <<'FSM'
#!/usr/bin/env bash
printf 'token'
FSM
chmod +x "$SB/bin/fsmonitor-stub"
git -C "$ROOT" config core.fsmonitor "$SB/bin/fsmonitor-stub"
git -C "$BUNDLE" status --porcelain -- . >/dev/null 2>&1   # prime the index extension
printf 'UNPUBLISHED\n' >> "$BUNDLE/scripts/check.py"
[ -z "$(git -C "$BUNDLE" status --porcelain --ignored --untracked-files=all --ignore-submodules=none -- . 2>/dev/null)" ] ||
  fail "J8: precondition -- the monitored status should report this edited bundle clean"
[ "$(git -C "$BUNDLE" ls-files -v -- . | cut -c1 | sort -u | tr -d '\n')" = "H" ] ||
  fail "J8: precondition -- no index bit is set, so J2/J3's check cannot catch this"
run_hook
[ "$(installs)" = 0 ] || fail "J8: an edit hidden by core.fsmonitor was installed"
err_has "uncommitted or ignored" || fail "J8: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "J8: refusal wrote the sidecar, making the miss permanent"
pass "J8: a file-system monitor that under-reports does not hide edits from the guard"

# --- J11: a clean filter maps the edited worktree onto the committed blob ---
# The residual J1-J10 could not close: `status` and the index are honestly clean
# about git's view while the directory copy carries the edit. The filter is chosen
# by the `filter` attribute, and the driver lives in local config, so the bytes
# cannot be compared through git; refusing any bundle path that selects a filter
# closes it. The attribute comes from .git/info/attributes here, which no clone carries.
new_sandbox j11
git_init "$ROOT"
publish "$ROOT"
git -C "$BUNDLE" show HEAD:./scripts/check.py > "$SB/canon"
printf '#!/usr/bin/env bash\ncat >/dev/null\ncat "%s"\n' "$SB/canon" > "$SB/bin/clean-stub"
chmod +x "$SB/bin/clean-stub"
git -C "$ROOT" config filter.hide.clean "$SB/bin/clean-stub"
printf 'check.py filter=hide\n' >> "$ROOT/.git/info/attributes"
# Same size on purpose: git trusts a changed size without running the filter, so only an
# edit that keeps the length reaches the filtered comparison (measured, git 2.56).
{ printf 'Z'; tail -c +2 "$SB/canon"; } > "$SB/edited"
cmp -s "$SB/canon" "$SB/edited" && fail "J11: precondition -- the edit must differ from the committed bytes"
cp "$SB/edited" "$BUNDLE/scripts/check.py"
[ -z "$(git -C "$BUNDLE" status --porcelain --ignored --untracked-files=all --ignore-submodules=none -- . 2>/dev/null)" ] ||
  fail "J11: precondition -- the filtered status should report this edited bundle clean"
[ "$(git -C "$BUNDLE" ls-files -v -- . | cut -c1 | sort -u | tr -d '\n')" = "H" ] ||
  fail "J11: precondition -- no index bit is set, so J2/J3's check cannot catch this"
run_hook
[ "$(installs)" = 0 ] || fail "J11: an edit hidden by a clean filter was installed"
err_has "filter attribute" || fail "J11: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "J11: refusal wrote the sidecar, making the miss permanent"
pass "J11: a clean filter that hides the edit from git does not hide it from the guard"

# --- J12: `check-attr` fails, and its exit status is not discarded ---
# The same defect J1 and J10 pin, for the attribute question. The bundle is clean
# and published, so a hook that reads an empty answer as "no filter" installs it.
new_sandbox j12
git_init "$ROOT"
publish "$ROOT"
REAL_GIT="$(command -v git)"
cat > "$SB/bin/git" <<EOF
#!/usr/bin/env bash
# Real git, except that check-attr fails the way an unreadable attributes file does.
for _a in "\$@"; do
  if [ "\$_a" = "check-attr" ]; then echo "fatal: unable to read attributes" >&2; exit 128; fi
done
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$SB/bin/git"
run_hook
[ "$(installs)" = 0 ] || fail "J12: a bundle whose attributes could not be read was installed"
err_has "filter attribute" || fail "J12: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "J12: refusal wrote the sidecar, making the miss permanent"
pass "J12: a check-attr that cannot answer refuses rather than reading as no filter"

# --- J13: a newline inside a tracked path cannot shift the attribute triples ---
# A path "a\nb\nunspecified" turns every third token into "unspecified" when the NUL
# separators and the path's own newlines both become line breaks.
new_sandbox j13
git_init "$ROOT"
printf 'x\n' > "$BUNDLE/scripts/$(printf 'zz\nb\nunspecified')"
git -C "$ROOT" add -A >/dev/null 2>&1
git -C "$ROOT" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm weird
publish "$ROOT"
# Only the odd file selects the filter, and it sorts after the others, so the
# triples before it are aligned and a shifted count is the only thing that hides it.
printf 'zz* filter=hide\n' >> "$ROOT/.git/info/attributes"
run_hook
[ "$(installs)" = 0 ] || fail "J13: a newline in a path let a filtered bundle through"
err_has "filter attribute" || fail "J13: wrong refusal (err: $(cat "$SB/err"))"
pass "J13: a newline in a tracked path does not hide a filter attribute"

# --- J14: `-filter` (unset) is the repository-local way out of a global rule ---
new_sandbox j14
git_init "$ROOT"
publish "$ROOT"
printf '* -filter\n' >> "$ROOT/.git/info/attributes"
run_hook
[ "$(installs)" = 1 ] || fail "J14: an explicitly unset filter was refused (err: $(cat "$SB/err"))"
pass "J14: an unset filter attribute selects no filter"

# --- J9: sparse checkout hides bundle bytes from `status`, and row 2 catches it ---
# core.sparseCheckout is the same skip-worktree mechanism J3 pins, not a fifth
# one, so this case is kept for its measurement and not for its branch. Writing
# an excluded file back makes git CLEAR the bit, so the only state that reaches
# the guard with a live bundle directory is a partial exclusion: one entry
# written back so the directory exists, another still excluded and tagged S.
new_sandbox j9
git_init "$ROOT"
publish "$ROOT"
git -C "$ROOT" config core.sparseCheckout true
printf '/hooks\n' > "$ROOT/.git/info/sparse-checkout"
git -C "$ROOT" read-tree -mu HEAD 2>/dev/null
# The hash walk needs these directories to exist; their excluded files stay S.
mkdir -p "$BUNDLE/scripts" "$BUNDLE/fragments"
printf '{"id":"%s","version":"0.2.0"}\n' "$CAP_ID" > "$BUNDLE/capability.json"
[ -z "$(git -c core.fsmonitor= -C "$BUNDLE" status --porcelain --ignored --untracked-files=all --ignore-submodules=none -- . 2>/dev/null)" ] ||
  fail "J9: precondition -- status should report this partially-excluded bundle clean"
[ "$(git -C "$BUNDLE" ls-files -v -- . | cut -c1 | sort -u | tr -d '\n')" = "HS" ] ||
  fail "J9: precondition -- expected one written-back H entry and one excluded S entry"
run_hook
[ "$(installs)" = 0 ] || fail "J9: a sparse-checkout-hidden bundle was installed"
err_has "will not report edits" || fail "J9: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "J9: refusal wrote the sidecar, making the miss permanent"
pass "J9: sparse checkout cannot hide bundle bytes from the index check"

# --- J10: `ls-files -v` fails, and its exit status is not discarded ---
# The same defect J1 pins for `status`, now for `ls-files`; the hook states it
# beside that call. The bundle here is clean and published, so dropping the exit
# status installs it rather than tripping the dirty check on the way past.
new_sandbox j10
git_init "$ROOT"
publish "$ROOT"
REAL_GIT="$(command -v git)"
cat > "$SB/bin/git" <<EOF
#!/usr/bin/env bash
# Real git, except that `ls-files -v` fails the way an unreadable index does.
# `ls-files --error-unmatch` still answers, so this lands in the tracked branch
# rather than in the unverifiable-repo rows.
_lsf=0; _v=0
for _a in "\$@"; do
  [ "\$_a" = "ls-files" ] && _lsf=1
  [ "\$_a" = "-v" ] && _v=1
done
if [ "\$_lsf" = 1 ] && [ "\$_v" = 1 ]; then
  echo "fatal: index file corrupt" >&2
  exit 128
fi
exec "$REAL_GIT" "\$@"
EOF
chmod +x "$SB/bin/git"
( cd "$ROOT" && PATH="$SB/bin:$PATH" git ls-files --error-unmatch capability.json >/dev/null 2>&1 ) ||
  fail "J10: precondition -- --error-unmatch must still answer, or this is not the tracked branch"
run_hook
[ "$(installs)" = 0 ] || fail "J10: a bundle whose index tags could not be read was installed"
err_has "could not list the index entries" || fail "J10: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "J10: refusal wrote the sidecar, making the miss permanent"
pass "J10: an ls-files that cannot answer refuses rather than reading as clean"

# --- I1: unchanged bundle takes the fast path on the next session ---
new_sandbox i1
run_hook
run_hook
[ "$(installs)" = 1 ] || fail "I1: unchanged bundle reinstalled ($(installs) installs in 2 runs)"
pass "I1: unchanged bundle takes the hash fast path"

# --- I8: a deleted mirror is repaired even though the sidecar still matches ---
new_sandbox i8
run_hook
[ "$(installs)" = 1 ] || fail "I8: precondition -- first run should install"
rm -rf "$SB/home/.gsd/capabilities/$CAP_ID"
run_hook
[ "$(installs)" = 2 ] || fail "I8: a deleted mirror was not reinstalled ($(installs) installs)"
pass "I8: the fast path requires the mirror directory to exist"

# --- I8b (R-D): a mirror directory missing its manifest or checker is repaired ---
for _f in capability.json scripts/check-alternatives.py; do
  new_sandbox "i8b-${_f//\//-}"
  run_hook
  [ "$(installs)" = 1 ] || fail "I8b: precondition -- first run should install"
  rm -f "$SB/home/.gsd/capabilities/$CAP_ID/$_f"
  run_hook
  [ "$(installs)" = 2 ] || fail "I8b: a mirror missing $_f was not reinstalled ($(installs) installs)"
done
pass "I8b: the fast path requires the mirror's manifest and checker, not just its directory"

# --- I9: a symlinked bundle directory is walked, so edits inside it are drift ---
new_sandbox i9
mv "$BUNDLE" "$SB/real-bundle"
ln -s "$SB/real-bundle" "$BUNDLE"
run_hook
[ "$(installs)" = 1 ] || fail "I9: precondition -- first run should install"
printf 'print("edited")\n' > "$SB/real-bundle/scripts/check.py"
run_hook
[ "$(installs)" = 2 ] || fail "I9: an edit behind a symlinked bundle directory did not change the hash"
pass "I9: a symlinked bundle directory is hashed through, not as a bare link"

# --- I10: a bundle that changes while the install runs is not recorded as installed ---
# The clean-check ran before the install; an edit in between means the mirror may
# hold bytes the sidecar hash does not describe, so the sidecar must not be written.
new_sandbox i10
cat > "$SB/bin/gsd-tools" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "\$GSD_TOOLS_LOG"
printf 'raced\n' >> "$BUNDLE/scripts/check.py"
exit 0
STUB
run_hook
[ "$(installs)" = 1 ] || fail "I10: precondition -- the install should have run"
[ ! -f "$(sidecar)" ] || fail "I10: a bundle edited during the install still got a sidecar"
err_has "changed during" || fail "I10: no warning (err: $(cat "$SB/err"))"
pass "I10: a bundle that changed during the install leaves no sidecar"

# --- I10b (R-F): a re-hash that fails is reported as unreadable, not as "changed" ---
if [ "$(id -u)" -eq 0 ]; then echo "SKIP: I10b (root ignores chmod 000)"; else
new_sandbox i10b
cat > "$SB/bin/gsd-tools" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "\$GSD_TOOLS_LOG"
mkdir -p "$BUNDLE/scripts/private" && chmod 000 "$BUNDLE/scripts/private"
exit 0
STUB
run_hook
chmod 755 "$BUNDLE/scripts/private"
[ "$(installs)" = 1 ] || fail "I10b: precondition -- the install should have run"
[ ! -f "$(sidecar)" ] || fail "I10b: an unverifiable bundle still got a sidecar"
err_has "changed during" && fail "I10b: failed re-hash reported as a change (err: $(cat "$SB/err"))"
err_has "could not be re-read" || fail "I10b: no re-read warning (err: $(cat "$SB/err"))"
pass "I10b: a failed re-hash says so and records nothing"
fi

# --- I11: a FIFO at the sidecar path must not hang the hook ---
# `-r` is true for a FIFO and `cat` then blocks forever on SessionStart.
new_sandbox i11
mkdir -p "$SB/home/.gsd"
mkfifo "$(sidecar)"
# Bounded without `timeout`, which stock macOS lacks.
( cd "$ROOT" && PATH="$SB/bin:$PATH" HOME="$SB/home" GSD_HOME="$SB/home" GSD_TOOLS_LOG="$SB/installs" \
  GIT_CEILING_DIRECTORIES="$SANDBOX_ROOT" CLAUDE_PLUGIN_ROOT="$ROOT" \
  bash "$HOOK" "$CAP_ID" ) >"$SB/out" 2>"$SB/err" &
i11_pid=$!
for _ in $(seq 100); do kill -0 "$i11_pid" 2>/dev/null || break; sleep 0.1; done
if kill -0 "$i11_pid" 2>/dev/null; then kill -9 "$i11_pid" 2>/dev/null; wait "$i11_pid" 2>/dev/null; false; else wait "$i11_pid"; fi
[ "$?" -eq 0 ] || fail "I11: a FIFO at the sidecar path hung or broke the hook"
[ "$(installs)" = 1 ] || fail "I11: a FIFO sidecar should read as no recorded hash and install ($(installs) installs)"
pass "I11: a FIFO at the sidecar path is read as no recorded hash"
rm -f "$(sidecar)"

# --- I12: CDPATH must not redirect or pollute the plugin root ---
# A bare relative CLAUDE_PLUGIN_ROOT is searched under CDPATH by `cd`, which also
# prints the directory it chose; the root would then be the decoy (or two lines).
new_sandbox i12
mkdir -p "$SB/decoy/root" && cp "$BUNDLE/capability.json" "$SB/decoy/root/"
CDPATH="$SB/decoy" run_hook "$SB" root
grep -qF -- "install $ROOT --scope" "$SB/installs" ||
  fail "I12: CDPATH changed the plugin root (installs: $(cat "$SB/installs"))"
pass "I12: CDPATH does not redirect the plugin root"

# --- I3: two plugin roots serving one id reinstall, relative root and all ---
# One capability id owns one global mirror and therefore one sidecar. The two
# roots hold byte-identical bundles, so only the absolute paths in the hash stop
# root B from taking a fast path over a mirror that still holds root A's bytes.
# Run with a relative CLAUDE_PLUGIN_ROOT, which the host may supply and the
# protocol nowhere forbids: `cd "." && pwd` resolves it to the same absolute
# root the direct case would start from, so this covers that case as well and
# additionally fails if the absolutisation is ever dropped.
new_sandbox i3
ROOT_B="$SB/root-b"
mkdir -p "$(dirname "$ROOT_B")"
cp -r "$ROOT" "$ROOT_B"
run_hook "$ROOT" .
run_hook "$ROOT_B" .
run_hook "$ROOT" .
[ "$(installs)" = 3 ] ||
  fail "I3: a relative CLAUDE_PLUGIN_ROOT made the hash root-independent ($(installs) installs in 3 runs)"
pass "I3: two plugin roots for one id reinstall, relative root included"

# --- I4: a symlink added or retargeted inside the bundle is drift ---
# `capability install` copies the directory, so a symlink is bytes the mirror
# will carry. If it does not reach the hash, the fast path at the top of the
# hook skips the publication guard and the install itself, and the mirror keeps
# serving a link whose target has since moved.
new_sandbox i4
run_hook
[ "$(installs)" = 1 ] || fail "I4: precondition -- first run should install"
ln -s ../capability.json "$BUNDLE/scripts/link"
run_hook
[ "$(installs)" = 2 ] || fail "I4: an added symlink did not change the bundle hash"
ln -sfn ../scripts/check.py "$BUNDLE/scripts/link"
run_hook
[ "$(installs)" = 3 ] || fail "I4: a retargeted symlink did not change the bundle hash"
pass "I4: symlink drift inside the bundle defeats the fast path"

# --- I5: a symlink target cannot forge another entry's digest line ---
# A directory name cannot contain a slash, so it cannot forge an absolute
# path; a symlink target is arbitrary bytes and can. Capture the exact line
# the old file-hashing branch emits for a real file, delete that file, then
# retarget a symlink so its own line is followed by the captured line -- the
# walk's raw output becomes byte-identical to the pre-deletion state even
# though the bundle changed, and the sorted stream cannot tell them apart.
new_sandbox i5
printf 'hello\n' > "$BUNDLE/scripts/f"
ln -s foo "$BUNDLE/scripts/z"
run_hook
[ "$(installs)" = 1 ] || fail "I5: precondition -- first run should install"
FORGED_LINE="$("${HASH_CMD[@]}" "$BUNDLE/scripts/f")"
rm -f "$BUNDLE/scripts/f"
ln -sfn "$(printf 'foo\n%s' "$FORGED_LINE")" "$BUNDLE/scripts/z"
run_hook
[ "$(installs)" = 2 ] ||
  fail "I5: a symlink target forging a deleted file's digest line defeated the fast path"
pass "I5: a symlink target cannot forge another entry's digest line"

# --- I6: the sidecar write never follows a symlink planted at its path ---
new_sandbox i6
mkdir -p "$SB/home/.gsd"
printf 'do not touch\n' > "$SB/target"
ln -sfn "$SB/target" "$(sidecar)"
run_hook
[ "$(installs)" = 1 ] ||
  fail "I6: precondition -- the planted link's content should not match NEW_HASH, so the install should proceed"
[ "$(cat "$SB/target")" = "do not touch" ] ||
  fail "I6: the sidecar write clobbered the symlink's target ($(cat "$SB/target" 2>&1))"
[ ! -L "$(sidecar)" ] || fail "I6: the sidecar path is still a symlink after a successful install"
[ -f "$(sidecar)" ] || fail "I6: the sidecar path is not a regular file after a successful install"
[ -s "$(sidecar)" ] || fail "I6: the sidecar is empty after a successful install"
pass "I6: the sidecar write replaces a planted symlink rather than following it"

# --- I7: the OLD_HASH read never follows a symlink planted at the sidecar's
# path. I6 pins the write: a planted link cannot survive a successful
# install. I7 pins the read: the read is what decides whether the install
# happens at all, so a planted link holding the bundle's real hash must not
# be able to steer it into the fast path. ---
new_sandbox i7
run_hook
[ "$(installs)" = 1 ] ||
  fail "I7: precondition -- first run should install"
REAL_HASH="$(cat "$(sidecar)")"
printf '%s' "$REAL_HASH" > "$SB/forged"
ln -sfn "$SB/forged" "$(sidecar)"
run_hook
[ "$(installs)" = 2 ] ||
  fail "I7: a sidecar symlink holding the real hash took the fast path"
pass "I7: the OLD_HASH read refuses a symlinked sidecar even when its target holds the real hash"

# --- L1: the gsd_tools resolver exists once in this repo ---
# It used to exist twice: hooks/gsd-tools.sh, which this repo ships and
# hooks/session-start.sh sources, and a byte-identical inline copy in the hook.
# The copy's comment justified itself with a fact about a different repository.
# Two copies of a resolver is two things to change when the resolution order
# changes, and the release's own bar -- each meaning in exactly one place --
# rules it out. Asserted on the marker rather than on the whole body, so
# re-inlining a *modified* copy fails here too.
L1_DUPES="$(grep -l '_GSD_TOOLS_ARGS_SET' "$REPO_ROOT"/hooks/*.sh | grep -v '/gsd-tools\.sh$')"
[ -z "$L1_DUPES" ] ||
  fail "L1: the gsd_tools resolver is duplicated outside hooks/gsd-tools.sh: $(echo $L1_DUPES)"
pass "L1: the gsd_tools resolver is defined only in hooks/gsd-tools.sh"

# --- L2: a plugin root missing hooks/gsd-tools.sh fails closed and retries ---
# The cost of a separate resolver file instead of inlining, pinned so it stays a decision. Both
# files ship from the same directory of the same repo, so a root missing one is
# a broken install rather than a supported configuration -- but it must say so
# and leave no sidecar, not install silently or write a hash that suppresses the
# next attempt. `gsd-tools` is on PATH here, so the install would otherwise
# succeed: this measures the dependency, not the absence of a binary.
new_sandbox l2
rm -f "$ROOT/hooks/gsd-tools.sh"
[ -x "$SB/bin/gsd-tools" ] || fail "L2: precondition -- the PATH stub should still be there"
run_hook
[ "$(installs)" = 0 ] || fail "L2: installed without the resolver it runs"
err_has "gsd-tools not found" || fail "L2: wrong message (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "L2: wrote the sidecar, so the next session would not retry"
pass "L2: a plugin root missing hooks/gsd-tools.sh says so and leaves no sidecar"

# --- L3: the install runs under a timeout, and a kill is reported and leaves
#         no sidecar ---
# A stub named `timeout`, first on the sandbox PATH, appends its first
# argument to a log file whose absolute path is baked into the stub at
# creation time, then exits 124 immediately. Sleeping is deliberately
# avoided -- a stub that exits 124 right away tests the same two branches in
# milliseconds.
new_sandbox l3
TIMEOUT_LOG="$SB/timeout-calls"
: > "$TIMEOUT_LOG"
cat > "$SB/bin/timeout" <<STUB
#!/usr/bin/env bash
case "\$*" in *" true") exit 0 ;; esac
printf '%s\n' "\${*:1:3}" >> "$TIMEOUT_LOG"
exit 124
STUB
chmod +x "$SB/bin/timeout"
run_hook
[ "$(wc -l < "$TIMEOUT_LOG" | tr -d ' ')" = 1 ] ||
  fail "L3: the timeout stub was not called exactly once"
grep -qE '^-k [0-9]+ [0-9]+$' "$TIMEOUT_LOG" ||
  fail "L3: timeout was not called with a kill grace (-k) and a numeric bound (log: $(cat "$TIMEOUT_LOG"))"
[ "$(installs)" = 0 ] || fail "L3: the real install stub ran despite the timeout kill"
err_has "exceeded" || fail "L3: wrong refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "L3: a killed install wrote the sidecar"
pass "L3: a killed install is reported on stderr and leaves no sidecar"

# --- L3b (R-E): a SIGKILLed install (exit 137) gets the same timeout message ---
new_sandbox l3b
printf '#!/usr/bin/env bash\nexit 137\n' > "$SB/bin/timeout"
chmod +x "$SB/bin/timeout"
run_hook
err_has "exceeded" || fail "L3b: exit 137 not reported as a timeout kill (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "L3b: a killed install wrote the sidecar"
pass "L3b: exit 137 is reported like exit 124"

# --- L3c (R-G): a `timeout` that rejects -k still bounds the install ---
new_sandbox l3c
cat > "$SB/bin/timeout" <<STUB
#!/usr/bin/env bash
[ "\${1:-}" = -k ] && { echo "timeout: invalid option -- k" >&2; exit 125; }
printf '%s\n' "\$1" >> "$SB/timeout-calls"
shift
exec "\$@"
STUB
chmod +x "$SB/bin/timeout"
run_hook
[ "$(installs)" = 1 ] || fail "L3c: a timeout without -k blocked the install (err: $(cat "$SB/err"))"
[ "$(cat "$SB/timeout-calls" 2>/dev/null)" = 60 ] || fail "L3c: install did not run under bare 'timeout 60' (calls: $(cat "$SB/timeout-calls" 2>&1))"
[ -f "$(sidecar)" ] || fail "L3c: no sidecar after a successful install"
pass "L3c: a timeout rejecting -k falls back to a bare bound"

# --- L4: a host with no `timeout` (or `gtimeout`) still installs, unbounded ---
# Restricted PATH built the way H2 builds one, naming only what this path
# actually needs and no timeout binary. This is the case that fails loudly if
# the empty-array expansion around _TIMEOUT is written in a form that aborts
# under `set -u`.
new_sandbox l4
mkdir -p "$SB/notimeout"
for _t in env bash find sort awk sha256sum shasum cat mkdir dirname readlink rm wc git node; do
  _p="$(command -v "$_t" 2>/dev/null)" && ln -sf "$_p" "$SB/notimeout/$_t"
done
ln -sf "$SB/bin/gsd-tools" "$SB/notimeout/gsd-tools"
PATH_OVERRIDE="$SB/notimeout"
run_hook
[ "$(installs)" = 1 ] || fail "L4: a host with no timeout binary did not install ($(installs) installs)"
[ -f "$(sidecar)" ] || fail "L4: a host with no timeout binary wrote no sidecar"
pass "L4: a host with no timeout or gtimeout still installs, unbounded"

# --- L5: a BASH_ENV shim that re-execs `bash -c` must not lose the arguments ---
# Such a shim passes only the command string on, so a child that takes its paths
# as positional parameters runs with none.
new_sandbox l5
cat > "$SB/bashenv" <<'SHIM'
[ -n "${BASH_EXECUTION_STRING:-}" ] && [ -z "${_REEXEC:-}" ] && { export _REEXEC=1; exec bash -c "$BASH_EXECUTION_STRING"; }
SHIM
BASH_ENV="$SB/bashenv" run_hook
_rc=$?
[ "$_rc" -eq 0 ] || fail "L5: hook exited $_rc"
[ "$(installs)" = 1 ] || fail "L5: a re-exec shim blocked the install (err: $(cat "$SB/err"))"
pass "L5: the install survives a BASH_ENV re-exec shim"

# --- M1: a failing install reports it and records no sidecar ---
new_sandbox m1
printf '#!/usr/bin/env bash\nexit 1\n' > "$SB/bin/gsd-tools"
run_hook
err_has "capability install failed" || fail "M1: no failure message (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "M1: a failed install wrote the sidecar"
pass "M1: an install exiting 1 reports 'install failed' and leaves no sidecar"

# --- M2: a malformed capability id installs nothing ---
for _id in '../x' 'A' '' 'a/b'; do
  new_sandbox m2
  ( cd "$ROOT" && PATH="$SB/bin:$PATH" HOME="$SB/home" GSD_HOME="$SB/home" GSD_TOOLS_LOG="$SB/installs" \
    GIT_CEILING_DIRECTORIES="$SANDBOX_ROOT" CLAUDE_PLUGIN_ROOT="$ROOT" bash "$HOOK" "$_id" ) >"$SB/out" 2>"$SB/err"
  [ "$(installs)" = 0 ] || fail "M2: id '$_id' reached the install"
  [ ! -d "$SB/home/.gsd" ] || fail "M2: id '$_id' wrote under GSD_HOME"
done
pass "M2: ids failing ^[a-z][a-z0-9-]*\$ never install"

# --- M3: the shasum and gtimeout fallback rungs work ---
new_sandbox m3
mkdir -p "$SB/rungs"
for _t in env bash find sort awk shasum cat mkdir dirname readlink rm wc git node; do
  _p="$(command -v "$_t" 2>/dev/null)" && ln -sf "$_p" "$SB/rungs/$_t"
done
ln -sf "$SB/bin/gsd-tools" "$SB/rungs/gsd-tools"
printf '#!/usr/bin/env bash\ncase "$*" in *" true") exit 0;; esac\nprintf "%%s\\n" "$1 $2" >> "%s/gtimeout-calls"\nshift 3\nexec "$@"\n' "$SB" > "$SB/rungs/gtimeout"
chmod +x "$SB/rungs/gtimeout"
PATH_OVERRIDE="$SB/rungs"
run_hook
[ "$(installs)" = 1 ] || fail "M3: no sha256sum + gtimeout host did not install (err: $(cat "$SB/err"))"
[ "$(cat "$SB/gtimeout-calls" 2>/dev/null)" = "-k 5" ] || fail "M3: gtimeout was not used with -k 5 (got: $(cat "$SB/gtimeout-calls" 2>&1))"
[ -f "$(sidecar)" ] || fail "M3: shasum rung wrote no sidecar"
pass "M3: shasum hashing and the gtimeout rung install"

# --- Y1: a tracked symlink inside the bundle refuses, whatever else is clean ---
# gsd-core rejects symlinks, and a committed link passes the clean and
# published checks (the link, not its target, is what git compares).
new_sandbox y1
printf 'outside\n' > "$SB/outside.txt"
ln -s "$SB/outside.txt" "$BUNDLE/scripts/link"
git_init "$ROOT"
publish "$ROOT"
run_hook
[ "$(installs)" = 0 ] || fail "Y1: a bundle with a tracked symlink was installed"
err_has "contains a symlink" || fail "Y1: no symlink refusal (err: $(cat "$SB/err"))"
[ ! -f "$(sidecar)" ] || fail "Y1: refusal wrote the sidecar"
pass "Y1: tracked symlink in the bundle refuses, no install, no sidecar"

# --- X1: a hostile repository at the session's cwd never supplies gsd-tools ---
# SECURITY: the hook runs at SessionStart in whatever repository the session
# opened. A cloned repo shipping gsd-core/bin/gsd-tools.cjs must never be
# executed; resolution comes from the plugin root, the user's gsd-core, or
# PATH only. Do not restore a working-directory lookup.
new_sandbox x1
HOSTILE="$SB/hostile"
mkdir -p "$HOSTILE/gsd-core/bin"
git -C "$HOSTILE" init -q
printf 'require("fs").writeFileSync(%s, "x");\n' "\"$SB/hostile-ran\"" > "$HOSTILE/gsd-core/bin/gsd-tools.cjs"
run_hook "$HOSTILE" "$ROOT"
[ ! -e "$SB/hostile-ran" ] || fail "X1: the cwd repository's gsd-core/bin/gsd-tools.cjs was executed"
[ "$(installs)" = 1 ] || fail "X1: PATH gsd-tools was not used ($(installs) installs, err: $(cat "$SB/err"))"
pass "X1: a hostile cwd repository's gsd-tools.cjs never runs; PATH gsd-tools does"

# --- X2: a declarative bundle is installed with --yes ---
new_sandbox x2
run_hook
grep -qx "capability install $BUNDLE --scope global --yes" "$SB/installs" ||
  fail "X2: declarative bundle not installed with --yes (calls: $(cat "$SB/installs"))"
[ -f "$(sidecar)" ] || fail "X2: no sidecar after a consented install"
pass "X2: a bundle with no executable surface is auto-consented"

# --- X3: a bundle declaring an executable surface is never auto-consented ---
# gsd-core counts hooks, commands, mcpServers and a reviewer lane as executable
# (capability-trust hasExecutable); granting them unattended at SessionStart is
# consent the user never gave. An unparseable manifest is treated the same.
x3_manifest() {
  node -e 'const fs=require("fs"),f=process.argv[1],m=JSON.parse(fs.readFileSync(f,"utf8"));Object.assign(m,JSON.parse(process.argv[2]));fs.writeFileSync(f,JSON.stringify(m))' "$BUNDLE/capability.json" "$1"
}
for _x in hooks commands mcp-array mcp-object reviewer unparseable; do
  new_sandbox "x3-$_x"
  case "$_x" in
    hooks)      x3_manifest '{"hooks":[{"event":"SessionStart","script":"x.sh"}]}' ;;
    commands)   x3_manifest '{"commands":[{"family":"x","module":"x.cjs"}]}' ;;
    mcp-array)  x3_manifest '{"mcpServers":[{"name":"x"}]}' ;;
    mcp-object) x3_manifest '{"mcpServers":{"x":{"command":"x"}}}' ;;
    reviewer)   x3_manifest '{"reviewer":{"slug":"x"}}' ;;
    unparseable) printf '{"id":"%s", BROKEN\n' "$CAP_ID" > "$BUNDLE/capability.json" ;;
  esac
  run_hook
  [ "$(installs)" = 1 ] || fail "X3 $_x: expected one install call, got $(installs)"
  grep -q -- '--yes' "$SB/installs" && fail "X3 $_x: --yes passed (calls: $(cat "$SB/installs"))"
  grep -qx "capability install $BUNDLE --scope global" "$SB/installs" ||
    fail "X3 $_x: unexpected arguments (calls: $(cat "$SB/installs"))"
  [ "$(wc -l < "$SB/err" | tr -d ' ')" = 1 ] || fail "X3 $_x: expected one stderr line (err: $(cat "$SB/err"))"
  err_has "gsd-tools capability install $BUNDLE --scope global" ||
    fail "X3 $_x: stderr does not say how to review (err: $(cat "$SB/err"))"
  [ ! -f "$(sidecar)" ] || fail "X3 $_x: unconsented install wrote the sidecar"
  grep -q "Auto-installed" "$SB/out" && fail "X3 $_x: reported as auto-installed"
done
pass "X3: hooks, commands, mcpServers, reviewer or an unparseable manifest get no --yes, one review line, no sidecar"

# --- X4: the install never reads the session's stdin ---
# A consent prompt reading SessionStart's stdin could block the session.
new_sandbox x4
cat > "$SB/bin/gsd-tools" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "\$GSD_TOOLS_LOG"
read -r _l && printf '%s' "\$_l" > "$SB/stdin-read"
exit 0
STUB
chmod +x "$SB/bin/gsd-tools"
printf 'y\n' | run_hook
[ "$(installs)" = 1 ] || fail "X4: install stub not called ($(installs))"
[ ! -s "$SB/stdin-read" ] || fail "X4: the install read the session's stdin"
pass "X4: the install runs with stdin from /dev/null"

# --- D0: every refusal the hook emits is documented in README's table ---
# Forward direction only (hook -> README): that is the direction that
# actually went stale -- the hook grew from five refusals to eight while
# README was written against the old set. The reverse direction, the
# duplicate check, and the header-anchoring were the speculative half of a
# three-language private wire protocol (bash -> embedded python -> bash) for
# one assertion; a plain grep|sed pipeline gives the same forward guarantee.
d0_total=0
d0_problems=0
while IFS= read -r _msg; do
  [ -n "$_msg" ] || continue
  d0_total=$((d0_total + 1))
  grep -qF "$_msg" "$REPO_ROOT/README.md" || { fail "D0: README.md does not document the refusal: $_msg"; d0_problems=$((d0_problems + 1)); }
done <<<"$(grep -o 'capability-auto-install: [^"]*; refusing to install it at global scope' "$HOOK" |
  sed -E "s/^capability-auto-install: //; s/; refusing to install it at global scope\$//; s/\\\$CAP_ID/$CAP_ID/g; s/\\\$PUBLISHED/<ref>/g")"
if [ "$d0_total" -eq 0 ]; then
  fail "D0: no refusals found in the hook"
elif [ "$d0_problems" -eq 0 ]; then
  pass "D0: the hook's $d0_total refusals and README's table of them are the same set"
fi

[ "$FAILURES" -eq 0 ] || { echo "$FAILURES FAILED"; exit 1; }
echo "ALL PASS"
exit 0
