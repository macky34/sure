import importlib.util
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).parents[1] / "gitlab/ci/sync.py"
spec = importlib.util.spec_from_file_location("gitlab_sync", SCRIPT)
sync = importlib.util.module_from_spec(spec)
with mock.patch("sys.dont_write_bytecode", True):
    spec.loader.exec_module(sync)


def git(repo, *args):
    identity = ["-c", "user.name=test", "-c", "user.email=test@example.com"]
    return subprocess.run(["git", "-C", repo, *identity, *args], capture_output=True, text=True, check=True).stdout.strip()


class SyncTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.github, self.gitlab = os.path.join(folder.name, "github"), os.path.join(folder.name, "gitlab")
        subprocess.run(["git", "init", "-q", "-b", "main", self.github], check=True)
        subprocess.run(["git", "init", "-q", "--bare", self.gitlab], check=True)
        git(self.github, "config", "uploadpack.allowFilter", "true")
        self.commit("first")
        patch = mock.patch.object(sync, "GITHUB", f"file://{self.github}")
        patch.start()
        self.addCleanup(patch.stop)

    def commit(self, message):
        git(self.github, "commit", "-q", "--allow-empty", "-m", message)
        return git(self.github, "rev-parse", "HEAD")

    def run_sync(self):
        with mock.patch("builtins.print"):
            sync.sync(f"file://{self.gitlab}")
        return sync.heads(f"file://{self.gitlab}")

    def test_copies_only_unmerged_branches_of_the_fork(self):
        git(self.github, "branch", "merged")
        main = self.commit("second")
        git(self.github, "checkout", "-q", "-b", "feature")
        feature = self.commit("feature")
        git(self.github, "update-ref", "refs/pull/1/head", feature)
        git(self.github, "branch", "production")

        self.assertEqual(self.run_sync(), {"main": main, "feature": feature})
        refs = git(self.gitlab, "for-each-ref", "--format=%(refname)")
        self.assertNotIn("refs/pull", refs)

    def test_follows_rewrites_and_deletions_but_keeps_production(self):
        git(self.github, "checkout", "-q", "-b", "feature")
        self.commit("feature")
        self.run_sync()
        released = git(self.github, "rev-parse", "main")
        git(self.gitlab, "branch", "production", released)

        git(self.github, "commit", "-q", "--amend", "--allow-empty", "-m", "rewritten")
        rewritten = git(self.github, "rev-parse", "HEAD")
        self.assertEqual(self.run_sync(), {"main": released, "feature": rewritten, "production": released})

        git(self.github, "checkout", "-q", "main")
        git(self.github, "branch", "-q", "-D", "feature")
        self.assertEqual(self.run_sync(), {"main": released, "production": released})

    def test_refuses_a_source_without_main(self):
        git(self.github, "branch", "-m", "other")
        with self.assertRaises(SystemExit):
            self.run_sync()


class ReportTest(unittest.TestCase):
    def test_uses_the_latest_pipeline(self):
        self.assertIsNone(sync.result_of([]))
        self.assertEqual(sync.result_of([{"id": 2, "status": "failed"}, {"id": 1, "status": "success"}]), "failure")
        self.assertEqual(sync.result_of([{"id": 1, "status": "running"}]), "pending")
        self.assertEqual(sync.result_of([{"id": 1, "status": "manual"}]), "success")
        self.assertIsNone(sync.result_of([{"id": 1, "status": "skipped"}]))

    def test_posts_only_changes_and_no_home_address(self):
        calls = []

        def request(url, headers, data=None):
            calls.append((url, data))
            if "/pipelines" in url:
                return [{"id": 1, "status": "success"}]
            return {"statuses": [{"context": "home-gitlab", "state": "success" if "/old/" in url else "pending"}]}

        environment = {"GITHUB_TOKEN": "github", "SURE_TOKEN": "gitlab"}
        with mock.patch.object(sync, "request", request), mock.patch.dict(os.environ, environment), \
                mock.patch("builtins.print"):
            sync.report("https://192.0.2.11/api", {"main": "new", "feature": "old"})
        posted = [(url, data) for url, data in calls if data]
        self.assertEqual([url.rsplit("/", 1)[1] for url, _ in posted], ["new"])
        self.assertNotIn("192.0.2.11", str(posted))

    def test_hides_tokens_in_git_errors(self):
        with mock.patch.dict(os.environ, {"SURE_TOKEN": "secret-value"}):
            with self.assertRaises(SystemExit) as caught:
                sync.git("ls-remote", "file:///nowhere/secret-value")
        self.assertNotIn("secret-value", str(caught.exception))


if __name__ == "__main__":
    unittest.main()
