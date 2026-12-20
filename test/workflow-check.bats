# shellcheck disable=SC2154  # BATS_TEST_TMPDIR, PROJECT_ROOT set by common-setup
load 'test_helper/common-setup'
_common_setup

# ---------------------------------------------------------------------------
# workflow_check.sh — the gate one level above gates-home-check.
#
# The defect it exists to catch shipped: deploy-docs downloaded
# test-report-xml while declaring only `needs: [coverage, lint]`, and main
# went red on two commits whose pull requests were both green. Every case
# below is that bug or one of its neighbours.
#
# Fixtures are built here rather than pointed at the real workflows, so
# nothing depends on ci.yml keeping its current shape.
# ---------------------------------------------------------------------------

setup() {
	REPO="${BATS_TEST_TMPDIR}/repo"
	mkdir -p "${REPO}/.github/workflows" "${REPO}/scripts"
	cp "${PROJECT_ROOT}/scripts/workflow_check.sh" "${REPO}/scripts/"

	cat >"${REPO}/.github/workflows/ci.yml" <<'YAML'
name: CI
on:
  push:
    branches: ["main"]
jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Make the thing
        run: make
      - uses: actions/upload-artifact@v7
        with:
          name: the-thing
          path: out/

  consume:
    needs: [build]
    runs-on: ubuntu-latest
    steps:
      - uses: actions/download-artifact@v8
        with:
          name: the-thing
YAML
	: >"${REPO}/.github/no-pre-merge-run"
}

# The fixture is this repo as far as check 5 is concerned: it has no remote,
# so its own slug comes from GITHUB_REPOSITORY, as it does in Actions.
_gate() {
	GITHUB_REPOSITORY="${OWN_SLUG-just-buildit/just-bashit}" \
		WORKFLOW_CHECK_ROOT="${REPO}" run bash "${REPO}/scripts/workflow_check.sh"
}

_edit() {
	local f="$1"
	shift
	sed "$@" "${f}" >"${f}.new" && mv "${f}.new" "${f}"
}

@test 'a workflow whose hand-offs are all awaited passes' {
	_gate
	assert_success
	assert_output --partial "all awaited"
}

@test 'a download from a job not in needs fails (the deploy-docs bug)' {
	_edit "${REPO}/.github/workflows/ci.yml" 's/^    needs: \[build\]$//'
	_gate
	assert_failure
	assert_output --partial "not in its needs closure"
	assert_output --partial "the-thing"
}

@test 'a transitive wait counts as waiting' {
	# consume -> middle -> build. Nothing is racing; the gate must not say
	# it is.
	_edit "${REPO}/.github/workflows/ci.yml" 's/^    needs: \[build\]$/    needs: [middle]/'
	cat >>"${REPO}/.github/workflows/ci.yml" <<'YAML'

  middle:
    needs: [build]
    runs-on: ubuntu-latest
    steps:
      - run: true
YAML
	_gate
	assert_success
}

@test 'a download nothing uploads fails' {
	# Rename the UPLOAD only. A plain sed renames both sides -- they are
	# identically indented -- which leaves them consistent and proves
	# nothing. That mistake is why this test exists in this shape.
	awk '!done && /name: the-thing$/ {
		sub(/the-thing/, "renamed-thing"); done = 1
	} { print }' "${REPO}/.github/workflows/ci.yml" \
		>"${REPO}/.github/workflows/ci.new"
	mv "${REPO}/.github/workflows/ci.new" "${REPO}/.github/workflows/ci.yml"
	_gate
	assert_failure
	assert_output --partial "which no job in this workflow uploads"
}

@test 'an undeclared main-only job fails' {
	cat >>"${REPO}/.github/workflows/ci.yml" <<'YAML'

  deploy:
    needs: [consume]
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    steps:
      - run: true
YAML
	_gate
	assert_failure
	assert_output --partial "runs only on the default branch"
	assert_output --partial "deploy"
}

@test 'a declared main-only job passes' {
	cat >>"${REPO}/.github/workflows/ci.yml" <<'YAML'

  deploy:
    needs: [consume]
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    steps:
      - run: true
YAML
	printf 'deploy\n' >"${REPO}/.github/no-pre-merge-run"
	_gate
	assert_success
}

@test 'a stale declaration fails, so the list can only shrink' {
	printf 'gone-job\n' >"${REPO}/.github/no-pre-merge-run"
	_gate
	assert_failure
	assert_output --partial "may only shrink"
}

@test 'comments and blank lines in the declaration file are ignored' {
	cat >>"${REPO}/.github/workflows/ci.yml" <<'YAML'

  deploy:
    needs: [consume]
    if: github.ref == 'refs/heads/main'
    runs-on: ubuntu-latest
    steps:
      - run: true
YAML
	printf '# why this one is allowed\n\ndeploy\n' \
		>"${REPO}/.github/no-pre-merge-run"
	_gate
	assert_success
}

@test 'a step name is not mistaken for an artifact name' {
	# Step names appear BEFORE their uses:, so the window that captures an
	# artifact name must not reach backwards into one.
	_gate
	assert_success
	refute_output --partial "Make the thing"
}

@test 'parsing nothing is an error, not a pass' {
	# A parser that silently reads no jobs would bless any workflow.
	printf 'name: empty\non: push\n' \
		>"${REPO}/.github/workflows/ci.yml"
	_gate
	assert_failure
	assert_output --partial "broken parser"
}

# Check 4: every job a pull request runs feeds `CI passed`, the required
# check. coverage did not, and went red on main for #142 while the merge went
# through. The fixture's aggregate is named ci-passed, as the real one is.
_with_ci_passed() {
	cat >>"${REPO}/.github/workflows/ci.yml" <<'YAML'

  extra:
    runs-on: ubuntu-latest
    steps:
      - run: true

  ci-passed:
    needs: [build, consume, extra]
    if: always()
    runs-on: ubuntu-latest
    steps:
      - run: true

  after:
    needs: ci-passed
    runs-on: ubuntu-latest
    steps:
      - run: true
YAML
}

@test 'every pull-request job feeding CI passed, or after it, passes' {
	_with_ci_passed
	_gate
	assert_success
}

@test 'a pull-request job CI passed does not wait for fails (the coverage bug)' {
	_with_ci_passed
	_edit "${REPO}/.github/workflows/ci.yml" \
		-e 's/needs: \[build, consume, extra\]/needs: [build, consume]/'
	_gate
	assert_failure
	assert_output --partial "job 'extra' runs on pull requests"
}

@test 'a transitive wait into CI passed counts' {
	_with_ci_passed
	_edit "${REPO}/.github/workflows/ci.yml" \
		-e 's/needs: \[build, consume, extra\]/needs: [consume, extra]/'
	_gate
	assert_success
}

# _with_job STEPS appends a job `suite` with those steps to ci.yml.
_with_job() {
	local steps="$1"
	cat >>"${REPO}/.github/workflows/ci.yml" <<YAML

  suite:
    runs-on: ubuntu-latest
    steps:
${steps}
      - run: true
YAML
}

# K1, as a class: the parser walks jobs, each job, its steps and each step as
# BLOCK YAML, so a FLOW collection at one of those levels is refused by name,
# the way an alias is; a flow value inside a step (`with: {...}`) is still
# read. _flow_job WORKFLOW_BODY writes a workflow whose jobs: block is given.
_flow_wf() {
	printf 'name: flow\non: push\n%s\n' "$1" >"${REPO}/.github/workflows/flow.yml"
}

@test 'jobs written as a flow mapping is refused' {
	_flow_wf 'jobs: {suite: {runs-on: ubuntu-latest, steps: [{uses: actions/checkout@v7}]}}'
	_gate
	assert_failure
	assert_output --partial 'flow.yml: jobs is a YAML flow collection'
	assert_output --partial 'write jobs as a block list/mapping'
}

@test 'a job written as a flow mapping is refused' {
	_flow_wf $'jobs:\n  suite: {runs-on: ubuntu-latest, steps: [{uses: actions/checkout@v7}]}'
	_gate
	assert_failure
	assert_output --partial 'flow.yml: job suite is a YAML flow collection'
	assert_output --partial 'write suite as a block list/mapping'
}

@test 'steps written as a flow sequence is refused (K1)' {
	_flow_wf $'jobs:\n  suite:\n    runs-on: ubuntu-latest\n    steps: [{uses: actions/checkout@v7}]'
	_gate
	assert_failure
	assert_output --partial 'flow.yml: steps of job suite is a YAML flow collection'
	assert_output --partial 'write steps as a block list/mapping'
}

@test 'a flow step holding nested flow is refused; a flat one is read' {
	_with_job '      - {uses: actions/checkout@v7, with: {submodules: true}}'
	_gate
	assert_failure
	assert_output --partial 'a step of job suite is a YAML flow collection'
	assert_output --partial 'write that step as a block list/mapping'
	setup
	# Flat, it is a step like any other: not refused for its form.
	_with_job '      - {uses: actions/checkout@v7}'
	_gate
	assert_success
	refute_output --partial 'flow collection'
}

@test 'with: as a flow mapping is still read, not refused' {
	_with_job $'      - uses: actions/checkout@v7\n        with: {fetch-depth: 0}'
	_gate
	assert_success
	refute_output --partial 'flow collection'
}
