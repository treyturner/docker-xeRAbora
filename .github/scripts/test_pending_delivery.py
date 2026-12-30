import runpy
from pathlib import Path
import unittest
from unittest.mock import patch


scan = runpy.run_path(str(Path(__file__).with_name("pending-delivery.py")))


class PendingTests(unittest.TestCase):
    def setUp(self):
        self.ready = dict(id=7, expired=False, name="xerabora-ready-v3.0.0-42-1", created_at="12:04",
                          workflow_run=dict(head_repository_id=1475998998, head_branch="main", id=42, head_sha="abc"))
        self.done = dict(self.ready, name="xerabora-delivered-v3.0.0-42-1", created_at="12:20",
                         workflow_run=dict(self.ready["workflow_run"], id=99))
        self.run = dict(id=42, head_branch="main", head_sha="abc", workflow_id=434127384,
                        status="completed", conclusion="failure", event="push")
        self.writer = dict(name="resume (7) / publish / deliver", started_at="12:10", completed_at="12:23",
                           conclusion="success")
        self.jobs = {42: [dict(name="publish / qualify", started_at="12:02", completed_at="12:07",
                               conclusion="success")], 99: [self.writer]}
        self.runs = {42: self.run, 99: dict(self.run, id=99, event="schedule", workflow_id=434127385)}
        self.enterContext(patch.dict(scan["select"].__globals__, get=self.get, pages=self.pages))

    def get(self, path):
        return self.runs[int(path.split("/")[2])]

    def pages(self, path, key):
        if key == "workflow_runs":
            return self.runs.values()
        if path.startswith("actions/runs/42/"):
            self.assertIn("/attempts/", path)
        return self.jobs[int(path.split("/")[2])]

    def test_failed_delivery_picked_even_on_newer_check(self):
        self.assertEqual(scan["select"]([self.ready], ""), (["7"], False))
        self.assertEqual(scan["select"]([self.ready], "v3.0.0"), (["7"], True))
        self.assertEqual(scan["select"]([self.ready], "v4.0.0"), (["7"], False))

    def test_only_writer_can_close_the_handoff(self):
        self.assertEqual(scan["select"]([self.ready, self.done], ""), ([], False))
        self.done.update(created_at="12:01")
        self.assertEqual(scan["select"]([self.ready, self.done], ""), (["7"], False))

    def test_blocked_active_and_finished_are_not_replayed(self):
        self.writer.update(conclusion="failure")
        self.done.update(name="xerabora-blocked-v3.0.0-42-1")
        self.assertEqual(scan["select"]([self.ready, self.done], ""), ([], False))
        for state in [dict(status="in_progress"), dict(conclusion="success")]:
            with patch.dict(self.run, state):
                self.assertEqual(scan["select"]([self.ready], ""), ([], False))

    def test_conflicting_candidates_do_not_block_other_versions(self):
        alternate = dict(self.ready, name="xerabora-ready-v3.0.0-42-2", id=8)
        other = dict(self.ready, name="xerabora-ready-v2.9.0-42-1", id=9)
        self.assertEqual(scan["select"]([self.ready, alternate, other], ""), (["9"], False))
