"""Offline event and permission contract for the combined SRT workflow."""

import re
from pathlib import Path

import yaml

path = Path(__file__).resolve().parents[1] / ".github/workflows/publish-release.yml"
workflow = yaml.safe_load(path.read_text(encoding="utf-8"))
events = workflow[True]  # YAML 1.1 reads the unquoted key 'on' as true.
jobs = workflow["jobs"]
read_only = {"contents": "read"}
release = {"version", "build", "publish"}
abi = {"abi_dump", "check_abi"}
package = {"package"}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise SystemExit(f"workflow-events: {message}")


def selected(event: str, ref: str, base: str = "", failed: str = "") -> set[str]:
    """Interpret only the literal comparisons used here. Never eval YAML."""
    context = {"event_name": event, "ref": ref, "base_ref": base}

    def matches(term: str) -> bool:
        match = re.fullmatch(r"github\.(\w+) (==|!=) '([^']*)'", term)
        if not match:
            raise SystemExit(f"Unsupported workflow condition: {term}")
        key, op, value = match.groups()
        return (context[key].lower() == value.lower()) == (op == "==")

    active = set()
    for name, job in jobs.items():
        clauses = job.get("if", "").split(" || ")
        if "if" not in job or any(
            all(matches(term) for term in clause.split(" && ")) for clause in clauses
        ):
            active.add(name)
    # These jobs use implicit success(), never always() or failure().
    active.discard(failed)
    for name, needs in prerequisites.items():
        if not needs.issubset(active):
            active.discard(name)
    return active


require(set(events) == {"workflow_dispatch", "pull_request", "push"}, "events")
require(events["push"] == {"branches": ["master", "dev", "release/**"]}, "push")
require(events["pull_request"] == {"branches": ["master", "dev"]}, "PR")
require(workflow["permissions"] == read_only, "workflow permissions")
require(
    workflow["concurrency"]
    == {
        "group": "${{ github.workflow }}-${{ github.event_name }}-${{ github.ref }}",
        "cancel-in-progress": "${{ github.event_name == 'pull_request' }}",
    },
    "CI and release concurrency",
)
prerequisites = {
    "package": set(),
    "abi_dump": set(),
    "check_abi": {"abi_dump"},
    "version": set(),
    "build": {"version"},
    "publish": {"version", "build", "package", "check_abi"},
}
require(set(jobs) == set(prerequisites), "job inventory")
for name, job in jobs.items():
    needs = job.get("needs", [])
    actual = {needs} if isinstance(needs, str) else set(needs)
    require(actual == prerequisites[name], f"{name} prerequisites")
    expected = {"contents": "write"} if name == "publish" else read_only
    require(job["permissions"] == expected, f"{name} permissions")
    if name in release:
        require(
            job["if"]
            == "github.event_name == 'workflow_dispatch' && github.ref == 'refs/heads/master'",
            f"{name} manual master only",
        )
    if name != "publish":
        for token in ("secrets.", "action-gh-release", "repository-dispatch"):
            require(token not in str(job), f"{name} contains {token}")
    if name not in release:
        for step in job["steps"]:
            if "uses" in step:
                require(step["uses"].startswith("actions/"), f"{name} external action")
            if step.get("uses", "").startswith("actions/upload-artifact@"):
                require(
                    step["with"]["name"]
                    in {"abidump_${{ matrix.target }}", "abi-compliance-report"},
                    f"{name} unexpected upload",
                )
    require("continue-on-error" not in str(job), f"{name} must fail closed")

require("secrets." not in str(workflow.get("env", {})), "shared secrets")
require(
    jobs["version"]["steps"][0]["run"] == 'test "$GITHUB_REF" = refs/heads/master',
    "case-sensitive release ref",
)
version_input = events["workflow_dispatch"]["inputs"]["version"]
require(
    version_input.get("required") is True
    and version_input.get("type") == "string"
    and "default" not in version_input,
    "dispatch requires an explicit version",
)
version_steps = jobs["version"]["steps"]
require(
    len(version_steps) == 3 and all("if" not in step for step in version_steps),
    "ref, full checkout and version check must run unconditionally",
)
_, checkout, guard = version_steps
require(
    checkout.get("uses", "").startswith("actions/checkout@")
    and checkout.get("with") == {"fetch-depth": 0},
    "retrieve all release tags before checking the version",
)
submitted = "${{ inputs.version }}"
require(
    guard.get("shell") == "bash"
    and guard.get("env", {}).get("CERALIVE_SRT_VERSION") == submitted
    and guard.get("run")
    == 'git tag --list "srt-v*" | bash packaging/check-release-version.sh "$CERALIVE_SRT_VERSION"',
    "check the submitted version against all release tags",
)
builder = next(
    step
    for step in jobs["build"]["steps"]
    if step.get("name") == "Build Debian runtime package"
)
require(
    "if" not in builder
    and builder["env"]["CERALIVE_SRT_VERSION"] == submitted
    and builder["run"].count("CERALIVE_SRT_VERSION") == 1
    and "-e CERALIVE_SRT_VERSION \\" in builder["run"]
    and jobs["publish"]["steps"][-2]["with"]["tag_name"] == "srt-v" + submitted,
    "build and publish the checked version",
)
master = "refs/heads/master"
for event, ref, base, expected_jobs in [
    ("pull_request", "refs/pull/1/merge", "master", package | abi),
    ("pull_request", "refs/pull/2/merge", "dev", abi),
    ("push", master, "", package | abi),
    ("push", "refs/heads/dev", "", abi),
    ("push", "refs/heads/release/a/b", "", package),
    ("workflow_dispatch", master, "", package | abi | release),
    ("workflow_dispatch", "refs/heads/dev", "", set()),
    ("workflow_dispatch", "refs/heads/release/a", "", set()),
    ("workflow_dispatch", "refs/tags/master", "", set()),
    ("workflow_dispatch", "refs/heads/master-copy", "", set()),
]:
    actual_jobs = selected(event, ref, base)
    require(actual_jobs == expected_jobs, f"{event} {ref} {base}: {actual_jobs}")
    print("PASS", event, ref, base, sorted(actual_jobs))

for blocked in ("version", "build", "package", "abi_dump", "check_abi"):
    require(
        "publish" not in selected("workflow_dispatch", master, failed=blocked),
        f"publication without {blocked}",
    )

runtime = next(
    step
    for step in jobs["package"]["steps"]
    if step.get("name") == "Build and verify the runtime package"
)
require("if" not in runtime, "conditional runtime gate")
require(not re.search(r"1\.5\.[56]", str(jobs["package"])), "stale runtime pin")
for command in (
    "set -e",
    "packaging/build-deb.sh",
    "packaging/package-contract.sh",
    "packaging/verify-runtime-replacement.sh",
):
    require(command in runtime["run"], f"missing {command}")
dump = jobs["abi_dump"]
require(dump["strategy"]["matrix"] == {"target": ["pr", "base"]}, "ABI pair")
require(workflow["env"]["SRT_BASE"] == "srt-v1.5.7+ceralive.2", "ABI baseline")
require(
    dump["steps"][0]["with"]["ref"]
    == "${{ matrix.target == 'base' && format('refs/tags/{0}', env.SRT_BASE) || github.sha }}",
    "ABI checkout",
)
comparison = jobs["check_abi"]["steps"]
require(all("if" not in step for step in comparison), "conditional ABI step")
require(
    "abi-compliance-checker -l libsrt -old libsrt-base.dump -new libsrt-pr.dump || RES=$?"
    in next(
        step["run"] for step in comparison if step.get("name") == "abi-check"
    ).splitlines(),
    "strict old/new ABI comparison",
)
require(comparison[-1]["name"] == "Final result", "ABI status after report")
require(
    comparison[-2]["with"]["path"] == "compat_reports/compat_report.html",
    "ABI report upload",
)
publish = jobs["publish"]["steps"]
require(all("if" not in step for step in publish), "release requires prior success")
require(
    [step["with"]["name"] for step in publish[:-2]]
    == ["libsrt1.5-ceralive-amd64", "libsrt1.5-ceralive-arm64"],
    "release artifacts only",
)
require(
    [step["uses"] for step in publish][-2:]
    == ["softprops/action-gh-release@v3", "peter-evans/repository-dispatch@v4"],
    "release before downstream dispatch",
)
