#!/usr/bin/env bats
# shellcheck disable=SC2154  # BATS_TEST_TMPDIR, PROJECT_ROOT set by common-setup
load 'test_helper/common-setup'
_common_setup

# ---------------------------------------------------------------------------
# just-bashit's last release installs just-runit (#308). pip installs the
# dependency first and then removes 0.18.0's files, so every command 0.18.0
# installed must be declared again here, pointing at just-runit, or an
# upgrade with pip leaves no jbx (measured on a pip upgrade: only jrx left).
# ---------------------------------------------------------------------------

# The [project.scripts] table as "name=target" lines, read by python's own
# TOML parser so the test checks what an installer sees.
_scripts() {
	python3 -I - "${PROJECT_ROOT}/pyproject.toml" <<'PY'
import sys
try:
    import tomllib
except ModuleNotFoundError:
    import tomli as tomllib
with open(sys.argv[1], "rb") as f:
    d = tomllib.load(f)
for k, v in sorted(d["project"].get("scripts", {}).items()):
    print(f"{k}={v}")
print("deps=" + ",".join(d["project"].get("dependencies", [])))
PY
}

setup() {
	# A container image without a python3 that reads TOML cannot run this;
	# the ubuntu-latest job always can, so the gate keeps a home there.
	python3 -I -c 'import tomllib' 2>/dev/null ||
		python3 -I -c 'import tomli' 2>/dev/null ||
		skip "no python3 with tomllib or tomli"
}

@test "every command 0.18.0 installed is still declared" {
	run _scripts
	assert_success
	for n in jb jbx jb-inspect jb-setup-system jb-ssh-to-windows \
		jb-runner-host; do
		assert_line --regexp "^${n}="
	done
}

@test "every command runs just-runit's code, not this package's" {
	run _scripts
	assert_success
	refute_line --partial "just_bashit."
	run bash -c "$(declare -f _scripts); PROJECT_ROOT='${PROJECT_ROOT}'; _scripts | grep -v '^deps=' | grep -vc '=just_runit\._launcher:'"
	assert_output 0
}

@test "the package depends on just-runit >= 0.19.0" {
	run _scripts
	assert_line "deps=just-runit>=0.19.0"
}
