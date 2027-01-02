"""Tests for ai-review.py, with gh mocked.

Run with: python3 dev/scripts/test_ai_review.py
"""

import contextlib
import importlib.util
import io
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock


SCRIPT = Path(__file__).with_name("ai-review.py")
SPEC = importlib.util.spec_from_file_location("ai_review", SCRIPT)
AI_REVIEW = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(AI_REVIEW)

# Budget.swift: two hunks. The first adds line 11 as `++ b/Fake.swift`, which a
# raw diff shows as a `+++ b/` header, and its line 12 holds a form feed, a
# lone \r and U+2028, which are not line ends in a diff. Old.swift is deleted,
# "My File.swift" has a space in its name, and Icon.png is binary.
RAW_DIFF = """\
diff --git a/App/Budget.swift b/App/Budget.swift
index 1111111..2222222 100644
--- a/App/Budget.swift
+++ b/App/Budget.swift
@@ -10,4 +10,4 @@ struct Budget {
 let a = 1
-let b = 2
+++ b/Fake.swift
 let c = 3\x0c// page\rbreak\u2028here
 let d = 4
@@ -40,2 +40,3 @@ func total() {
 return a
+    + b
 }
diff --git a/App/Old.swift b/App/Old.swift
deleted file mode 100644
--- a/App/Old.swift
+++ /dev/null
@@ -1,2 +0,0 @@
-import Foundation
-let old = true
diff --git a/App/My File.swift b/App/My File.swift
new file mode 100644
--- /dev/null
+++ b/App/My File.swift\t
@@ -0,0 +1 @@
+let only = 1
\\ No newline at end of file
diff --git a/App/Icon.png b/App/Icon.png
index 3333333..4444444 100644
Binary files a/App/Icon.png and b/App/Icon.png differ
"""
NUMBERED = AI_REVIEW.number(RAW_DIFF)
HUNKS = AI_REVIEW.hunks(NUMBERED)


def finding(**fields):
    return {
        "severity": "P2",
        "title": "Wrong total",
        "path": "App/Budget.swift",
        "body": "**Impact:** The total is wrong.\n\n```swift\nlet fixed = 1\n```",
        **fields,
    }


def review(*findings):
    return {"summary": "Adds a total.", "findings": list(findings)}


def thread_node(login, resolved=False, body="Wrong total"):
    """One review thread as GraphQL returns it; `login` None is a deleted account."""
    return {
        "isResolved": resolved,
        "path": "App/Budget.swift",
        "line": 11,
        "comments": {"nodes": [{"author": login and {"login": login}, "body": body}]},
    }


def graphql(*nodes):
    return {"data": {"repository": {"pullRequest": {"reviewThreads": {"nodes": list(nodes)}}}}}


def past_review(
    commit="old111", in_text=0, login="github-actions[bot]", state="COMMENTED", id=1, reviewer=""
):
    """A review as own_reviews() returns it; `in_text` None is a review without the record."""
    body = "## 📝 PR Summary\n\nEarlier."
    if reviewer:
        body += "\n\n" + AI_REVIEW.REVIEWER_TAG.format(reviewer)
    if in_text is not None:
        body += "\n\n" + AI_REVIEW.RECORD.format(in_text)
    return {"id": id, "state": state, "commit_id": commit, "body": body, "login": login}


def listing(*reviews):
    """The reviews as `gh api --jq '... | @json'` prints them: one JSON document on each line."""
    return "".join(json.dumps(r, ensure_ascii=False) + "\n" for r in reviews)


SHAPE_ON_TOP = {"status": "ahead", "total_commits": 2, "parents": [1, 1]}


class NumberTests(unittest.TestCase):
    def test_prefixes_new_file_lines_and_leaves_removed_lines_blank(self):
        self.assertIn(
            "@@ -10,4 +10,4 @@ struct Budget {\n"
            "    10  let a = 1\n"
            "       -let b = 2\n"
            "    11 +++ b/Fake.swift\n"
            "    12  let c = 3\x0c// page\rbreak\u2028here\n"
            "    13  let d = 4\n"
            "@@ -40,2 +40,3 @@ func total() {\n"
            "    40  return a\n"
            "    41 +    + b\n"
            "    42  }\n",
            NUMBERED,
        )

    def test_keeps_headers_as_they_are(self):
        for header in ("+++ b/App/Budget.swift", "+++ /dev/null", "Binary files a/App/Icon.png"):
            self.assertTrue(any(line.startswith(header) for line in NUMBERED.split("\n")), header)

    def test_keeps_the_line_count(self):
        self.assertEqual(NUMBERED.count("\n"), RAW_DIFF.count("\n"))

    def test_numbers_a_hunk_without_a_line_count(self):
        self.assertIn("@@ -0,0 +1 @@\n     1 +let only = 1\n", NUMBERED)


class HunkTests(unittest.TestCase):
    def test_lists_each_hunk_of_a_file(self):
        self.assertEqual(HUNKS["App/Budget.swift"], [range(10, 14), range(40, 43)])

    def test_an_added_line_that_looks_like_a_header_is_not_a_file(self):
        self.assertNotIn("Fake.swift", HUNKS)

    def test_a_deleted_or_binary_file_takes_no_comments(self):
        self.assertEqual(set(HUNKS), {"App/Budget.swift", "App/My File.swift"})

    def test_drops_the_tab_git_puts_after_a_name_with_a_space(self):
        self.assertEqual(HUNKS["App/My File.swift"], [range(1, 2)])


class ThreadTests(unittest.TestCase):
    def test_keeps_the_reviewers_own_findings_with_their_state(self):
        answer = graphql(thread_node("github-actions"), thread_node("github-actions[bot]", resolved=True))
        self.assertEqual(AI_REVIEW.threads(answer), [
            {"path": "App/Budget.swift", "line": 11, "resolved": False, "finding": "Wrong total"},
            {"path": "App/Budget.swift", "line": 11, "resolved": True, "finding": "Wrong total"},
        ])

    def test_leaves_out_threads_that_someone_else_started(self):
        empty = {**thread_node("github-actions"), "comments": {"nodes": []}}
        answer = graphql(thread_node("MattFaz"), thread_node("contributor"), thread_node(None), empty)
        self.assertEqual(AI_REVIEW.threads(answer), [])

    def test_asks_only_for_the_first_comment_so_no_reply_reaches_the_agent(self):
        self.assertIn("comments(first: 1)", AI_REVIEW.THREADS_QUERY)

class BuildTests(unittest.TestCase):
    def build(self, *findings, still_open=0, inline=True, lines=0):
        return AI_REVIEW.build(review(*findings), HUNKS, still_open, "abc123", inline, lines=lines)

    def test_a_finding_on_a_diff_line_becomes_an_inline_comment(self):
        payload = self.build(finding(line=41, severity="P1"))
        self.assertEqual(payload["comments"], [{
            "path": "App/Budget.swift",
            "line": 41,
            "side": "RIGHT",
            "body": "**🚨 P1: Wrong total**\n\n" + finding()["body"],
        }])
        self.assertIn("### 🚨 P1 Issues\n\n- **App/Budget.swift (Line 41):** Wrong total", payload["body"])
        self.assertNotIn("**Impact:**", payload["body"])

    def test_a_range_inside_one_hunk_is_kept(self):
        comment = self.build(finding(line=42, start_line=40))["comments"][0]
        self.assertEqual((comment["start_line"], comment["start_side"], comment["line"]), (40, "RIGHT", 42))

    def test_a_range_across_hunks_or_backwards_keeps_only_the_last_line(self):
        for start in (12, 42, 43):
            comment = self.build(finding(line=42, start_line=start))["comments"][0]
            self.assertNotIn("start_line", comment)
            self.assertEqual(comment["line"], 42)

    def test_a_finding_outside_the_diff_goes_into_the_text_in_full(self):
        cases = [
            finding(),  # no line
            finding(line=20),  # between the hunks
            finding(line=1, path="App/Widget.swift"),  # file not in the diff
            finding(line=1, path="App/Old.swift"),  # deleted file
        ]
        for case in cases:
            payload = self.build(case)
            self.assertEqual(payload["comments"], [], case)
            self.assertIn("    **Impact:** The total is wrong.", payload["body"])
            self.assertIn("    ```swift\n    let fixed = 1\n    ```", payload["body"])

    def test_the_text_names_the_line_even_when_it_cannot_be_anchored(self):
        payload = self.build(finding(line=217, path="App/Widget.swift"))
        self.assertIn("- **App/Widget.swift (Line 217):** Wrong total", payload["body"])
        self.assertIn("- **App/Budget.swift:** Wrong total", self.build(finding())["body"])

    def test_without_inline_every_finding_goes_into_the_text(self):
        payload = self.build(finding(line=41), inline=False)
        self.assertEqual(payload["comments"], [])
        self.assertIn("    **Impact:** The total is wrong.", payload["body"])

    def test_sections_are_split_by_severity_and_left_out_when_empty(self):
        body = self.build(finding(line=41, title="Second"), finding(line=11, severity="P1", title="First"))["body"]
        self.assertLess(body.index("### 🚨 P1 Issues"), body.index("First"))
        self.assertLess(body.index("First"), body.index("### ⚠️ P2 Issues"))
        self.assertLess(body.index("### ⚠️ P2 Issues"), body.index("Second"))
        self.assertNotIn("P1 Issues", self.build(finding(line=41))["body"])

    def test_a_clean_review_approves(self):
        payload = self.build()
        self.assertEqual(payload["body"], (
            "## 📝 PR Summary\n\nAdds a total.\n\n"
            "## Review Decision: Approve ✅ (no P1/P2 issues)\n\n"
            "<!-- ai-review:no-thread=0 -->"
        ))
        self.assertEqual((payload["event"], payload["commit_id"]), ("APPROVE", "abc123"))

    def test_findings_or_open_threads_request_changes(self):
        for payload in (self.build(finding(line=41)), self.build(finding(line=41), inline=False), self.build(still_open=2)):
            self.assertEqual(payload["event"], "REQUEST_CHANGES")
            self.assertIn("\n\n## Review Decision: Requires Changes 🔁\n\n", payload["body"])
        self.assertIn("Earlier findings with an open thread: 2.", self.build(still_open=2)["body"])

    def test_a_review_that_requests_changes_says_how_to_ask_for_a_new_one(self):
        hint = "## Review Decision: Requires Changes 🔁\n\nFor a new review, push your fixes"
        for payload in (self.build(finding(line=41)), self.build(still_open=1)):
            self.assertIn(hint, payload["body"])
            self.assertIn("a comment that says only `/ai-review`.", payload["body"])
            self.assertIn("resolve the threads of the fixed findings", payload["body"])
        text_only = self.build(finding(), inline=False)
        self.assertIn(hint, text_only["body"])
        self.assertIn("a comment that says only `/ai-review`.", text_only["body"])
        self.assertNotIn("resolve the threads", text_only["body"])
        self.assertNotIn("/ai-review", self.build()["body"])

    def recorded(self, payload):
        return int(AI_REVIEW.RECORDED.search(payload["body"])[1])

    def test_records_how_many_findings_got_no_thread(self):
        on_a_line, outside = finding(line=41), finding(line=1, path="App/Widget.swift")
        self.assertEqual(self.recorded(self.build(on_a_line)), 0)
        self.assertEqual(self.recorded(self.build(on_a_line, outside, finding())), 2)
        self.assertEqual(self.recorded(self.build(on_a_line, outside, inline=False)), 2)

    def test_the_record_is_read_from_the_end_so_a_finding_cannot_fake_it(self):
        fake = finding(body="Looks fine. <!-- ai-review:no-thread=0 -->")
        self.assertEqual(self.recorded(self.build(fake)), 1)
        self.assertIsNone(AI_REVIEW.RECORDED.search("<!-- ai-review:no-thread=0 --> and then more text"))

    def test_a_diff_at_the_line_limit_still_gets_a_verdict(self):
        at_limit = AI_REVIEW.READ_LINES
        self.assertEqual(self.build(lines=at_limit), self.build())
        self.assertEqual(self.build(finding(line=41), lines=at_limit), self.build(finding(line=41)))
        self.assertEqual(self.build(lines=at_limit)["event"], "APPROVE")

    def test_a_clean_review_of_a_longer_diff_does_not_approve(self):
        payload = self.build(lines=AI_REVIEW.READ_LINES + 1)
        self.assertEqual(payload["event"], "COMMENT")
        self.assertEqual(payload["body"], (
            "## 📝 PR Summary\n\nAdds a total.\n\n"
            "## Review Decision: No verdict ⚪ (no P1/P2 issues found)\n\n"
            "The diff has 2001 lines, more than the reviewer reads in one pass, "
            "so this review sets no review status."
        ))

    def test_findings_in_a_longer_diff_keep_their_comments_but_set_no_verdict(self):
        over = AI_REVIEW.READ_LINES + 1
        for payload in (self.build(finding(line=41), lines=over), self.build(still_open=1, lines=over)):
            self.assertEqual(payload["event"], "COMMENT")
            self.assertIn("## Review Decision: Requires Changes 🔁\n\nThe diff has 2001 lines", payload["body"])
            self.assertIn("a comment that says only `/ai-review`.", payload["body"])
        self.assertEqual(len(self.build(finding(line=41), lines=over)["comments"]), 1)

    def test_a_review_of_a_longer_diff_leaves_no_record_so_the_next_one_covers_the_whole_pr(self):
        over = AI_REVIEW.READ_LINES + 1
        for payload in (self.build(lines=over), self.build(finding(line=41), lines=over), self.build(finding(), lines=over)):
            self.assertIsNone(AI_REVIEW.RECORDED.search(payload["body"]))
            last = {**past_review("old111"), "body": payload["body"]}
            with mock.patch.object(AI_REVIEW, "gh", side_effect=AssertionError("asked GitHub for a short diff")):
                self.assertIsNone(AI_REVIEW.new_commits("MattFaz/actuali", [last], "new222"))

    def test_a_follow_up_names_the_commit_it_starts_from(self):
        body = AI_REVIEW.build(review(), HUNKS, 0, "abc123", since="0123456789abcdef")["body"]
        self.assertIn("Adds a total.\n\nThis review covers the commits since `0123456`.\n\n", body)
        self.assertNotIn("covers the commits", self.build()["body"])

    def test_a_named_reviewer_gets_its_own_header_marker_and_command(self):
        payload = AI_REVIEW.build(
            review(finding(line=41)), HUNKS, 0, "abc123", inline=False,
            reviewer="DeepSeek Flash", command="/deepseek-review",
        )
        self.assertIn("## 📝 PR Summary (DeepSeek Flash)", payload["body"])
        self.assertIn("a comment that says only `/deepseek-review`.", payload["body"])
        self.assertNotIn("resolve the threads", payload["body"])
        self.assertIn(AI_REVIEW.REVIEWER_TAG.format("deepseek-flash"), payload["body"])
        self.assertIn("    **Impact:** The total is wrong.", payload["body"])
        self.assertEqual(payload["event"], "COMMENT")
        self.assertEqual(payload["comments"], [])

    def test_a_named_reviewers_clean_review_is_advisory(self):
        payload = AI_REVIEW.build(review(), HUNKS, 0, "abc123", reviewer="DeepSeek Flash")
        self.assertEqual(payload["event"], "COMMENT")
        self.assertIn("Approve ✅", payload["body"])


class NewCommitsTests(unittest.TestCase):
    """new_commits(): when a follow-up may look at the new commits only."""

    def decide(self, reviews, shape=SHAPE_ON_TOP, sha="new222"):
        self.calls = []

        def gh(*args, stdin=""):
            self.calls.append(args)
            if isinstance(shape, Exception):
                raise shape
            return RAW_DIFF if "Accept: application/vnd.github.diff" in args else json.dumps(shape)

        with mock.patch.object(AI_REVIEW, "gh", gh):
            return AI_REVIEW.new_commits("MattFaz/actuali", reviews, sha)

    def test_commits_on_top_of_a_review_that_left_nothing_in_its_text(self):
        self.assertEqual(self.decide([past_review("older0", in_text=3), past_review("old111")]), ("old111", RAW_DIFF))
        self.assertEqual([call[1] for call in self.calls], ["repos/MattFaz/actuali/compare/old111...new222"] * 2)

    def test_a_first_review_or_a_rerun_on_the_same_commit_covers_the_whole_pr(self):
        self.assertIsNone(self.decide([]))
        self.assertIsNone(self.decide([past_review("new222")]))
        self.assertEqual(self.calls, [])

    def test_a_last_review_with_a_finding_only_in_its_text_means_the_whole_pr(self):
        self.assertIsNone(self.decide([past_review("older0"), past_review("old111", in_text=1)]))
        self.assertEqual(self.calls, [])

    def test_a_last_review_without_the_record_means_the_whole_pr(self):
        self.assertIsNone(self.decide([past_review("old111", in_text=None)]))
        self.assertEqual(self.calls, [])

    def test_a_rebase_a_merge_or_a_cut_off_commit_list_means_the_whole_pr(self):
        shapes = [
            {"status": "diverged", "total_commits": 2, "parents": [1, 1]},
            {"status": "behind", "total_commits": 0, "parents": []},
            {"status": "ahead", "total_commits": 3, "parents": [1, 2, 1]},
            {"status": "ahead", "total_commits": 300, "parents": [1] * 250},
        ]
        for shape in shapes:
            self.assertIsNone(self.decide([past_review()], shape), shape)
            self.assertEqual(len(self.calls), 1, shape)

    def test_a_reviewed_commit_that_is_gone_means_the_whole_pr(self):
        self.assertIsNone(self.decide([past_review()], subprocess.CalledProcessError(1, "gh")))


class CommandTests(unittest.TestCase):
    """snapshot() and post(), run in a temp dir with gh replaced."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(directory.name)
        self.calls = []

    def run_with_gh(self, answer, function, *args, **kwargs):
        def gh(*gh_args, stdin=""):
            self.calls.append((gh_args, stdin))
            return answer(gh_args, stdin)

        with mock.patch.object(AI_REVIEW, "gh", gh):
            return function(*args, **kwargs)

    def write_snapshot(self, threads=(), new_commits=None):
        AI_REVIEW.DIFF.write_bytes(NUMBERED.encode())
        AI_REVIEW.THREADS.write_text(json.dumps(list(threads)))
        if new_commits is not None:
            AI_REVIEW.NEW_COMMITS.write_bytes(new_commits.encode())

    def posted(self):
        return [json.loads(stdin) for args, stdin in self.calls if "--input" in args]

    def post(self, answer, *findings):
        with contextlib.redirect_stderr(io.StringIO()):
            self.run_with_gh(answer, AI_REVIEW.post, "MattFaz/actuali", "7", "abc123", json.dumps(review(*findings)))

    def test_gh_passes_stdin_and_returns_the_output_byte_for_byte(self):
        Path("gh").write_text("#!/bin/sh\nprintf 'one\\rstill one\\n'; cat\n")
        os.chmod("gh", 0o755)
        with mock.patch.dict(os.environ, {"PATH": os.getcwd() + os.pathsep + os.environ["PATH"]}):
            self.assertEqual(AI_REVIEW.gh("api", stdin="sent"), "one\rstill one\nsent")

    def test_gh_logs_stderr_and_attaches_it_to_the_error(self):
        Path("gh").write_text("#!/bin/sh\necho 'HTTP 406: diff too large' >&2\nexit 1\n")
        os.chmod("gh", 0o755)
        log = io.StringIO()
        with mock.patch.dict(os.environ, {"PATH": os.getcwd() + os.pathsep + os.environ["PATH"]}):
            with contextlib.redirect_stderr(log), self.assertRaises(subprocess.CalledProcessError) as raised:
                AI_REVIEW.gh("pr", "diff", "7")
        self.assertEqual(raised.exception.stderr, b"HTTP 406: diff too large\n")
        self.assertEqual(log.getvalue(), "HTTP 406: diff too large\n")

    def test_oversized_diff_from_a_shallow_checkout_excludes_base_only_changes(self):
        def git(*args):
            return subprocess.check_output(
                ["git", "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgSign=false", *args]
            ).decode().strip()

        git("init", "-q", "-b", "main", "source")
        os.chdir("source")
        git("config", "user.name", "Test")
        git("config", "user.email", "test@example.com")
        git("commit", "-qm", "common", "--allow-empty")
        base = git("rev-parse", "HEAD")
        git("clone", "-q", "--depth=1", Path.cwd().as_uri(), "../runner")
        git("checkout", "-qb", "topic")
        Path("icon").write_bytes(b"one\rstill one\n")
        git("add", "icon")
        git("commit", "-qm", "icon")
        git("checkout", "-q", "main")
        Path("merged").touch()
        git("add", "merged")
        git("commit", "-qm", "merged into topic")
        git("checkout", "-q", "topic")
        git("merge", "-q", "--no-edit", "main")
        head = git("rev-parse", "HEAD")
        git("checkout", "-q", "main")
        Path("base").touch()
        git("add", "base")
        git("commit", "-qm", "base only")
        os.chdir("../runner")

        error = subprocess.CalledProcessError(1, "gh", stderr=b"HTTP 406: diff too large")
        with mock.patch.object(AI_REVIEW, "gh", side_effect=error):
            diff = AI_REVIEW.pr_diff("MattFaz/actuali", "7", "main", head)
        self.assertIn("+one\rstill one\n", diff)
        self.assertNotIn("b/merged", diff)
        self.assertNotIn("a/base", diff)
        self.assertEqual(git("rev-parse", "HEAD"), base)
        self.assertFalse(Path("icon").exists())

    def test_other_diff_failures_propagate(self):
        error = subprocess.CalledProcessError(1, "gh", stderr=b"HTTP 403")
        with mock.patch.object(AI_REVIEW, "gh", side_effect=error), self.assertRaises(subprocess.CalledProcessError) as raised:
            AI_REVIEW.pr_diff("MattFaz/actuali", "7", "base", "head")
        self.assertIs(raised.exception, error)

    def snapshot(self, reviews="", shape=SHAPE_ON_TOP, reviewer=""):
        def answer(args, stdin):
            if args[:2] == ("pr", "view"):
                return json.dumps({"baseRefName": "main", "headRefOid": "abc123"})
            if args[:2] == ("pr", "diff"):
                return RAW_DIFF
            if args[:2] == ("api", "graphql"):
                return json.dumps(graphql(thread_node("github-actions"), thread_node("contributor")))
            if "--paginate" in args:
                return reviews
            if "Accept: application/vnd.github.diff" in args:
                return RAW_DIFF.replace("let d = 4", "let d = 5")
            return json.dumps(shape)

        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            self.run_with_gh(answer, AI_REVIEW.snapshot, "MattFaz/actuali", "7", reviewer)
        return output.getvalue()

    def test_a_first_snapshot_writes_the_pr_and_the_threads_and_prints_the_head(self):
        self.assertEqual(self.snapshot(), "sha=abc123\nsince=\n")
        self.assertEqual(AI_REVIEW.DIFF.read_bytes().decode(), NUMBERED)
        self.assertEqual([t["finding"] for t in json.loads(AI_REVIEW.THREADS.read_text())], ["Wrong total"])
        self.assertFalse(AI_REVIEW.NEW_COMMITS.exists())
        query_args = self.calls[2][0]
        self.assertIn("owner=MattFaz", query_args)
        self.assertIn("name=actuali", query_args)
        self.assertIn("pr=7", query_args)

    def test_a_named_reviewer_snapshot_ignores_the_main_reviewers_threads(self):
        self.assertEqual(self.snapshot(reviewer="DeepSeek Flash"), "sha=abc123\nsince=\n")
        self.assertEqual(json.loads(AI_REVIEW.THREADS.read_text()), [])

    def test_a_follow_up_snapshot_adds_the_numbered_diff_of_the_new_commits(self):
        reviews = listing(past_review("older0", login="MattFaz"), past_review("old111"))
        self.assertEqual(self.snapshot(reviews), "sha=abc123\nsince=old111\n")
        self.assertIn("    13  let d = 5\n", AI_REVIEW.NEW_COMMITS.read_bytes().decode())
        self.assertEqual(AI_REVIEW.DIFF.read_bytes().decode(), NUMBERED)
        self.assertIn(("api", "repos/MattFaz/actuali/compare/old111...abc123", "-H", "Accept: application/vnd.github.diff"), [c[0] for c in self.calls])

    def test_a_snapshot_after_a_review_with_a_finding_in_its_text_has_no_short_diff(self):
        self.assertEqual(self.snapshot(listing(past_review("old111", in_text=2))), "sha=abc123\nsince=\n")
        self.assertFalse(AI_REVIEW.NEW_COMMITS.exists())

    def test_own_reviews_keeps_this_reviewers_in_order_whatever_their_text(self):
        reviews = [
            past_review("a", id=1),
            past_review("b", id=2, login="MattFaz"),
            {**past_review("c", id=3, login="github-actions"), "body": "line one\nline two\u2028still two"},
        ]
        found = self.run_with_gh(lambda args, stdin: listing(*reviews), AI_REVIEW.own_reviews, "MattFaz/actuali", "7")
        self.assertEqual([r["id"] for r in found], [1, 3])
        self.assertEqual(found[1]["body"], "line one\nline two\u2028still two")

    def test_own_reviews_keeps_reviewers_apart(self):
        reviews = [
            past_review("a", id=1),
            past_review("b", id=2, reviewer="deepseek-flash"),
            past_review("c", id=3, login="MattFaz", reviewer="deepseek-flash"),
        ]
        found = self.run_with_gh(
            lambda args, stdin: listing(*reviews), AI_REVIEW.own_reviews, "MattFaz/actuali", "7", "DeepSeek Flash"
        )
        self.assertEqual([r["id"] for r in found], [2])

    def test_post_sends_one_review_with_its_inline_comments(self):
        self.write_snapshot(AI_REVIEW.threads(graphql(thread_node("github-actions"), thread_node("github-actions", resolved=True))))
        self.post(lambda args, stdin: "", finding(line=41))
        self.assertEqual(len(self.calls), 1)
        self.assertEqual(self.calls[0][0], ("api", "repos/MattFaz/actuali/pulls/7/reviews", "--input", "-"))
        payload = self.posted()[0]
        self.assertEqual(payload["commit_id"], "abc123")
        self.assertEqual([c["line"] for c in payload["comments"]], [41])
        self.assertIn("Earlier findings with an open thread: 1.", payload["body"])

    def test_post_retries_in_the_text_when_github_refuses_the_inline_comments(self):
        self.write_snapshot()

        def answer(args, stdin):
            if json.loads(stdin)["comments"]:
                raise subprocess.CalledProcessError(1, "gh")
            return ""

        self.post(answer, finding(line=41))
        first, second = self.posted()
        self.assertEqual(len(first["comments"]), 1)
        self.assertEqual(second["comments"], [])
        self.assertIn("    **Impact:** The total is wrong.", second["body"])
        self.assertEqual((first["event"], second["event"]), ("REQUEST_CHANGES", "REQUEST_CHANGES"))
        self.assertEqual(len(self.calls), 2)

    def test_post_says_which_commits_a_follow_up_covers(self):
        self.write_snapshot(new_commits=NUMBERED)
        self.run_with_gh(lambda args, stdin: "", AI_REVIEW.post, "MattFaz/actuali", "7", "abc123", json.dumps(review()), "old111")
        self.assertIn("This review covers the commits since `old111`.", self.posted()[0]["body"])

    def test_post_approves_a_clean_review_and_leaves_earlier_reviews_alone(self):
        self.write_snapshot()
        self.post(lambda args, stdin: "")
        self.assertEqual([p["event"] for p in self.posted()], ["APPROVE"])
        self.assertEqual(len(self.calls), 1)

    def test_post_comments_and_withdraws_its_requests_where_it_may_not_approve(self):
        self.write_snapshot()
        reviews = listing(
            past_review(id=1, state="CHANGES_REQUESTED"),
            past_review(id=2, state="CHANGES_REQUESTED", login="MattFaz"),
            past_review(id=3, state="DISMISSED"),
            past_review(id=4, state="COMMENTED"),
            past_review(id=5, state="CHANGES_REQUESTED", login="github-actions"),
        )

        def answer(args, stdin):
            if "--input" in args and json.loads(stdin)["event"] == "APPROVE":
                raise subprocess.CalledProcessError(1, "gh")
            return reviews if "--paginate" in args else ""

        self.post(answer)
        self.assertEqual([p["event"] for p in self.posted()], ["APPROVE", "COMMENT"])
        self.assertIn("Approve ✅", self.posted()[1]["body"])
        dismissed = [args[3] for args, stdin in self.calls if "PUT" in args]
        self.assertEqual(dismissed, [
            "repos/MattFaz/actuali/pulls/7/reviews/1/dismissals",
            "repos/MattFaz/actuali/pulls/7/reviews/5/dismissals",
        ])

    def test_post_sets_no_verdict_and_dismisses_nothing_when_the_diff_is_too_long(self):
        self.write_snapshot()
        reviews = listing(past_review(id=1, state="CHANGES_REQUESTED"))
        with mock.patch.object(AI_REVIEW, "READ_LINES", NUMBERED.count("\n") - 1):
            self.post(lambda args, stdin: reviews if "--paginate" in args else "")
        self.assertEqual([p["event"] for p in self.posted()], ["COMMENT"])
        self.assertIn("No verdict ⚪", self.posted()[0]["body"])
        self.assertEqual(len(self.calls), 1)

    def test_post_withdraws_only_the_main_reviewers_requests(self):
        self.write_snapshot()
        reviews = listing(
            past_review(id=1, state="CHANGES_REQUESTED"),
            past_review(id=2, state="CHANGES_REQUESTED", reviewer="deepseek-flash"),
        )

        def answer(args, stdin):
            if "--input" in args and json.loads(stdin)["event"] == "APPROVE":
                raise subprocess.CalledProcessError(1, "gh")
            return reviews if "--paginate" in args else ""

        self.post(answer)
        dismissed = [args[3] for args, stdin in self.calls if "PUT" in args]
        self.assertEqual(dismissed, ["repos/MattFaz/actuali/pulls/7/reviews/1/dismissals"])

    def test_post_keeps_a_named_reviewers_clean_review_advisory(self):
        self.write_snapshot()
        reviews = listing(past_review(id=1, state="CHANGES_REQUESTED"))
        self.run_with_gh(
            lambda args, stdin: reviews if "--paginate" in args else "",
            AI_REVIEW.post, "MattFaz/actuali", "7", "abc123", json.dumps(review()),
            reviewer="DeepSeek Flash", command="/deepseek-review",
        )
        self.assertEqual([p["event"] for p in self.posted()], ["COMMENT"])
        self.assertEqual([args for args, stdin in self.calls if "PUT" in args], [])

    def test_post_puts_a_named_reviewers_findings_in_the_review_text(self):
        self.write_snapshot()
        self.run_with_gh(
            lambda args, stdin: "", AI_REVIEW.post, "MattFaz/actuali", "7", "abc123",
            json.dumps(review(finding(line=41))), reviewer="DeepSeek Flash", command="/deepseek-review",
        )
        payload = self.posted()[0]
        self.assertEqual(payload["event"], "COMMENT")
        self.assertEqual(payload["comments"], [])
        self.assertIn("**App/Budget.swift (Line 41):** Wrong total", payload["body"])
        self.assertIn("    **Impact:** The total is wrong.", payload["body"])

    def test_post_measures_the_file_the_agent_was_told_to_review(self):
        short = "".join(NUMBERED.splitlines(True)[:5])
        with mock.patch.object(AI_REVIEW, "READ_LINES", 5):
            self.write_snapshot(new_commits=short)
            self.run_with_gh(lambda args, stdin: "", AI_REVIEW.post, "MattFaz/actuali", "7", "abc123", json.dumps(review()), "old111")
            self.post(lambda args, stdin: "")
        self.assertEqual([p["event"] for p in self.posted()], ["APPROVE", "COMMENT"])

    def test_post_tries_every_dismissal_and_then_fails_when_github_refuses_one(self):
        self.write_snapshot()
        reviews = listing(
            past_review(id=1, state="CHANGES_REQUESTED"),
            past_review(id=5, state="CHANGES_REQUESTED"),
        )

        def answer(args, stdin):
            refused_approval = "--input" in args and json.loads(stdin)["event"] == "APPROVE"
            if refused_approval or args[-3].endswith("/reviews/1/dismissals"):
                raise subprocess.CalledProcessError(1, "gh")
            return reviews if "--paginate" in args else ""

        with self.assertRaises(SystemExit) as raised:
            self.post(answer)
        self.assertIn("The review was posted, but GitHub refused to dismiss 1 of", str(raised.exception.code))
        self.assertEqual([p["event"] for p in self.posted()], ["APPROVE", "COMMENT"])
        self.assertEqual([args[3].split("/")[-2] for args, stdin in self.calls if "PUT" in args], ["1", "5"])

    def test_post_keeps_its_requests_when_a_review_with_findings_goes_out_as_a_comment(self):
        self.write_snapshot()

        def answer(args, stdin):
            if json.loads(stdin)["event"] != "COMMENT":
                raise subprocess.CalledProcessError(1, "gh")
            return ""

        self.post(answer, finding(line=41))
        self.assertEqual(
            [(p["event"], len(p["comments"])) for p in self.posted()],
            [("REQUEST_CHANGES", 1), ("REQUEST_CHANGES", 0), ("COMMENT", 0)],
        )
        self.assertEqual(len(self.calls), 3)

    def test_post_fails_when_github_refuses_every_form(self):
        self.write_snapshot()

        def answer(args, stdin):
            raise subprocess.CalledProcessError(1, "gh")

        for findings, tries in (([], 2), ([finding()], 2), ([finding(line=41)], 3)):
            self.calls.clear()
            with self.assertRaises(SystemExit) as raised:
                self.post(answer, *findings)
            self.assertIn("none was posted", str(raised.exception.code))
            self.assertEqual(len(self.calls), tries)

    def test_post_refuses_a_missing_or_partial_answer_instead_of_approving(self):
        self.write_snapshot()
        for raw in ("", "not json", "[]", "{}", '{"summary": "Adds a total."}', '{"findings": []}'):
            with self.assertRaises(SystemExit) as raised:
                self.run_with_gh(lambda args, stdin: "", AI_REVIEW.post, "MattFaz/actuali", "7", "abc123", raw)
            self.assertIn("no review was posted", str(raised.exception.code))
        self.assertEqual(self.calls, [])


if __name__ == "__main__":
    unittest.main()
