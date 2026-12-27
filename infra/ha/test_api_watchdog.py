import json
import socket
import tempfile
import time
import unittest
from datetime import UTC, datetime
from pathlib import Path
from unittest.mock import Mock, patch

import api_watchdog as w

ACTIVE = "ha-replica"
PEER = "ha-primary"
EPOCH = (ACTIVE, 11)


class WatchdogTests(unittest.TestCase):
    def setUp(self):
        self.state = w.Incident()
        for t in range(0, 31, 3):
            self.state.observe(EPOCH, True, t)

    def test_unilateral_or_missing_observations_do_not_act(self):
        for peer in (0, 15, 29):
            self.assertEqual(self.state.action(120, peer, True), "wait")
            self.assertEqual(self.state.action(peer, 120, True), "wait")
        self.assertEqual(self.state.action(30, 30, False), "restart")
        self.assertEqual(self.state.action(59, 60, True), "wait")
        self.assertEqual(self.state.action(60, 60, False), "wait")
        self.assertEqual(self.state.action(60, 60, True), "switchover")
        self.assertEqual(self.state.action(90, 90, True), "wait")

    def test_gap_recovery_and_new_timeline(self):
        for t in range(31, 62):
            self.state.observe(EPOCH, False, t)
        self.assertEqual(self.state.observe(EPOCH, False, 80), 0)
        self.state.observe(EPOCH, True, 81)
        self.assertEqual(self.state.observe(EPOCH, False, 82), 0)
        self.state.observe((PEER, 12), False, 83)
        self.assertFalse(self.state.armed)
        self.assertEqual(self.state.action(80, 80, True), "wait")

    def test_private_datagram_requires_fresh_epoch_and_image(self):
        with (
            socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sender,
            socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as receiver,
        ):
            receiver.bind(("127.0.0.1", 0))
            receiver.setblocking(False)
            for epoch, ts, image, expected in [
                (EPOCH, 0, "a", -1),
                ((ACTIVE, 10), time.time(), "a", -1),
                (EPOCH, time.time(), "b", -1),
                (EPOCH, time.time(), "a", 60),
            ]:
                sender.sendto(
                    json.dumps(dict(epoch=epoch, image=image, at=ts, duration=60)).encode(),
                    receiver.getsockname(),
                )
                self.assertEqual(w.witness(receiver, EPOCH, "a"), expected)
                self.assertEqual(w.witness(receiver, EPOCH, "a"), -1)

    def test_integration_restart_then_transfer_only_if_still_unavailable(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "app").mkdir()
            (root / "app/ARMED").touch()
            clock = Mock()
            failures = Mock(return_value=False)
            with patch.multiple(
                w,
                ROOT=root,
                leader=Mock(return_value=EPOCH),
                ready=failures,
                image_id=Mock(return_value="digest"),
                owner=Mock(return_value=True),
                log=Mock(),
                witness=Mock(return_value=90),
                standby_safe=Mock(return_value=True),
                restart_backend=Mock(),
                switchover=Mock(return_value=200),
                time=clock,
            ):
                for t in range(31, 95):
                    clock.monotonic.return_value = t
                    delay = w.tick(ACTIVE, PEER, Mock(), self.state)
                    self.assertEqual(delay, 3 if t < 46 else 1)
                    self.assertEqual(w.restart_backend.call_count, int(t >= 61))
                    self.assertEqual(w.switchover.call_count, int(t >= 91))
                w.switchover.assert_called_once_with(ACTIVE, PEER)

    def test_standby_must_be_current_healthy_and_synchronous(self):
        member = dict(name=PEER, role="sync_standby", state="streaming", lag=0, timeline=11)
        status = dict(
            role="replica",
            timeline=11,
            sync_standby=True,
            xlog={"paused": False},
            dcs_last_seen=time.time(),
        )
        node = dict(
            state="STANDBY", replica_healthy=True, observed_at=datetime.now(UTC).isoformat()
        )
        config = dict(synchronous_mode=True, maximum_lag_on_failover=0)
        replies = {
            "/cluster": {"members": [member]},
            "/synchronous": status,
            "/snapshot": {"node": node},
            "/config": config,
        }
        with patch.object(w, "fetch", side_effect=lambda host, path, *args: replies[path]):
            self.assertTrue(w.standby_safe(ACTIVE, PEER, 11))
            for obj, patches in [
                (member, dict(lag=1, timeline=10, tags={"nofailover": True})),
                (status, dict(sync_standby=False, dcs_last_seen=0)),
                (node, dict(replica_healthy=False, observed_at="2000-01-01T00:00:00+00:00")),
                (config, dict(pause=True)),
            ]:
                for key, value in patches.items():
                    with patch.dict(obj, {key: value}):
                        self.assertFalse(w.standby_safe(ACTIVE, PEER, 11))

    def test_full_peer_snapshot_and_bounded_responses(self):
        with patch.object(w, "HTTPConnection") as connection:
            response = connection.return_value.getresponse.return_value
            response.status = 200
            response.read.return_value = json.dumps({"node": {"hours": "x" * 100000}}).encode()
            self.assertIn("node", w.fetch("peer", "/snapshot", 18091))
            with self.assertRaises(ValueError):
                w.fetch("peer", "/ready")
            response.read.return_value = b" " * 1048577
            with self.assertRaisesRegex(ValueError, "too large"):
                w.fetch("peer", "/snapshot", 18091)

    def test_dependencies(self):
        with patch.object(
            w,
            "fetch",
            return_value=dict(status="ready", dependencies=dict(postgresql=True, valkey=False)),
        ):
            self.assertFalse(w.ready("localhost"))
        with patch.object(w, "fetch", side_effect=TimeoutError()):
            self.assertFalse(w.ready("localhost"))
