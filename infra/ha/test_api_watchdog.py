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
                self.assertEqual(w.witness(receiver, EPOCH, "a").duration, expected)
                self.assertEqual(w.witness(receiver, EPOCH, "a"), w.PeerVote())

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
                witness=Mock(return_value=w.PeerVote(90)),
                standby_safe=Mock(return_value=True),
                restart_backend=Mock(),
                switchover=Mock(return_value=200),
                time=clock,
            ):
                for t in range(31, 95):
                    clock.monotonic.return_value = t
                    clock.time.return_value = 1_800_000_000 + t
                    delay = w.tick(ACTIVE, PEER, Mock(), self.state)
                    self.assertEqual(delay, 3 if t < 46 else 1)
                    self.assertEqual(w.restart_backend.call_count, int(t >= 61))
                    self.assertEqual(w.switchover.call_count, int(t >= 91))
                w.switchover.assert_called_once_with(ACTIVE, PEER)

    def test_rolling_counts_only_complete_overlapping_intervals(self):
        other = w.Incident()
        base = 1_800_000_000
        for t in range(31):
            other.observe(EPOCH, True, t)
        for t in range(31, 111):
            failed = 31 <= t <= 54 or 59 <= t <= 82 or 87 <= t <= 110
            self.state.observe(EPOCH, not failed, t)
            other.observe(EPOCH, not failed, t)
        local = self.state.failure_mask(110, base + 110)
        peer = w.PeerVote(23, base + 110, other.failure_mask(110, base + 110))
        self.assertEqual(bin(local).count("1"), 69)
        self.assertEqual(w.overlapping_seconds(local, base + 110, peer), 63)
        self.assertEqual(w.overlapping_seconds(local, base + 110, w.PeerVote(23)), 0)
        self.assertEqual(w.overlapping_seconds(0b1111, base, w.PeerVote(2, base, 0b11110000)), 0)
        # Full healthy rearm or observation gap discards rolling evidence.
        self.state.observe(EPOCH, False, 123)
        self.assertEqual(self.state.failure_mask(123, base + 123), 0)
        for t in range(124, 155):
            self.state.observe(EPOCH, True, t)
        self.assertEqual(self.state.failure_mask(154, base + 154), 0)
        other.observe((PEER, 12), False, 111)
        self.assertEqual(other.failure_mask(111, base + 111), 0)

    def test_rolling_image_pause_and_clock_step_clear_evidence(self):
        for reason in ("image", "pause", "clock"):
            state = w.Incident()
            state.bind_window("old", 0, 1000, True)
            for t in range(31):
                state.observe(EPOCH, True, t)
            for t in range(31, 56):
                state.observe(EPOCH, False, t)
            self.assertGreater(state.failure_mask(55, 1055), 0)
            state.bind_window(
                "new" if reason == "image" else "old",
                55,
                1057 if reason == "clock" else 1055,
                reason != "pause",
            )
            self.assertEqual(state.failure_mask(55, 1055), 0)
            self.assertFalse(state.armed)
            state.observe(EPOCH, False, 56)
            self.assertEqual(state.failure_mask(56, 1056), 0)

    def test_rolling_witness_protocol_fresh_and_bounded(self):
        sock = Mock()
        now = 1_800_000_100

        def read(payload):
            sock.recv.side_effect = [json.dumps(payload).encode(), BlockingIOError()]
            with patch.object(w.time, "time", return_value=now):
                return w.witness(sock, EPOCH, "digest")

        payload = dict(
            epoch=list(EPOCH),
            image="digest",
            at=now,
            duration=4,
            window_end=now,
            window=f"{w.WINDOW_MASK:023x}",
        )
        self.assertEqual(read(payload), w.PeerVote(4, now, w.WINDOW_MASK))
        self.assertEqual(read(dict(payload, at=now - 5, window_end=now - 5)).mask, 0)
        self.assertEqual(read(dict(payload, image="wrong")), w.PeerVote())
        self.assertEqual(read(dict(payload, epoch=[ACTIVE, 12])), w.PeerVote())
        self.assertEqual(read(dict(payload, window="f" * 23)).mask, 0)
        self.assertEqual(read(dict(payload, window_end=now - 1)).mask, 0)
        self.assertEqual(read(dict(payload, duration=-1)), w.PeerVote())
        self.assertEqual(read(dict(payload, window=None)).mask, 0)
        legacy = {k: v for k, v in payload.items() if not k.startswith("window")}
        self.assertEqual(read(legacy), w.PeerVote(4))
        self.assertLess(len(json.dumps(payload).encode()), 512)

    def test_rolling_restart_then_switch_and_veto(self):
        for safe in (True, False):
            with self.subTest(safe=safe), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                (root / "app").mkdir()
                (root / "app/ARMED").touch()
                active_state, peer_state = w.Incident(), w.Incident()
                for t in range(31):
                    active_state.observe(EPOCH, True, t)
                    peer_state.observe(EPOCH, True, t)
                clock = Mock()
                base = 1_800_000_000
                with patch.multiple(
                    w,
                    ROOT=root,
                    leader=Mock(return_value=EPOCH),
                    ready=Mock(),
                    image_id=Mock(return_value="digest"),
                    owner=Mock(return_value=True),
                    log=Mock(),
                    witness=Mock(),
                    standby_safe=Mock(return_value=safe),
                    restart_backend=Mock(),
                    switchover=Mock(return_value=200),
                    time=clock,
                ):
                    restarted_at = None
                    for t in range(31, 111):
                        failed = 31 <= t <= 54 or 59 <= t <= 82 or 87 <= t <= 110
                        clock.monotonic.return_value = t
                        clock.time.return_value = base + t
                        w.ready.return_value = not failed
                        peer_age = peer_state.observe(EPOCH, not failed, t)
                        mask = peer_state.failure_mask(t, base + t)
                        w.witness.return_value = w.PeerVote(peer_age, base + t, mask)
                        w.tick(ACTIVE, PEER, Mock(), active_state)
                        if w.restart_backend.called and restarted_at is None:
                            restarted_at = t
                        if w.switchover.called:
                            self.assertTrue(failed)
                            self.assertGreaterEqual(t - restarted_at, 15)
                            self.assertLess(peer_age, 30)
                    w.restart_backend.assert_called_once()
                    self.assertEqual(w.switchover.call_count, int(safe))

    def test_standby_rolling_vote_requires_prepared_matching_image(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "app").mkdir()
            (root / "app/ARMED").touch()
            (root / "guard-status.json").write_text(
                json.dumps({"state": "STANDBY", "observed_at": 1080})
            )
            peer_state = w.Incident()
            for t in range(31):
                peer_state.observe(EPOCH, True, t)
            for t in range(31, 81):
                peer_state.observe(EPOCH, t in (51, 52, 53), t)
            clock = Mock()
            clock.monotonic.return_value = 80
            clock.time.return_value = 1080
            sock = Mock()
            with patch.multiple(
                w,
                ROOT=root,
                leader=Mock(return_value=EPOCH),
                ready=Mock(return_value=False),
                image_id=Mock(return_value="digest"),
                prepared=Mock(return_value=False),
                time=clock,
            ):
                w.tick(PEER, ACTIVE, sock, peer_state)
                blocked = json.loads(sock.send.call_args.args[0])
                self.assertEqual(blocked["duration"], 0)
                self.assertEqual(int(blocked["window"], 16), 0)
                w.prepared.assert_called_once_with("digest")
                w.prepared.return_value = True
                w.tick(PEER, ACTIVE, sock, peer_state)
                allowed = json.loads(sock.send.call_args.args[0])
                self.assertGreater(allowed["duration"], 0)
                self.assertGreater(bin(int(allowed["window"], 16)).count("1"), 30)
                self.assertLess(len(sock.send.call_args.args[0]), 512)

    def test_rolling_cannot_switch_now_healthy_or_without_recovery(self):
        self.assertEqual(self.state.action(0, 10, True, 70), "wait")
        self.assertEqual(self.state.action(10, -1, True, 70), "wait")
        self.assertEqual(self.state.action(10, 10, False, 70), "restart")
        self.assertEqual(self.state.action(10, 10, False, 70), "wait")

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
