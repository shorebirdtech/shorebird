#!/usr/bin/env python3
"""Fails when a GitHub Actions workflow runs only by hand or on a timer.

Tests run on an event: a push to main, the merge queue, a pull request, a
release. A workflow_dispatch-only test is forgotten, and a plain cron test
either burns minutes when nothing changed or reports a break days late. So a
workflow fails this check when:

  * its only trigger is workflow_dispatch (and maybe schedule), or
  * it has a schedule trigger at all.

workflow_call, workflow_run, repository_dispatch and every other event count as
event triggers; a reusable workflow is judged by its callers. A workflow whose
every job is gated to another owner's repository (upstream's own automations
in a fork, `if: github.repository == 'flutter/flutter'`) never runs here and is
skipped.

Automations that are meant to run that way (a roll, a tag sync, a dependency
bump, a drift monitor such as tf-plan, a person-run deploy) and timers that
exit when a fresh run already covers the current inputs say so with a marker
comment anywhere in the file, giving the reason:

    # trigger-lint: allow <why it runs by hand or on a timer>

A marker on a workflow that no longer needs it fails too, so the allowlist
stays the list of real exceptions.

Usage: check_workflow_triggers.py [workflow files or directories...]
With no arguments it checks .github/workflows in the current directory.
Exits 0 when every workflow passes, 1 when any fails, 2 on a usage error.

The copy in shorebirdtech/_shorebird's tool/ is the source; other repos carry
a copy of it.
"""

import os
import re
import sys

try:
    import yaml
except ImportError:
    sys.exit("check_workflow_triggers.py needs PyYAML (python3 -m pip install pyyaml)")

MANUAL = {"workflow_dispatch"}
TIMER = {"schedule"}
MARKER = re.compile(r"^\s*#\s*trigger-lint:\s*allow\b(.*)$", re.MULTILINE)
MIN_WHY = 10


def triggers(doc):
    # PyYAML reads YAML 1.1, where a bare `on` key is the boolean true.
    on = doc.get("on", doc.get(True)) if isinstance(doc, dict) else None
    if isinstance(on, str):
        return {on}
    if isinstance(on, list):
        return set(on)
    if isinstance(on, dict):
        return set(on)
    return set()


OTHER_REPO = re.compile(r"github\.repository(?:_owner)?\s*==\s*'([^']+)'")


def gated_elsewhere(doc):
    """Whether every job runs only in a repository not under shorebirdtech."""
    jobs = doc.get("jobs")
    if not isinstance(jobs, dict) or not jobs:
        return False
    for job in jobs.values():
        cond = str(job.get("if", "")) if isinstance(job, dict) else ""
        repos = OTHER_REPO.findall(cond)
        if not repos or any(r.split("/")[0] == "shorebirdtech" for r in repos):
            return False
    return True


def check(path):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    try:
        doc = yaml.safe_load(text)
    except yaml.YAMLError as e:
        return [f"{path}: not valid YAML: {e}"]

    on = triggers(doc)
    if not on:
        return [f"{path}: no `on:` triggers found"]

    problems = []
    events = on - MANUAL - TIMER
    if gated_elsewhere(doc):
        pass
    elif not events:
        problems.append("runs only by hand or on a schedule; run it on the event that changes its inputs (push, merge_group, a release)")
    elif on & TIMER:
        problems.append("runs on a schedule as well as on events; drop the schedule")

    markers = MARKER.findall(text)
    if markers:
        why = markers[0].strip()
        if len(why) < MIN_WHY:
            return [f"{path}: `# trigger-lint: allow` needs a reason after it"]
        if not problems:
            return [f"{path}: has `# trigger-lint: allow` but runs on an event; remove the marker"]
        return []

    return [
        f"{path}: {p}, or mark it `# trigger-lint: allow <why>` if it is an automation"
        " or a timer that does nothing when a fresh run covers the current inputs"
        for p in problems
    ]


def workflow_files(args):
    if not args:
        args = [".github/workflows"]
    for arg in args:
        if os.path.isdir(arg):
            for name in sorted(os.listdir(arg)):
                if name.endswith((".yaml", ".yml")):
                    yield os.path.join(arg, name)
        elif os.path.isfile(arg):
            yield arg
        else:
            sys.stderr.write(f"{arg}: no such file or directory\n")
            sys.exit(2)


def main(args):
    files = list(workflow_files(args))
    if not files:
        sys.stderr.write("no workflow files found\n")
        return 2
    problems = [p for f in files for p in check(f)]
    for p in problems:
        print(p, file=sys.stderr)
    if problems:
        print(f"{len(problems)} workflow trigger problem(s) in {len(files)} file(s)", file=sys.stderr)
        return 1
    print(f"{len(files)} workflow(s) checked: every one runs on an event or says why not")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
