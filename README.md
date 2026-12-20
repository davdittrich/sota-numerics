# sota-numerics

Make GSD compare mechanisms before execution, then keep numerical precision and measured performance visible through shipping.

`sota-numerics` is an installable [gsd-core](https://github.com/open-gsd/gsd-core) capability, not a fork. It adds four advisory prompts and one blocking plan gate.

## What it changes

| GSD point | Target | Behaviour |
| --- | --- | --- |
| `plan:pre` | planner | Research current mechanisms, compare real alternatives, cite them, rank the decision by performance, simplicity/LOC, ecosystem support, then maintenance cost, write code that goes with the grain of the project's existing conventions, and give every task a bound the executor can check. |
| `plan:post` | gate | Block when an eligible plan lacks the required `Alternatives Considered` structure. |
| `execute:wave:pre` | executor | Derive numeric parameters from the problem, bound every iterative solver or convergence loop and report non-convergence as an error, keep the arithmetic stable, profile before optimising and change the largest cost first, claim a speed gain only when, over 3 or more runs per side, the median gap exceeds the larger of the two run-to-run ranges, name the ceiling of any precision tradeoff, and hold agent-run code and agent-facing prose to the **quiet** and **legible** bars the executor fragment defines. |
| `execute:post` | verifier | Flag:<br>- drift from the chosen mechanism;<br>- dropped edge cases;<br>- a test tolerance loosened or an expected value rewritten without showing the old one was wrong;<br>- unstable substitutions;<br>- hardcoded constants standing in for values that should be derived from first principles or measured;<br>- speed, efficiency or overhead claims that no recorded measurement backs;<br>- speed gains without 3 or more runs per side and a median gap above the larger run-to-run range;<br>- precision claims that no measurement or cited source backs;<br>- an unreachable or unwritten branch;<br>- an argument whose accepted values are undocumented at its definition;<br>- a solver status left unchecked;<br>- agent-invoked code that is not quiet;<br>- prose that is not legible;<br>- code that does not go with the grain of the project's conventions. |
| `ship:pre` | orchestrator | Check that speed, efficiency, and overhead claims have a measurement, that speed gains have 3 or more runs per side with a median gap above the larger run-to-run range, that precision, quiet-output, and legibility claims have a measurement or a cited source, that claims of going with the grain of project convention name the convention followed, and that accepted simplifications state where they break. |

The four prompts are advice. A rendering failure skips that prompt and does not stop the workflow. The `plan:post` check is different: it is blocking, and a missing interpreter, missing script, crash, or 30-second timeout halts planning.

## Install

### Claude Code

```bash
claude plugin marketplace add davdittrich/gsd-beads
claude plugin install sota-numerics@gsd-beads -y
```

### Codex

```bash
codex plugin marketplace add davdittrich/gsd-beads
codex plugin add sota-numerics@gsd-beads
```

The marketplace is `davdittrich/gsd-beads`; its `sota-numerics` entry points at this repository.

The GSD capability itself declares support for every GSD runtime. Automatic startup installation and role banners come from Claude's `SessionStart` and `SubagentStart` hooks. On any host, including one where those hooks never ran, the gate can use a capability bundle at either of these locations:

1. `<project>/.gsd/capabilities/sota-numerics`
2. `${GSD_HOME:-$HOME}/.gsd/capabilities/sota-numerics`

The base `${GSD_HOME:-$HOME}` must be absolute, or the gate blocks. When the global location holds any `capability.json` entry (even a dangling symlink or a directory), the gate runs only the global script; if that script is missing, the gate blocks with the not-found error and never falls back to the project copy. The project copy runs only when no global `capability.json` exists. A repository cannot outrank a global install by shipping its own copy, whatever version it claims.

Shortcut: a development checkout with a newer project copy now loses to a stale global install; reinstall globally (`--scope global`) to test it. Upgrade when gsd exposes a consent-bound path to a project-scope capability.

Without the Claude plugin, install the capability directly; the repository root is the bundle:

```bash
gsd capability install https://github.com/davdittrich/sota-numerics.git#<tag>
```

gsd-core copies the whole checkout into the global capability directory, so the repository must stay free of symlinks.

### What the Claude hooks do

At startup, resume, clear, or compaction, the plugin hashes the capability bundle: `capability.json`, `fragments/` and `scripts/` at the plugin root. Edits elsewhere in the repository (tests, docs, CI) neither trigger a reinstall nor fail the published check below. It installs the bundle at global GSD scope when that hash changed, or when the global mirror's directory, manifest or checker is missing. Subagent spawns never install; they only print role banners. The same hook prints a short steering banner when the capability is enabled and its config lookup succeeds.

A global install publishes those bytes to every project on the machine, so where a repository tracks the bundle, the hook installs only bytes that repository records as published. Where none tracks it, there is nothing to check against and the bytes install unverified. It reads that from the local `origin/HEAD` or `origin/main` ref; it does not contact the remote, so a session start never waits on the network and never fails offline. Anyone who can write that ref can therefore satisfy the check — the guard is aimed at running a plugin out of a development worktree by accident, not at an adversary with write access to your own repository. Every refusal names its reason on stderr, installs nothing, and leaves the recorded hash unwritten, so a later session retries. The bundle walk and `git` itself are checked before anything asks whether a repository tracks the bundle, so a plugin unpacked into a plain directory can hit either.

| It refuses when | stderr says | What clears it |
| --- | --- | --- |
| The bundle directory cannot be walked in full, so the bytes a global mirror would receive are unknown. | `the sota-numerics bundle directory could not be read in full, so what the global mirror would receive cannot be verified` | Make the bundle readable and searchable to the user that runs the session. |
| No working `git` is on `PATH`. | `git is unusable, so sota-numerics bundle provenance cannot be verified` | Install `git`. |
| Git will not open the repository holding the bundle — a root- or service-installed plugin, a shared checkout, a container UID remap — **or** it opens the repository and cannot read its index. One message covers both. | `git cannot read the repository holding the sota-numerics bundle, so its provenance cannot be verified` | Run `git -C <bundle> rev-parse --git-dir` to tell them apart. If it fails, git will not open the repository: add a `safe.directory` entry for the checkout, or re-install the plugin as the user that runs the session. If it prints a path, the repository opened and the index is the unreadable part: `safe.directory` cannot help — make `.git/index` readable, or `git fsck`, or re-clone. |
| `git status` itself fails, so nothing can be said about the worktree bytes. A repository missing the object behind `HEAD`'s tree does this: `status` exits non-zero having printed nothing, while `ls-files` and `merge-base` still answer from the index and the commit objects. | `git could not report the state of the sota-numerics bundle, so its contents cannot be verified` | Repair the repository — `git fsck`, or re-clone it. |
| `git ls-files -v` cannot report the index tags, so whether the index hides edits from `git status` is unknown. | `git could not list the index entries for the sota-numerics bundle, so whether the index hides edits cannot be determined` | Repair the index: `git fsck`, or re-clone. |
| A git `filter` attribute applies to a bundle file (or `git check-attr` cannot answer). A clean filter can map an edited file back onto its committed blob, so `git status` reports a clean tree while the install copies the edit. | `a git filter attribute applies to the sota-numerics bundle (or attributes could not be read), which can hide edits from git` | Remove the `filter` attribute for the bundle paths (`git check-attr filter -- <path>` shows the value), or set `-filter` for them in the repository when a global rule supplies it. |
| The bundle (`capability.json`, `fragments/`, `scripts/`) contains a symlink, which gsd-core rejects. | `the sota-numerics bundle contains a symlink, which gsd-core rejects` | Replace the link with the file it points to, and commit. |
| The index is marked `assume-unchanged` or `skip-worktree` for bundle entries, so git will not report edits to them. | `the index marks sota-numerics bundle entries assume-unchanged or skip-worktree, so git will not report edits to them` | Clear the bit: `git update-index --no-assume-unchanged <paths>`, or `--no-skip-worktree`. |
| The bundle holds uncommitted or gitignored files. | `sota-numerics bundle has uncommitted or ignored files` | Commit them. Running `python3 -m check-alternatives` instead of running the script directly trips this: `-m` bytecode-caches the module, leaving a `__pycache__/` inside the bundle that the guard's `git status --ignored` reports by name -- that is what makes the guard fire. Delete it. |
| Neither `origin/HEAD` nor `origin/main` exists to prove publication. | `sota-numerics bundle has no origin/HEAD or origin/main to prove it is published` | Add the remote and fetch it. |
| The bundle's `HEAD` is not an ancestor of that ref. | `sota-numerics bundle HEAD is not published (not an ancestor of <ref>)` | Push. |

A marketplace install is tracked or not depending on how Claude Code caches the plugin. A plain directory has no repository over it, so the check does not apply: those bytes install trusted rather than verified, and the protection a marketplace consumer gets in that form is whatever the host's own cache integrity provides, not this check. A clone is tracked, so the check applies — and it passes: the clone is clean, and its `HEAD` is the published tip it was cloned from. The clean and published checks run on git's view of the bundle, so a `.gitattributes` clean filter can make the worktree bytes that install differ from the bytes git compared. Either way the capability installs; a marketplace consumer installs nothing by hand.

Planner, executor, and verifier subagents receive role-specific banners. A normal session start uses the generic SOTA/numerics banner; calling the script directly with an unknown role falls back to that same text. Other subagent roles do not trigger this plugin's `SubagentStart` hook.

Auto-install runs only after the plugin reads `sota-numerics.enabled` as true. Disabling the capability silences its banners, installs nothing, and turns off its GSD contributions and gate.

The installer needs either `sha256sum` or `shasum` and a resolvable `gsd-tools` provider. Resolution checks `gsd-core/bin/gsd-tools.cjs` under the plugin root — the host-set plugin-root variable when one is present, otherwise the hook's own file location, never the invoking working directory — then `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/gsd-core/bin/gsd-tools.cjs`, then a `gsd-tools` command on `PATH` that resolves to an absolute path. If no hash tool exists, installation exits quietly. If no provider resolves or installation fails, the hook reports the error and leaves the hash state unwritten so a later session can retry. A missing provider defaults the banner setting to `true`; any other config-read failure prints a warning and suppresses the banner for that invocation.

The install itself runs under a 60-second bound when `timeout` or `gtimeout` is available. A kill is reported on stderr and leaves the hash state unwritten, so a later session retries; a host with neither runs the install unbounded.

The hook grants consent (`--yes`) only to a bundle whose `capability.json` declares no executable surface — no `hooks`, `commands`, `mcpServers` or `reviewer` entry, the surfaces gsd-core asks consent for. The check runs under `node`, and an unparseable manifest or a missing `node` counts as executable. Otherwise the install runs without `--yes`, the hook prints one stderr line naming the `gsd-tools capability install <dir> --scope global` command to review and install it yourself, and leaves the hash state unwritten. The install never reads the session's stdin.

## Configure

One project setting controls the capability:

```json
{
  "sota-numerics": {
    "enabled": false
  }
}
```

The default is `true`. GSD reads the setting from `.planning/config.json`.

## The plan gate

The checker reads direct child files whose names match these shapes:

```text
11-01-PLAN.md
10.1-02-PLAN.md
```

Both numeric segments are required; the phase segment may contain one decimal point. Nested plans -- files below a subdirectory of the phase directory -- are not looked at, because the discovery walk does not recurse. A name that reads as a plan but does not match this shape, such as `draft-PLAN.md`, is not ignored: it is collected as misnamed and reported as a violation, so a plan a reader would recognise cannot fail silently. Every matching plan is checked in sorted order. A phase-numbered name in any case, such as `23-01-plan.md`, is reported as misnamed, and a symlinked plan file is reported instead of followed. A directory with no matching plans passes.

Each matching plan needs a level-two heading named `Alternatives Considered`. Matching is case-insensitive. The heading may carry a suffix such as `(REQ-10)`, but another word cannot be joined directly to `Considered`. The section ends at the next level-one or level-two heading -- indented up to the three leading spaces CommonMark allows -- or at end of file. A setext heading also ends it: a paragraph line underlined with `=` or `-`. A `---` after a blank line is a thematic break and does not. Level-three and deeper headings stay inside it, which is what lets the internal-alternatives marker below sit within the section. Fenced code blocks are ignored throughout: a heading, bullet, or table row inside a ``` fence does not count, so a plan that quotes an example -- as the fenced examples below do -- is not credited with the example's own content. An unterminated fence blanks the rest of the file, which blocks.

### Accepted entries

Use at least two bold-named bullets:

```markdown
## Alternatives Considered

- **Householder QR**: avoids normal-equation amplification. `NumPy QR docs` (2026).
- **Pivoted LU**: fast dense-system baseline. https://docs.scipy.org/ (2025).

Decided by: performance — QR is the stable first choice.
```

`-`, `*`, `+` and ordered-list (`1.`) markers all work. The parser requires the bold name; a colon after it is conventional but optional. A bullet's evidence normally runs until the next recognised bullet or the end of the section. The exact internal marker also ends a preceding mechanism span, and a peer level-three heading ends a span only after that marker activated internal scope; unrelated level-three headings on a no-marker path do not truncate evidence.

A framed Markdown table (leading and trailing `|`; borderless tables are unsupported) also works when it has a header, a separator row, and bold-named body rows:

```markdown
## Alternatives Considered (REQ-10)

| Rank | Mechanism | Evidence |
| ---: | --- | --- |
| 1 | **Householder QR** | `NumPy QR docs` (2026) |
| 2 | **Pivoted LU** | https://docs.scipy.org/ (2025) |

Decided by: performance — QR is the stable first choice.
```

Table evidence is confined to its row. The header and separator never count as alternatives. Bullets and table rows are fallback formats, not additive: two recognised mechanism bullets take precedence; internal bullets do not affect this choice. Otherwise the checker tries the table and does not combine the two forms to reach the minimum.

### Internal design alternatives

Project-local design reasoning may follow the exact third-level heading `### Internal design alternatives` while mechanism alternatives remain in the surrounding level-two section. The spelling is case-sensitive and requires exactly one ordinary space after `###`; trailing spaces or tabs are allowed.

```markdown
## Alternatives Considered

- **Householder QR**: avoids normal-equation amplification. `NumPy QR docs` (2026).
- **Pivoted LU**: fast dense-system baseline. https://docs.scipy.org/ (2025).

### Internal design alternatives

- **Flat helper layout**: keeps the existing parser cohesive.
- **Separate helper module**: isolates local structure at the cost of another file.

Decided by: performance — QR is the stable first choice.
```

Internal entries need no external citation or date, do not count toward the two mechanism alternatives, and cannot lend evidence to a mechanism entry. They may use the same bold-named bullet or framed-table shapes. A peer level-three heading, including a bare `###`, ends internal scope. Mechanism entries outside the exact subsection retain every citation, date, count, and `Decided by:` requirement above.

Each parsed mechanism entry must contain:

- an `http://` or `https://` URL, or a single-line backticked reference; the parser accepts 1–300 characters after the URL scheme or inside the backticks;
- at least one four-digit year from the current year through six years earlier, counting both endpoints, anywhere in the entry text outside URLs and backticked references.

An older foundational year is allowed when the same entry also carries an in-window year. The checker rejects URLs whose host is `example.com`, `example.org`, `example.net`, or `localhost` (or a subdomain of one; the port is ignored), plus backticked references containing only `TODO`, `TBD`, `N/A`, `NONE`, or `?`. This is a narrow placeholder filter, not URL verification.

The section also needs `Decided by:` followed by text beginning with one of these tokens:

- `performance`
- `simplicity`
- `LOC`
- `ecosystem`
- `maintenance`

The criterion must end at a word boundary, so `performanceXYZ` fails. The check is structural. It does not open URLs, prove that a source exists, link a year to a specific citation, judge the comparison, or confirm that the stated criterion really decided the choice.

### No mechanism choice

When a plan makes no mechanism choice, the section can be exactly this one line:

```markdown
N/A — no mechanism choice
```

The checker accepts a hyphen or em dash. Any other text in the section, apart from a trailing `### Internal design alternatives` subsection, disables the exemption.

### Known limits

- HTML blocks (`<script>`, hidden elements, processing instructions, CDATA) are read as text; only comments are masked.
- Names that differ by cross-script lookalikes (Cyrillic `е` for Latin `e`) stay distinct; NFKC does not fold them.
- A symlinked phase directory exits `2`.
- The section heading is ATX only (`## Alternatives Considered`); a setext heading is not found.
- A STATE-resolved phase with no plan files exits `2` with a note on stderr, since `plan:post` runs after planning and an empty phase means the wrong phase was named or nothing was planned. An explicit phase directory with no plans still exits `0`.

### Failures and recovery

The checker reports up to five reasons per failing plan, as `<plan_path>:<line>: <reason>` -- the
line is the heading line for a section-level violation, or the entry's own line for a
per-entry citation issue. Text quoted from a plan and `found: ...` lists
are cut to a bounded length with an explicit `...[truncated]` or `...[+N more]` marker, so
no stderr line exceeds 200 characters whatever the plan contains. The checker checks every matching plan in the
directory, then prints one recovery command:

```text
remediation: fix the plans above, then re-run /gsd-plan-phase <phase> --force
```

Handled outcomes use these exit codes:

- `0`: all matching plans pass, or no matching plans exist;
- `1`: one or more plans violate the gate;
- `2`: the phase directory could not be identified, or a matching plan file is not valid
  UTF-8 or could not be read. Identification fails when an explicitly passed path is empty or
  is not an existing directory, when there is no `.planning` ancestor of the path, or --
  when no path is passed and the phase is resolved from `.planning/STATE.md` -- when that file
  is unreadable, has no YAML frontmatter, carries zero or more than one `current_phase` field,
  has no `## Current Position` section or that section carries any count of `Phase:` lines
  other than exactly one, states a `current_phase` and a `Phase:` value that disagree, or names
  a number matching anything other than exactly one directory under `.planning/phases/`. The
  decode failure names the offending plan, the decode reason, the byte offset, and the remedy:
  `<plan_path>: not valid UTF-8 (invalid start byte at byte 36); re-save the plan as UTF-8`.
  A plan-shaped path that could not be read at all -- a directory named like a plan (for
  example `mkdir 01-01-PLAN.md`), or a file the process lacks permission to open -- reports
  the path and the OS error instead: `<plan_path>: could not be read (Is a directory); a
  plan-shaped name must be a readable file`.

Plan discovery matches names without a separate file-type check, so a directory with a
plan-shaped name, or a plan file the process cannot read, both take the `read_text` path in
`validate_plan` and are reported through the same `check-alternatives.py: ` contract above and
exit `2`, with no raw traceback either way.

The phase directory argument is optional. The gate itself passes none: its command is
constant, and the checker resolves the phase from `.planning/STATE.md`'s `current_phase`, so
a phase directory name never reaches a shell. You can run the checker either way:

```bash
python3 .gsd/capabilities/sota-numerics/scripts/check-alternatives.py
python3 .gsd/capabilities/sota-numerics/scripts/check-alternatives.py .planning/phases/11-example
```

Under the current gsd-core plan workflow, `plan:post` runs after the plan commit. The plan checker should catch a bad section earlier; this gate is the fail-closed backstop.

If the gate script is absent from both project and global scope, the gate exits with a direct installation error instead of silently passing.

## Requirements

- Bash. The hooks use Bash arrays and `[[ ... ]]`; they are not POSIX `sh` scripts.
- Python 3. The checker uses only the standard library and launches no child processes.
- gsd-core 1.16.0 or newer (the version it was verified against). The verifier prompt is delivered only by gsd-core 1.23.0 or newer.
- Git is not needed for the gate or for the hooks' provider resolution: the gate's project copy resolves relative to the project root and a global-only install resolves under `${GSD_HOME:-$HOME}`, and `gsd-tools.sh` anchors to the plugin root rather than the working directory. Claude's automatic global install does need it, to show the bundle is already published, and refuses to install when Git cannot answer.
- `sha256sum` or `shasum`, plus one of the three `gsd-tools` resolution paths described above, for Claude's automatic global install.

## Update or remove

Claude Code:

```bash
claude plugin marketplace update gsd-beads
claude plugin update sota-numerics@gsd-beads --scope user -y
claude plugin uninstall sota-numerics@gsd-beads --scope user -y
```

Codex:

```bash
codex plugin marketplace upgrade gsd-beads
codex plugin add sota-numerics@gsd-beads
codex plugin remove sota-numerics@gsd-beads
```

## Why block the plan

This gate exists because of how coding agents fail, not how humans do. The plans it checks are usually written by an LLM, and an LLM's failure mode when picking a mechanism is architecturally different from a person's.

Autoregressive decoding commits early. Once a model has written “I'll use X,” every later token conditions on that choice. There is no backtracking without an explicit scaffold that forces it to generate and weigh other candidates first. On SWE-bench Verified, Meta's CWM resolved 58.4 percent of tasks by majority vote over candidate patches (exact string match) and 65.8 percent by best@16, which ranks candidates with generated tests: same model, same problems, different selection method (FAIR CodeGen team et al. 2025). DARS likewise improves coding-agent performance by branching from earlier states, generating alternatives, and selecting among them instead of accepting a single trajectory (Aggarwal et al. 2025).

Coding agents also exhibit sycophancy, a documented tendency to follow the prompt's framing instead of pushing back on it; human-feedback training may help produce that behaviour (Sharma et al. 2023). Agentic systems turn model outputs into later inputs, so a planner's early choice can become downstream context; this is an inference from the multi-step architecture surveyed by Zhang et al. (2025), not a result established by that survey. A model asked to judge or pick between options can also be swayed by which one it sees first, as Wang et al. (2023) demonstrate in LLM evaluation. Naming and comparing alternatives up front counters both risks. It forces the search that autoregressive generation skips by default and puts competing options in front of the model before it starts defending one.

More candidates do not always win. Sampling solutions without comparing them well can hurt. In one ICLR 2024 study, GPT-4 on APPS with two initial programs and ten repair candidates each reached 0.97 times the pass rate of plain sampling at the same 22-sample budget, while ten initial programs with one repair each reached 1.05 times plain sampling at 20 samples; spending the budget on diverse initial samples beat spending it on repeated repair (Olausson et al. 2024). That is the argument for a gate instead of a suggestion. The failure mode is not “the agent did not generate enough options.” It is “the agent generated one option and moved on.” A structural check that a plan names at least two real alternatives and states why one won closes that gap without pretending more sampling is free.

One piece of the older framing holds regardless of who does the planning: Boehm's cost-of-change curve. A wrong mechanism caught at plan time is far cheaper to fix than the same mistake found after the code ships. That is a property of software delivery, not of the reasoner making the choice (Boehm 1981).

### References

Aggarwal, Vaibhav, Ojasv Kamal, Abhinav Japesh, Zhijing Jin, and Bernhard Schölkopf. 2025. “DARS: Dynamic Action Re-Sampling to Enhance Coding Agent Performance by Adaptive Tree Traversal.” arXiv preprint arXiv:2503.14269. https://arxiv.org/abs/2503.14269.

Boehm, Barry W. 1981. *Software Engineering Economics*. Prentice-Hall.

FAIR CodeGen team, Jade Copet, Quentin Carbonneaux, et al. 2025. “CWM: An Open-Weights LLM for Research on Code Generation with World Models.” arXiv preprint arXiv:2510.02387. https://arxiv.org/abs/2510.02387.

Olausson, Theo X., Jeevana Priya Inala, Chenglong Wang, Jianfeng Gao, and Armando Solar-Lezama. 2024. “Is Self-Repair a Silver Bullet for Code Generation?” In *The Twelfth International Conference on Learning Representations*. https://proceedings.iclr.cc/paper_files/paper/2024/hash/9ddc141bdbf9d1db510cefff56c586ad-Abstract-Conference.html.

Sharma, Mrinank, Meg Tong, Tomasz Korbak, et al. 2023. “Towards Understanding Sycophancy in Language Models.” arXiv preprint arXiv:2310.13548. https://arxiv.org/abs/2310.13548.

Wang, Peiyi, Lei Li, Liang Chen, et al. 2023. “Large Language Models Are Not Fair Evaluators.” arXiv preprint arXiv:2305.17926. https://arxiv.org/abs/2305.17926.

Zhang, Guibin, Hejia Geng, Xiaohang Yu, et al. 2025. “The Landscape of Agentic Reinforcement Learning for LLMs: A Survey.” arXiv preprint arXiv:2509.02547. https://arxiv.org/abs/2509.02547.

## Releases

A release is an annotated `vX.Y.Z` tag on the commit of `main` whose CI run passed. The
gsd-beads marketplace pins that commit's sha, not the tag and not `main`, so a moved tag or a
later push to `main` never changes what installs. Versions before 0.2.0 (0.1.3 and earlier)
predate this convention and carry no tag. `main` is protected: both `checks` jobs from `ci.yml`
must pass on a commit before it can be pushed there (admins are not enforced).

## License

MIT. See [LICENSE](LICENSE).
