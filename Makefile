# just-bashit — configuration for standard.mk.
#
# Shared targets live in standard.mk, vendored verbatim from
# https://just-buildit.github.io/standard.mk and never edited here — `make
# lint` fetches canonical and fails on any difference. Everything below is
# configuration: feature flags, command variables, and the tool dispatch that
# .pre-commit-config.yaml calls into.
#
# Adopting the standard elsewhere is one command:
#     curl -fsSL -o standard.mk https://just-buildit.github.io/standard.mk

# ── feature flags ─────────────────────────────────────────────────────────────
# No HAS_PYTHON: the wheel is packaging metadata built by release.yml, and
# there is no Python test suite for `test-python` to mean.
HAS_DOCS     = 1
HAS_COVERAGE = 1
HAS_RELEASE  = 1

# ── paths and tools ───────────────────────────────────────────────────────────
# Recursive `=`, not `:=`: DEV_RUN is defined by standard.mk, which is
# included at the bottom of this file.
# bats and its two helpers come from scripts/fetch-bats.sh, which pins each
# to a commit and its archive to a sha256: always that bats, never one a
# machine happens to have, so every run tests with the same one.
BATS_DIR         = .cache/bats
BATS            ?= $(_BATS_PINNED)
MDFORMAT         = $(DEV_RUN) mdformat
BUMP_MY_VERSION  = $(DEV_RUN) bump-my-version
REPORT_PATH      = test-results
ARTIFACT         = just-bashit.tar.gz

# ── test ──────────────────────────────────────────────────────────────────────
# The tarball is the release artifact CI uploads, so it is built by the same
# target that produces the report it contains.
#
# A test run must leave the tree as it found it. scripts/tree_unchanged.sh
# is that gate, defined once and wrapped around every command that runs the
# suite -- test, test-fast and coverage -- so none of them can skip it (#113).
# It diffs `git status` before and after, and runs
# the after-diff even when bats fails, so a red run that also damaged the
# tree says both. The tarball is outside it: it writes $(ARTIFACT), which is
# gitignored, and only after a green run.
TREE_UNCHANGED = bash scripts/tree_unchanged.sh

# What bats runs: the whole suite by default. Override it to run a subset
# through make rather than calling bats by hand, which bypasses the gate:
#     make test-fast BATS_ARGS='-f deps test/setup-system.bats'
#
# A file tagged `# bats file_tags=lint` tests a gate that needs what only the
# lint job has (python3, for canonical's vendored scripts/pipefail-readers.py),
# so the suite leaves it out: the portability matrix -- debian, arch, alpine
# -- runs `make test` in images that deliberately have no
# python3, to test python-free behaviour. Those files run in `make lint`
# instead, through `test-lint-gates` below, which fails when it runs none.
BATS_SUITE = --filter-tags '!lint' test
BATS_ARGS ?= $(BATS_SUITE)

define TEST_CMD
mkdir -p $(REPORT_PATH)
$(TREE_UNCHANGED) $(BATS) --report-formatter junit --output $(REPORT_PATH) \
    --print-output-on-failure $(BATS_ARGS)
tar -czf $(ARTIFACT) src $(REPORT_PATH)
endef

TEST_FAST_CMD = $(TREE_UNCHANGED) $(BATS) --abort $(BATS_ARGS)

# The pinned bats, fetched on first use. A phony prerequisite rather than a
# file one: fetch-bats.sh itself skips each project whose .pin already names
# its commit, so a moved pin is fetched on the next run, and a fetched one
# costs nothing. Only for the pinned BATS: `BATS=<path>` names the bats to
# run (test/tree-unchanged.bats passes a fake), and fetches nothing.
# BATS_LIB_PATH is where test/test_helper/common-setup.bash loads
# bats-support and bats-assert from.
_BATS_PINNED = $(BATS_DIR)/bats-core/bin/bats
LOCAL_TARGETS += bats-fetch
LOCAL_TARGETS += bats-image
.PHONY: bats-fetch
bats-fetch: ## Fetch the pinned bats, bats-support and bats-assert into .cache/bats
	@if [ '$(BATS)' = '$(_BATS_PINNED)' ]; then \
	     bash scripts/fetch-bats.sh $(BATS_DIR); fi

# The fallback image: the verified trees above, and nothing else. Built from
# .cache/bats, never a fresh download, and refused unless it holds those trees
# byte for byte. CI builds and checks it on every pull request; a release
# publishes it to BATS_IMAGE, and fetch-bats.sh pins the digest. The PINNED
# image is checked against the pins too, so the two cannot drift apart.
BATS_IMAGE ?= ghcr.io/just-buildit/bats-pinned
BATS_IMAGE_TAG ?= $(BATS_IMAGE):local
DOCKER ?= docker
.PHONY: bats-image
bats-image: bats-fetch ## Build the bats fallback image from .cache/bats and check it
	$(DOCKER) build -q -f docker/bats-pinned/Dockerfile -t $(BATS_IMAGE_TAG) $(BATS_DIR)
	JB_BATS_DOCKER=$(DOCKER) scripts/fetch-bats.sh --check-image $(BATS_IMAGE_TAG) $(BATS_DIR)
	JB_BATS_DOCKER=$(DOCKER) scripts/fetch-bats.sh --check-pinned $(BATS_DIR)

test test-fast test-lint-gates coverage: bats-fetch
test test-fast test-lint-gates coverage: export BATS_LIB_PATH = $(CURDIR)/$(BATS_DIR)

# ── lint dispatch ─────────────────────────────────────────────────────────────
# mdformat is a Python tool, so pyproject.toml's dev group names it and
# uv.lock pins it — including its plugins, which as a pre-commit
# `additional_dependencies` list drifted silently while the config still read
# as pinned. shellcheck and shfmt are binaries with no PyPI-locked version to
# own, so they keep their pinned `rev:` in .pre-commit-config.yaml, the same
# exception clang-format takes.
LINT_TOOLS = mdformat psscriptanalyzer

# The PowerShell template is the one file here no Linux or macOS machine can
# run, and CI's Windows leg does not execute it either -- it is a template, not
# a test subject. So it gets a linter rather than a careful reader.
# scripts/lint-powershell.sh owns finding a usable pwsh (native, or WSL's
# pwsh.exe with wslpath translation); see scripts/pwsh-lib.sh for why that is
# the hard part. Check-only, so NOT in FORMAT_TOOLS.
PS_FILES = $(shell git ls-files '*.ps1' 2>/dev/null)
LINT_psscriptanalyzer = ./scripts/lint-powershell.sh $(PS_FILES)

# The file list is built here rather than with `mdformat --exclude`, which
# needs Python 3.13+. mdformat 1.x needs 3.10, so on an older interpreter the
# target reports and exits 0 instead of breaking `make lint` for everyone.
define LINT_mdformat
@if $(MDFORMAT) --version >/dev/null 2>&1; then \
    files=$$(git ls-files '*.md'); \
    if [ -n "$$files" ]; then $(MDFORMAT) $$files; fi; \
else \
    echo "mdformat unavailable (needs Python >=3.10) — skipping"; \
fi
endef

# ── docs coverage ─────────────────────────────────────────────────────────────
# A repo-local target, so it needs naming here or help-check reports a rule
# that help does not list.
#
# Dispatched from .pre-commit-config.yaml rather than DOCS_CHECK_PRE_CMDS: CI
# runs `make test`, `make coverage` and `make lint` — not `make docs-check` —
# so a docs gate hung off docs-check would be local-only, which is how a rule
# nobody enforces sits on main indefinitely.
LOCAL_TARGETS += vendored-exclude

# The vendored list lived in two places: VENDORED_FILES here, and a regex in
# .pre-commit-config.yaml keeping shfmt away from those files. They had
# already disagreed -- two files were vendored and the regex still named only
# the first, so shfmt was free to rewrite them and they survived by nothing
# better than having been formatted in this repo's style before they were
# published. The Makefile declares; this generates.
#
# WRITES, like every other fixer-gate here: pre-commit fails on "files were
# modified by this hook", so the fixer and the check cannot disagree about
# what correct looks like.
vendored-exclude: ## Generate the shfmt exclude from VENDORED_FILES
	@./scripts/vendored_exclude.sh .pre-commit-config.yaml $(VENDORED_FILES)

LOCAL_TARGETS += docs-coverage

docs-coverage: ## Verify every shipped script is documented and in the nav
	@bash scripts/docs_coverage.sh

# ── bumpversion coverage ──────────────────────────────────────────────────────
# Dispatched from .pre-commit-config.yaml for the same reason docs-coverage is:
# CI runs `make lint`, so a gate reachable only from a release target would run
# on no PR — and this one guards the release path itself, which is exactly the
# thing nobody exercises until the day they need it.
#
# Deliberately NOT a prerequisite of version-check. That target answers "do the
# manifests agree?" AFTER a bump; this one answers "will the bump reach every
# file?" BEFORE one. Folding them together would hide the second question
# behind a target only run at release time.
LOCAL_TARGETS += version-files-check

version-files-check: ## Verify bumpversion covers every version-declaring line
	@bash scripts/version_files_check.sh

# ── workflow coverage ─────────────────────────────────────────────────────────
# gates-home-check asks whether every gate is reached by a CI target. This
# asks the same question of the workflow itself: does every artifact hand-off
# have a `needs` behind it, and is every job with no pre-merge run declared.
#
# Dispatched from .pre-commit-config.yaml like the other two, so it runs in
# `make lint` and therefore on every PR — which matters more here than
# elsewhere, since the bug it exists to catch could ONLY appear after a merge.
LOCAL_TARGETS += workflow-check

workflow-check: ## Verify workflow artifact hand-offs and pre-merge coverage
	@bash scripts/workflow_check.sh

# ── pipefail readers ──────────────────────────────────────────────────────────
# Under pipefail, `producer | grep -q` (or head, sed 1q, awk exit) fails when
# the reader exits before the producer has finished writing (SIGPIPE, rc 141),
# and a `!` in front inverts the answer; whether it happens is timing. The
# rules are canonical's vendored scripts/pipefail-readers.py, not a copy here.
#
# Vendored files are left out: canonical holds its own to the same script, and
# a fix to one lands here by re-vendoring. Dispatched from
# .pre-commit-config.yaml like the gates above, so `make lint` runs it.
PIPEFAIL_READERS_FILES = $(filter-out $(VENDORED_FILES),$(shell git ls-files \
    'src/just_bashit/*.sh' src/just_bashit/just-runit \
    src/just_bashit/script-template 'scripts/*.sh' '.github/workflows/*.yml'))

LOCAL_TARGETS += pipefail-readers-check

pipefail-readers-check: ## Verify no pipefail pipe ends in grep -q, head or the like
	@python3 scripts/pipefail-readers.py --pipefail-only $(PIPEFAIL_READERS_FILES)

# The bats files tagged `lint` (see BATS_SUITE): the tests of gates that run
# where python3 is, so they run where the gates do -- `make lint`, through
# .pre-commit-config.yaml. A run that checked nothing has not passed: one
# with no test in it fails, and so does one where any test skipped (a TAP
# `ok N ... # skip`), since a skip there is a gate's test not run. It needs
# the pinned bats, as `test` does (bats-fetch, above).
# LINT_BATS_ARGS is what bats runs; test/suite-tags.bats points it at a
# fixture to prove both refusals.
LINT_BATS_ARGS ?= --filter-tags lint test
LOCAL_TARGETS += test-lint-gates
LOCAL_TARGETS += test-pwsh

test-lint-gates: ## Run the bats tests of lint-side gates (file_tags=lint)
	@out=$$($(TREE_UNCHANGED) $(BATS) $(LINT_BATS_ARGS) 2>&1); rc=$$?; \
	 printf '%s\n' "$$out"; \
	 [ "$$rc" -eq 0 ] || exit "$$rc"; \
	 printf '%s\n' "$$out" | grep -E '^1\.\.[1-9]' >/dev/null \
	     || { echo "test-lint-gates: no test is tagged lint -- nothing ran"; exit 1; }; \
	 skipped=$$(printf '%s\n' "$$out" | grep -E '^ok [0-9]+ .*# skip' || true); \
	 [ -z "$$skipped" ] || { \
	     echo "test-lint-gates: a lint-tagged test skipped -- a skip is a failure:"; \
	     printf '%s\n' "$$skipped"; exit 1; }

# ── all ───────────────────────────────────────────────────────────────────────
# Lint first: shellcheck and shfmt are seconds, the bats suite is minutes.
#
# This needs standard.mk at or past just-buildit/just-buildit.github.io#14. In
# earlier copies the gates dumped make's database with a goal-less
# `$(MAKE) -rpn`, which -n executes, so any default goal reaching `lint` made
# them re-enter themselves without bound. `standard-check` will tell you if
# this copy predates the fix.
ALL_DEPS = lint test

# ── clean ─────────────────────────────────────────────────────────────────────
CLEAN_PATHS = $(ARTIFACT) $(REPORT_PATH) site

# ── coverage ──────────────────────────────────────────────────────────────────
# Measured 69% on the kcov job. Set near the floor rather than far below it:
# a threshold of 40 would have let a 29-point regression through in silence,
# which is the difference between a gate and a decoration.
COVERAGE_MIN = 60

# The `just-runit secret` code is deliberately invisible to kcov. kcov
# measures a bash script by tracing it (xtrace), and `just-runit secret`
# turns xtrace off before it handles any value, since a trace prints every
# value it touches (#229). That code is covered by test/secret.bats, not by
# this report. There is no exception for kcov: a switch that kept tracing
# on would be one any environment could set.
#
# kcov creates its own output directory but not the parent, and says so as
# three cascading errors ("Can't write helper", "Can't start/attach", "Can't
# open directory") that name everything except the missing mkdir. The old
# `coverage: $(REPORT_PATH)` order-only prerequisite is what used to do this.
define COVERAGE_CMD
mkdir -p $(REPORT_PATH)
$(TREE_UNCHANGED) kcov --include-pattern=/src --exclude-pattern=/test \
    $(REPORT_PATH)/coverage $(BATS) $(BATS_SUITE)
endef

# CI's coverage job runs `make coverage` only to produce the report the
# badge step reads from — nothing there calls `coverage-gate`, so the
# threshold is not enforced. GATES_PROVISION says so explicitly; without it,
# gates-check flags ci.yml's `make coverage` as unreachable from `gates`.
GATES_PROVISION = install-deps coverage docs

# The strict docs build guards every PR (ci.yml's `docs` job, #240). The
# deploy job's `make docs` above is the site build it publishes, not a gate:
# the same build already passed here before merge.
GATES_DEPS = lint test-all docs-check bats-image

# A report is not a gate; this is the gate. sed rather than `grep -oP`, which
# is GNU-only and would fail on the macOS runner.
define COVERAGE_GATE_CMD
@xml=$$(find $(REPORT_PATH)/coverage -name cobertura.xml 2>/dev/null | head -1); \
 if [ -z "$$xml" ]; then \
     echo "ERROR: no coverage report — run 'make coverage' first"; exit 1; \
 fi; \
 rate=$$(sed -n 's/.*line-rate="\([0-9.]*\)".*/\1/p' "$$xml" | head -1); \
 pct=$$(awk "BEGIN { printf \"%d\", $$rate * 100 }"); \
 echo "coverage: $$pct% (minimum $(COVERAGE_MIN)%)"; \
 if [ "$$pct" -lt $(COVERAGE_MIN) ]; then \
     echo "ERROR: coverage $$pct% is below the $(COVERAGE_MIN)% minimum"; \
     exit 1; \
 fi
endef

# ── release ───────────────────────────────────────────────────────────────────
BUMP_VERSION_CMD = $(BUMP_MY_VERSION) bump --new-version $(VERSION) \
    --no-commit --no-tag patch

# Every place a version string lives. version-check requires all of them to
# agree with each other, and with VERSION= when one is given — the gate that
# catches a manifest bumpversion was never told about.
define VERSION_PROBES
pyproject.toml|sed -n 's/^version = "\(.*\)"/\1/p' pyproject.toml | head -1
bootstrap.toml|sed -n 's/^version *= *"\(.*\)"/\1/p' bootstrap.toml | head -1
just-runit|sed -n 's/^_VERSION="\(.*\)"/\1/p' src/just_bashit/just-runit
endef

# The release watcher is VENDORED from canonical and gated by standard-check;
# everything repo-specific is here.
#
# This used to be an inline `define` -- a THIRD implementation of release
# watching across the org, at the lowest capability level of the three: it
# watched, and did not auto-recover a pre-publish flake or verify the published
# artifacts afterwards.
#
# It also still carried the defect its own comment described. Selecting on
# `--branch "$tag"` fixed the `--limit 1` race that broke v0.4.1, and stopped
# there: a tag that is DELETED and RE-PUSHED leaves a run from the previous
# push carrying the same headBranch, and a tag push returns before GitHub
# creates the new run -- so the wait loop is satisfied immediately by the stale
# one. just-makeit hit exactly that on v0.74.0 (2026-09-01) and canonical now
# matches on the tag's COMMIT as well as its name
# (just-buildit.github.io#36).
RELEASE_WATCH_CMD = REPO=just-buildit/just-bashit RW_PKG=just-bashit \
                        scripts/release-watch.sh "$(VERSION)"

# ── Vendored from canonical ──────────────────────────────────────────────────
# Verbatim copies the drift gate holds to canonical, alongside standard.mk
# itself. Edit canonical and re-vendor; never edit these in place.
# Pre-commit hooks that run their own tool rather than `make -s lint-<tool>`
# (standard.mk's hook-dispatch-check refuses any other). Six are
# pre-commit/pre-commit-hooks' fixers and syntax checks; shellcheck and shfmt
# come from their own hook repos. Each is pinned by its repo's `rev:` -- the
# second source of truth the rule exists to end -- and stays a named exception
# until it gets a lint target. The list may only shrink.
HOOK_DISPATCH_EXEMPT = check-yaml check-toml check-merge-conflict \
                       check-added-large-files end-of-file-fixer \
                       trailing-whitespace shellcheck shfmt

VENDORED_FILES = scripts/release-watch.sh \
                 scripts/pwsh-lib.sh \
                 scripts/lint-powershell.sh

# ── install-deps ──────────────────────────────────────────────────────────────
# This repo OWNS install-deps.sh, so it must run the source, not the copy the
# CDN happens to be serving. Without this the target fetched the PUBLISHED
# script via jbx while CI ran src/just_bashit/install-deps.sh -- one step with
# two execution homes, where the version under development was never the one
# exercised locally, and a change could not be tried without releasing it.
#
# Set BEFORE the include: standard.mk declares INSTALL_DEPS_CMD with `?=`, so
# a value assigned after it would lose to the default.
#
# CI still invokes the script directly rather than through this target: the
# container jobs install `make` FROM bootstrap.toml, so it does not exist yet
# at that point. Both callers now run the same command, which is the property
# that matters.
INSTALL_DEPS_CMD = bash src/just_bashit/install-deps.sh

include standard.mk

# ── native Windows tests ──────────────────────────────────────────────────────
# Every PowerShell test, in each edition it must pass in (pwsh 7, and Windows
# PowerShell 5.1 where the script under test must run there). One table, in
# test/run-pwsh-tests.ps1, shared with CI's test-windows-native job; a test
# missing from it fails the run. Windows only: needs powershell.exe.
.PHONY: test-pwsh
test-pwsh: ## Run the native-Windows PowerShell tests (pwsh 7 and 5.1)
	pwsh -NoProfile -File test/run-pwsh-tests.ps1
