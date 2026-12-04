import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

path = Path(__file__).resolve().parents[1] / "dashboard/server.py"
spec = importlib.util.spec_from_file_location("dashboard", path)
dashboard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dashboard)


class DashboardTests(unittest.TestCase):
    def test_daily_archive_never_overwrites_newer_local_observation(self):
        with tempfile.TemporaryDirectory() as folder:
            monitor = dashboard.Monitor(Path(folder))
            older = {"day": "2026-12-03", "at": "2026-12-03T18:30:00+09:00", "tracking": 2}
            monitor.save({**older, "at": "2026-12-03T10:30:00Z", "tracking": 3})
            today = {"day": "2026-12-04", "at": "2026-12-04T18:30:00+09:00", "tracking": 0}
            monitor.save({**today, "archive": [older]})
            state = dashboard.Monitor(Path(folder)).state()
            self.assertEqual([r["tracking"] for r in state["history"]], [3, 0])
            self.assertIsNone(state["history"][1]["dbBytes"])
            self.assertEqual(state["current"], today)

    def test_failed_new_connection_keeps_working_credentials_and_history(self):
        with tempfile.TemporaryDirectory() as folder:
            monitor = dashboard.Monitor(Path(folder), "old")
            with patch.object(dashboard, "read_supabase", side_effect=dashboard.DashboardNotInstalled):
                self.assertFalse(monitor.refresh("new"))
            self.assertEqual(monitor.token, "old")
            self.assertIn("db", monitor.state()["errors"])

    def test_private_rpc_and_local_only_fallback(self):
        snapshot = {"hasCleanup": False}
        with patch.object(dashboard, "database_query", return_value=False), patch.object(dashboard, "remote", return_value=[{"dashboard":snapshot}]) as remote:
            with self.assertRaises(dashboard.DashboardNotInstalled):
                dashboard.read_supabase("read")
            remote.assert_not_called()
            self.assertEqual(dashboard.read_supabase("deployment", True), snapshot)
            self.assertEqual(remote.call_args.args[2], {"query":dashboard.READ_SQL})
