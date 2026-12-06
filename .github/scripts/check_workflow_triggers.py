#!/usr/bin/env python3
# cspell:words gollum
"""Fails when a GitHub Actions workflow runs only by hand or on a timer.

Tests run on an event: a push to main, the merge queue, a pull request, a
release. A workflow_dispatch-only test is forgotten, and a plain cron test
either burns minutes when nothing changed or reports a break days late. So a
workflow fails this check when:

  * its only trigger is workflow_dispatch (and maybe schedule), or
  * it has a schedule trigger at all.

workflow_call, workflow_run, repository_dispatch and every other event count as
event triggers; a reusable workflow is judged by its callers. A workflow whose
every job is gated to another owner's repository (upstream's own bots in a
fork, `if: github.repository == 'flutter/flutter'`) never runs here and is
skipped.

Workflows meant to run that way (a roll, a tag sync, a dependency
bump, a drift monitor such as tf-plan, a person-run deploy) and timers that
exit when a fresh run already covers the current inputs say so with a marker
comment at column 0 (put it above `on:`), giving the reason:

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

# Standard library only, so it runs on any python3 (macOS's included) with no
# setup. It reads just two top-level blocks, `on:` and `jobs:`, by their
# indentation, which is all of YAML this check needs.

MANUAL = {"workflow_dispatch"}
TIMER = {"schedule"}
# Column 0 only, like `on:` itself, so a shell comment inside a step's
# `run: |` script is never a marker.
MARKER = re.compile(r"^#\s*trigger-lint:\s*allow\b(.*)$", re.MULTILINE)
MIN_WHY = 10
# GitHub's workflow trigger events. A name outside it means the `on:` block
# was written in a form this reader doesn't follow (a flow map, an anchor),
# so the check fails rather than guess.
EVENTS = {
    "branch_protection_rule", "check_run", "check_suite", "create", "delete",
    "deployment", "deployment_status", "discussion", "discussion_comment",
    "fork", "gollum", "issue_comment", "issues", "label", "merge_group",
    "milestone", "page_build", "project", "project_card", "project_column",
    "public", "pull_request", "pull_request_review",
    "pull_request_review_comment", "pull_request_target", "push",
    "registry_package", "release", "repository_dispatch", "schedule", "status",
    "watch", "workflow_call", "workflow_dispatch", "workflow_run",
}
KEY = re.compile(r"^(\s*)(?:-\s+)?[\"']?([\w-]+)[\"']?\s*:(?:\s+(.*))?$")
ITEM = re.compile(r"^\s*-\s+[\"']?([\w-]+)[\"']?\s*(?:#.*)?$")
OTHER_REPO = re.compile(r"github\.repository(?:_owner)?\s*==\s*'([^']+)'")


def content(line):
    return line.strip() and not line.lstrip().startswith("#")


def indent(line):
    return len(line) - len(line.lstrip())


def strip_comment(value):
    return re.sub(r"(?:^|\s+)#.*$", "", value or "").strip()


def top_level(lines, names):
    """The inline value and indented body of the first column-0 key in names."""
    for i, line in enumerate(lines):
        m = KEY.match(line)
        if m and not m.group(1) and m.group(2) in names and not line.startswith("-"):
            body = []
            for rest in lines[i + 1:]:
                # A block list may sit at column 0 under its key.
                if content(rest) and indent(rest) == 0 and not rest.startswith("-"):
                    break
                body.append(rest)
            return strip_comment(m.group(3)), body
    return None, []


def children(body):
    """(key, inline value, lines under it, is a list item) for each entry at
    the body's outermost indent."""
    entries = []
    lines = [l for l in body if content(l)]
    if not lines:
        return entries
    base = min(indent(l) for l in lines)
    for line in body:
        if content(line) and indent(line) == base:
            item, kv = ITEM.match(line), KEY.match(line)
            if item:
                entries.append((item.group(1), "", [], True))
            elif kv:
                is_item = line.lstrip().startswith("-")
                entries.append((kv.group(2), strip_comment(kv.group(3)), [], is_item))
            else:
                entries.append((line.strip(), "", [], False))
        elif entries:
            entries[-1][2].append(line)
    return entries


def triggers(lines):
    inline, body = top_level(lines, {"on", "true"})
    if inline:
        if inline.startswith("["):
            return {t.strip().strip("\"'") for t in inline.strip("[]").split(",") if t.strip()}
        if inline.startswith("{"):
            return set(re.findall(r"([\w-]+)\s*:", inline))
        return {inline.strip("\"'")}
    entries = children(body)
    # `schedule:` may hold its `- cron:` list at its own indent; when the
    # triggers are keys, list items among them belong to the key above.
    keys = [e for e in entries if not e[3]]
    return {e[0] for e in (keys or entries)}


def gated_elsewhere(lines):
    """Whether every job runs only in a repository not under shorebirdtech."""
    jobs = children(top_level(lines, {"jobs"})[1])
    if not jobs:
        return False
    for _, _, job, _ in jobs:
        cond = " ".join(
            " ".join([value] + [strip_comment(l) for l in under])
            for key, value, under, is_item in children(job)
            # A step list may sit at `steps:`'s own indent; a step's `- if:`
            # is not the job's.
            if key == "if" and not is_item
        )
        repos = OTHER_REPO.findall(cond)
        # An `||` may let the job run here too (`... || github.event_name ==
        # 'workflow_dispatch'`), so only a plain gate counts.
        # A negation (`!(...)`, `!=`) may mean the reverse. GitHub compares
        # strings case-insensitively.
        if (
            not repos
            or "||" in cond
            or "!" in cond
            or any(r.split("/")[0].lower() == "shorebirdtech" for r in repos)
        ):
            return False
    return True


def check(path):
    with open(path, encoding="utf-8") as f:
        text = f.read()
    lines = text.splitlines()

    on = triggers(lines)
    if not on:
        return [f"{path}: no `on:` triggers found"]

    unknown = sorted(on - EVENTS)
    if unknown:
        return [f"{path}: can't read `on:` (found {', '.join(unknown)}, not GitHub events); write it as a block of event keys"]

    problems = []
    events = on - MANUAL - TIMER
    if gated_elsewhere(lines):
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
        f"{path}: {p}, or mark it `# trigger-lint: allow <why>` if it is a bot, a release"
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
