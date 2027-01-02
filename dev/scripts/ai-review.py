#!/usr/bin/env python3
"""Fetch a pull request for the AI reviewer, then post its findings as one review.

.github/workflows/ai-review.yml and deepseek-review.yml run this on both sides
of their review agents. REVIEWER namespaces a workflow's own review history:

    PR=123 ai-review.py snapshot    # writes pr.diff, review-threads.json and, for a
                                    # follow-up, new-commits.diff; prints sha= and since=
    PR=123 HEAD_SHA=<sha> SINCE=<since> REVIEW=<the agent's JSON> ai-review.py post

The agent reads the two files and returns JSON. It has no tool that can post, so
this script is the only thing that writes to the pull request.

Tests: python3 dev/scripts/test_ai_review.py
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import textwrap
from pathlib import Path

DIFF = Path("pr.diff")
NEW_COMMITS = Path("new-commits.diff")
THREADS = Path("review-threads.json")
# Ends every review text: how many of its findings got no thread of their own.
# new_commits() needs that number, and the script writes it last, so text the
# model wrote after reading an untrusted diff cannot stand in for it.
RECORD = "<!-- ai-review:no-thread={} -->"
RECORDED = re.compile(r"<!-- ai-review:no-thread=(\d+) -->\s*\Z")
# Namespaces a second reviewer's history. The marker is at the end of a review
# (before its no-thread record), so a finding cannot fake one earlier in its text.
REVIEWER_TAG = "<!-- ai-review:reviewer={} -->"
REVIEWER_TAGGED = re.compile(
    r"<!-- ai-review:reviewer=([a-z0-9-]+) -->(?:\s*<!-- ai-review:no-thread=\d+ -->)?\s*\Z"
)
HUNK = re.compile(r"@@ -\d+(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
# GraphQL and REST name the workflow token's account differently.
BOT_LOGINS = {"github-actions", "github-actions[bot]"}
SECTIONS = {"P1": "🚨 P1", "P2": "⚠️ P2"}
# Above this many diff lines a review sets no verdict: an answer without
# findings could come from the first part of the file only, and the script
# cannot tell that apart from a clean review.
# ponytail: 2000 is what the agent's Read tool says it returns in one call, not
# a measured limit. Raise or drop it once a run shows that the agent reads a
# longer file to the end.
READ_LINES = 2000
# ponytail: one page. Past 100 threads on a PR the agent can repeat an earlier
# finding; paginate with `gh api graphql --paginate` then.
THREADS_QUERY = """
query($owner: String!, $name: String!, $pr: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $pr) {
      reviewThreads(first: 100) {
        nodes {
          isResolved
          path
          line
          comments(first: 1) { nodes { author { login } body } }
        }
      }
    }
  }
}
"""


def gh(*args: str, stdin: str = "") -> str:
    # Bytes, not text mode: text mode turns a lone \r inside a diff line into a
    # line break, and every line number after it would be one too high.
    result = subprocess.run(["gh", *args], input=stdin.encode(), capture_output=True)
    if result.stderr:
        print(result.stderr.decode(errors="replace"), end="", file=sys.stderr)
    result.check_returncode()
    return result.stdout.decode(errors="replace")


def number(diff: str) -> str:
    """Prefix every hunk line with its line number in the new file.

    The agent then copies a line number instead of counting from the hunk
    header, which goes wrong in a long hunk. The prefix also means no hunk line
    can look like a header: an added line `++ b/x` reads `+++ b/x` in a raw diff.
    """
    out = []
    old_left = new_left = new_line = 0
    # Not splitlines(): it also breaks on a form feed or U+2028 inside a line.
    for line in diff.removesuffix("\n").split("\n"):
        if old_left <= 0 and new_left <= 0:
            if match := HUNK.match(line):
                old_left, new_line, new_left = (
                    int(match[1] or 1),
                    int(match[2]),
                    int(match[3] or 1),
                )
            out.append(line)
        elif line.startswith("-"):
            old_left -= 1
            out.append(" " * 7 + line)
        elif line.startswith("\\"):
            out.append(" " * 7 + line)
        else:
            # An added line, or a context line, which is in the old file too.
            if not line.startswith("+"):
                old_left -= 1
            new_left -= 1
            out.append(f"{new_line:>6} {line}")
            new_line += 1
    return "\n".join(out) + "\n"


def reviewer_id(reviewer: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", reviewer.lower()).strip("-")


def reviewer_tag(reviewer: str) -> str:
    return REVIEWER_TAG.format(reviewer_id(reviewer)) if reviewer else ""


def belongs(body: str, reviewer: str) -> bool:
    """Whether a bot body is this reviewer's, keeping legacy Claude reviews separate."""
    match = REVIEWER_TAGGED.search(body)
    return (match[1] if match else "") == reviewer_id(reviewer)


def hunks(numbered: str) -> dict[str, list[range]]:
    """Each file's hunks as ranges of new-file lines. GitHub takes a comment only inside one."""
    result: dict[str, list[range]] = {}
    path = None
    for line in numbered.split("\n"):
        if line.startswith("diff --git "):
            path = None
        elif line.startswith("+++ b/"):
            # git ends the name with a tab when it contains a space.
            path = line[6:].rstrip("\t")
        elif path and (match := HUNK.match(line)):
            start = int(match[2])
            result.setdefault(path, []).append(range(start, start + int(match[3] or 1)))
    return result


def threads(graphql: dict) -> list[dict]:
    """The reviewer's own earlier findings, each with the state of its thread.

    Other people's threads and all replies stay out. The agent skips an issue
    these already list, so text that anyone can add to a pull request would be
    a way to silence a finding.
    """
    nodes = graphql["data"]["repository"]["pullRequest"]["reviewThreads"]["nodes"]
    return [
        {
            "path": node["path"],
            "line": node["line"],
            "resolved": node["isResolved"],
            "finding": first["body"],
        }
        for node in nodes
        for first in node["comments"]["nodes"][:1]
        # A deleted account has no author.
        if (first["author"] or {}).get("login") in BOT_LOGINS
    ]


def own_reviews(repo: str, pr: str, reviewer: str = "") -> list[dict]:
    """This reviewer's reviews on the pull request, oldest first."""
    listed = gh(
        "api", "--paginate", f"repos/{repo}/pulls/{pr}/reviews",
        "--jq", ".[] | {id, state, commit_id, body, login: .user.login} | @json",
    )
    reviews = [json.loads(line) for line in listed.split("\n") if line]
    return [
        review
        for review in reviews
        if review["login"] in BOT_LOGINS and belongs(review["body"], reviewer)
    ]


def new_commits(repo: str, reviews: list[dict], sha: str) -> tuple[str, str] | None:
    """(the last reviewed commit, the diff since then), or None for a review of the whole PR.

    A clean answer to the short diff turns the pull request green, so it is
    used only when both of these hold, and any doubt means the whole PR:

    - The new commits sit on top of the reviewed one. After a rebase or a
      merge from main, "everything since" also holds main's changes.
    - The last review recorded that every finding got a thread. Open threads
      keep the verdict red by count; a finding that lives only in the review
      text has nothing to bring it back.
    """
    if not reviews:
        return None
    last = reviews[-1]
    recorded = RECORDED.search(last["body"])
    if last["commit_id"] == sha or not recorded or int(recorded[1]):
        return None
    span = f"repos/{repo}/compare/{last['commit_id']}...{sha}"
    try:
        shape = json.loads(
            gh("api", span, "--jq", "{status, total_commits, parents: [.commits[].parents | length]}")
        )
        # "ahead" alone is not enough: a merge from main is ahead too, and its
        # commit has two parents. GitHub lists at most 250 commits.
        if (
            shape["status"] != "ahead"
            or shape["total_commits"] != len(shape["parents"])
            or set(shape["parents"]) != {1}
        ):
            return None
        return last["commit_id"], gh("api", span, "-H", "Accept: application/vnd.github.diff")
    except subprocess.CalledProcessError:
        # HTTP 404: the reviewed commit no longer exists.
        return None


def place(finding: dict, file_hunks: dict[str, list[range]]) -> dict | None:
    """The inline comment for a finding, or None when its line is not in the diff."""
    line = finding.get("line")
    hunk = next((h for h in file_hunks.get(finding["path"], []) if line in h), None)
    if hunk is None:
        return None
    comment = {
        "path": finding["path"],
        "line": line,
        "side": "RIGHT",
        "body": f"**{SECTIONS[finding['severity']]}: {finding['title']}**\n\n{finding['body']}",
    }
    start = finding.get("start_line")
    # GitHub refuses a range that leaves the hunk, so such a finding gets its last line only.
    if start in hunk and start < line:
        comment |= {"start_line": start, "start_side": "RIGHT"}
    return comment


def build(
    review: dict,
    file_hunks: dict[str, list[range]],
    still_open: int,
    sha: str,
    inline: bool = True,
    since: str = "",
    lines: int = 0,
    reviewer: str = "",
    command: str = "/ai-review",
) -> dict:
    """The body for GitHub's "create a review" call.

    A finding on a line of the diff becomes a comment on that line. Any other
    finding goes into the review text in full, as every finding does with
    `inline=False`. The review approves when nothing is open, and requests
    changes otherwise. When the reviewed diff has more than READ_LINES `lines`,
    it is a comment in both cases.
    """
    comments = []
    in_text = 0
    title = f"## 📝 PR Summary ({reviewer})" if reviewer else "## 📝 PR Summary"
    parts = [title, review["summary"]]
    if since:
        parts.append(f"This review covers the commits since `{since[:7]}`.")
    for severity, label in SECTIONS.items():
        entries = []
        for finding in review["findings"]:
            if finding["severity"] != severity:
                continue
            where = finding["path"] + (f" (Line {finding['line']})" if finding.get("line") else "")
            entry = f"- **{where}:** {finding['title']}"
            comment = place(finding, file_hunks) if inline else None
            if comment:
                comments.append(comment)
            else:
                in_text += 1
                entry += "\n\n" + textwrap.indent(finding["body"], "    ")
            entries.append(entry)
        if entries:
            parts += [f"### {label} Issues", "\n".join(entries)]
    if still_open:
        parts.append(
            f"Earlier findings with an open thread: {still_open}. "
            "Resolve each thread when its finding is fixed."
        )
    clean = not review["findings"] and not still_open
    long = lines > READ_LINES
    if not clean:
        decision = "Requires Changes 🔁"
    elif long:
        decision = "No verdict ⚪ (no P1/P2 issues found)"
    else:
        decision = "Approve ✅ (no P1/P2 issues)"
    parts.append("## Review Decision: " + decision)
    if long:
        # Not red either: only an approval of a later review could clear it,
        # and a diff this long never gets one. The line comments still stand.
        parts.append(
            f"The diff has {lines} lines, more than the reviewer reads in one pass, "
            "so this review sets no review status."
        )
    if not clean:
        # A push does not start a review; the comment is the workflow's
        # issue_comment trigger, which takes a comment that starts with this text.
        # A review with no inline comment owns no thread, so it has none to ask
        # about: only earlier findings (still_open) can need a thread resolved.
        resolve = "resolve the threads of the fixed findings, and " if comments or still_open else ""
        parts.append(
            f"For a new review, push your fixes, {resolve}"
            f"then add a comment that says only `{command}`."
        )
    if marker := reviewer_tag(reviewer):
        parts.append(marker)
    if not long:
        # Without the record the next review covers the whole PR again. A short
        # follow-up could otherwise approve what this review read only in part.
        parts.append(RECORD.format(in_text))
    return {
        "commit_id": sha,
        # Both workflows post as github-actions[bot], and one account has one
        # review state. A named trial reviewer must not replace Claude's.
        "event": "COMMENT" if long or reviewer else "APPROVE" if clean else "REQUEST_CHANGES",
        "body": "\n\n".join(parts),
        "comments": comments,
    }


def pr_diff(repo: str, pr: str, base_branch: str, head: str) -> str:
    try:
        return gh("pr", "diff", pr, "--repo", repo)
    except subprocess.CalledProcessError as error:
        if b"HTTP 406" not in (error.stderr or b""):
            raise

    # GitHub caps diff responses at 300 files. The depth-one workflow checkout
    # needs history for the merge base. Never check out the fork's tree.
    print("GitHub refused the diff, computing it locally", file=sys.stderr)
    fetch = ["git", "fetch", "--no-tags", "--no-recurse-submodules"]
    if subprocess.check_output(["git", "rev-parse", "--is-shallow-repository"]).strip() == b"true":
        fetch.append("--unshallow")
    # Use the current base branch to exclude changes already merged into the topic.
    base = "refs/ai-review/base"
    subprocess.run([*fetch, "origin", f"+refs/heads/{base_branch}:{base}", head], check=True)
    diff = subprocess.check_output(["git", "diff", "--no-ext-diff", "--no-textconv", f"{base}...{head}", "--"])
    return diff.decode(errors="replace")


def snapshot(repo: str, pr: str, reviewer: str = "") -> None:
    owner, name = repo.split("/")
    # ponytail: the head can move between these two calls. The comments then
    # carry line numbers from a newer diff than `sha`; GitHub either refuses
    # them (post() falls back) or shows them a few lines off.
    refs = json.loads(gh("pr", "view", pr, "--repo", repo, "--json", "baseRefName,headRefOid"))
    sha = refs["headRefOid"]
    DIFF.write_bytes(number(pr_diff(repo, pr, refs["baseRefName"], sha)).encode())
    fields = ["-f", f"query={THREADS_QUERY}", "-f", f"owner={owner}", "-f", f"name={name}", "-F", f"pr={pr}"]
    graphql = gh("api", "graphql", *fields)
    # A named reviewer posts no inline comments, so it owns no thread. The main
    # reviewer's threads would tell the trial agent to skip the issues it is
    # meant to compare, and post() would count them as open against the trial.
    own = [] if reviewer else threads(json.loads(graphql))
    THREADS.write_text(json.dumps(own, indent=2))
    since = ""
    if short := new_commits(repo, own_reviews(repo, pr, reviewer), sha):
        since, diff = short
        NEW_COMMITS.write_bytes(number(diff).encode())
    print(f"sha={sha}\nsince={since}")


def post(
    repo: str,
    pr: str,
    sha: str,
    raw: str,
    since: str = "",
    reviewer: str = "",
    command: str = "/ai-review",
) -> None:
    try:
        review = json.loads(raw)
    except ValueError:
        review = None
    if not isinstance(review, dict) or not {"summary", "findings"} <= review.keys():
        # Never read a missing answer as "no findings": that would post an approval.
        sys.exit("The review agent returned no usable JSON, so no review was posted.")
    file_hunks = hunks(DIFF.read_bytes().decode())
    still_open = sum(not thread["resolved"] for thread in json.loads(THREADS.read_text()))

    # The length of the file the agent was told to review.
    lines = (NEW_COMMITS if since else DIFF).read_bytes().count(b"\n")

    # A trial reviewer's findings stay in the review text: an inline comment
    # opens a thread, and Merge Ready waits for every thread to be resolved.
    wanted = build(
        review, file_hunks, still_open, sha, inline=not reviewer, since=since, lines=lines,
        reviewer=reviewer, command=command,
    )
    in_text = build(
        review, file_hunks, still_open, sha, inline=False, since=since, lines=lines,
        reviewer=reviewer, command=command,
    )
    # Each form asks less of GitHub than the one before. It drops a whole
    # review for one comment it cannot place (HTTP 422), and it refuses an
    # approval from a workflow unless the repo setting "Allow GitHub Actions to
    # create and approve pull requests" is on (HTTP 422 too). A weaker review
    # is better than a lost one.
    forms = [wanted, in_text, {**in_text, "event": "COMMENT"}]
    for index, payload in enumerate(forms):
        if payload in forms[:index]:
            continue
        try:
            gh("api", f"repos/{repo}/pulls/{pr}/reviews", "--input", "-", stdin=json.dumps(payload))
            break
        except subprocess.CalledProcessError:
            print(
                f"GitHub refused the review as {payload['event']} "
                f"with {len(payload['comments'])} line comments.",
                file=sys.stderr,
            )
    else:
        sys.exit("GitHub refused every form of the review, so none was posted.")
    if wanted["event"] == "APPROVE" and payload["event"] != "APPROVE":
        withdraw_requests(repo, pr)


def withdraw_requests(repo: str, pr: str) -> None:
    """Dismiss this reviewer's standing requests for changes.

    An approval replaces them by itself. A comment does not, so without this a
    pull request stays "changes requested" after its findings are fixed,
    wherever the workflow may not approve.
    """
    refused = 0
    for review in own_reviews(repo, pr):
        if review["state"] == "CHANGES_REQUESTED":
            try:
                gh(
                    "api", "-X", "PUT", f"repos/{repo}/pulls/{pr}/reviews/{review['id']}/dismissals",
                    "-f", "message=The latest AI review found no P1/P2 issues.",
                )
            except subprocess.CalledProcessError:
                refused += 1
    if refused:
        # The review is out, but the job still fails: nothing else shows why
        # the pull request keeps reading "changes requested".
        sys.exit(
            f"The review was posted, but GitHub refused to dismiss {refused} of this "
            "reviewer's earlier requests for changes, so the pull request still shows them."
        )


if __name__ == "__main__":
    repo, pr = os.environ["GITHUB_REPOSITORY"], os.environ["PR"]
    reviewer = os.environ.get("REVIEWER", "")
    if sys.argv[1:] == ["snapshot"]:
        snapshot(repo, pr, reviewer)
    elif sys.argv[1:] == ["post"]:
        post(
            repo,
            pr,
            os.environ["HEAD_SHA"],
            os.environ.get("REVIEW", ""),
            os.environ.get("SINCE", ""),
            reviewer,
            os.environ.get("REVIEW_COMMAND", "/ai-review"),
        )
    else:
        sys.exit(__doc__)
