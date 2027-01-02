"""Two WireGuard witnesses, one guarded writer. Patroni alone transfers ownership."""

from __future__ import annotations

import base64
import json
import math
import socket
import subprocess
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime
from http.client import HTTPConnection, HTTPException
from pathlib import Path
from typing import Any

ROOT = Path("/opt/prettylisavpn-ha")
HOSTS = {"ha-primary": "10.77.29.1", "ha-replica": "10.77.29.2"}
PORT = 18096
BACKEND = "prettylisavpn-ha-app-backend-1"
WINDOW = 90
WINDOW_MASK = (1 << WINDOW) - 1


@dataclass(frozen=True)
class PeerVote:
    duration: float = -1.0
    end: int = 0
    mask: int = 0


def overlapping_seconds(local: int, end: int, peer: PeerVote) -> int:
    """Count mutually observed complete seconds, never independent totals."""
    shift = end - peer.end
    if not 0 <= shift < WINDOW:
        return 0
    # Erode interval edges for a conservative one-second clock/bucket allowance.
    aligned = (peer.mask & (peer.mask << 1) & (peer.mask >> 1)) << shift
    return bin(local & aligned & WINDOW_MASK).count("1")


def log(event: str, **fields: object) -> None:
    print(json.dumps(dict(event=event, **fields)), flush=True)


def fetch(host: str, path: str, port: int = 8008) -> dict[str, Any]:
    conn = HTTPConnection(host, port, timeout=2.5)
    try:
        conn.request("GET", path)
        response = conn.getresponse()
        if response.status != 200:
            raise ValueError("not ready")
        # Peer snapshots contain seven days of counters. Match the monitor limit.
        limit = 1048576 if path == "/snapshot" else 65536
        raw = response.read(limit + 1)
        if len(raw) > limit:
            raise ValueError("response too large")
        value = json.loads(raw)
        if not isinstance(value, dict):
            raise ValueError("invalid response")
        return value
    finally:
        conn.close()


def ready(host: str) -> bool:
    try:
        data = fetch(host, "/ready", 18092)
        deps = data["dependencies"]
        return data["status"] == "ready" and deps["postgresql"] is True and deps["valkey"] is True
    except (OSError, HTTPException, ValueError, KeyError, TypeError):
        return False


@dataclass
class Incident:
    epoch: tuple[str, int] | None = None
    good: float | None = None
    armed: bool = False
    last: float | None = None
    since: float | None = None
    restarted: bool = False
    switched: bool = False
    heard: float | None = None
    failures: list[tuple[float, float]] = field(default_factory=list)
    rolling_restart_at: float | None = None
    image: str | None = None
    clock_offset: float | None = None

    def bind_window(self, image: str, now: float, wall: float, enabled: bool) -> bool:
        offset = wall - now
        reset = (
            not enabled
            or (self.image is not None and image != self.image)
            or (self.clock_offset is not None and abs(offset - self.clock_offset) > 1)
        )
        if reset:
            self.clear_evidence()
            self.armed = self.restarted = self.switched = False
            self.rolling_restart_at = None
        self.image, self.clock_offset = image, offset
        return reset

    def clear_evidence(self) -> None:
        self.since = self.good = self.last = None
        self.failures.clear()

    def failure_mask(self, now: float, wall: float) -> int:
        """One bit per complete second backed by consecutive failing probes."""
        end = math.floor(wall)
        mask = 0
        for start, stop in self.failures:
            lo = max(end - WINDOW, math.ceil(wall + start - now))
            hi = min(end, math.floor(wall + stop - now))
            if hi > lo:
                mask |= ((1 << (hi - lo)) - 1) << (end - hi)
        return mask & WINDOW_MASK

    def observe(self, epoch: tuple[str, int], ok: bool, now: float) -> float:
        if epoch != self.epoch:
            self.epoch = epoch
            self.heard = None
            self.clear_evidence()
            self.rolling_restart_at = None
            self.armed = self.restarted = self.switched = False
        if self.last is not None and not 0 <= now - self.last <= 12:
            self.clear_evidence()
        if not ok and self.since is not None and self.last is not None:
            if self.failures and self.failures[-1][1] == self.last:
                self.failures[-1] = (self.failures[-1][0], now)
            else:
                self.failures.append((self.last, now))
        self.failures = [(max(a, now - WINDOW), b) for a, b in self.failures if b > now - WINDOW]
        self.last = now
        if ok:
            self.since = None
            if self.good is None:
                self.good = now
            if now - self.good >= 30:
                self.armed = True
                self.restarted = self.switched = False
                self.rolling_restart_at = None
                self.failures.clear()
            return 0
        self.good = None
        if self.since is None:
            self.since = now
        return now - self.since

    def action(self, local: float, remote: float, safe: bool, rolling: int = 0) -> str:
        duration = max(min(local, remote), rolling if min(local, remote) > 0 else 0)
        if not self.armed or self.switched or duration < 30:
            return "wait"
        if not self.restarted:
            self.restarted = True
            return "restart"
        if duration >= 60 and safe:
            self.switched = True
            return "switchover"
        return "wait"


def leader(node: str) -> tuple[str, int]:
    members = fetch(HOSTS[node], "/cluster")["members"]
    if {m["name"]: m["host"] for m in members} != HOSTS:
        raise ValueError("unexpected cluster")
    (primary,) = [m for m in members if m["role"] == "leader" and m["state"] == "running"]
    return primary["name"], int(primary["timeline"])


def standby_safe(node: str, peer: str, timeline: int) -> bool:
    host = HOSTS[node]
    cluster = fetch(host, "/cluster")
    (replica,) = [m for m in cluster["members"] if m["name"] == peer]
    snapshot = fetch(HOSTS[peer], "/snapshot", 18091)["node"]
    pg = fetch(HOSTS[peer], "/synchronous")
    policy = fetch(host, "/config")
    now = time.time()
    return bool(
        not policy.get("pause")
        and policy.get("synchronous_mode")
        and policy.get("maximum_lag_on_failover") == 0
        and not cluster.get("scheduled_switchover")
        and replica["role"] == "sync_standby"
        and replica["state"] == "streaming"
        and not replica.get("tags", {}).get("nofailover")
        and replica["lag"] == 0
        and replica["timeline"] == timeline
        and pg["role"] == "replica"
        and pg["timeline"] == timeline
        and pg["sync_standby"] is True
        and not pg.get("watchdog_failed")
        and not pg["xlog"]["paused"]
        and 0 <= now - pg["dcs_last_seen"] <= 6
        and snapshot["state"] == "STANDBY"
        and snapshot["replica_healthy"] is True
        and 0 <= now - datetime.fromisoformat(snapshot["observed_at"]).timestamp() <= 20
    )


def owner(node: str, timeline: int) -> bool:
    pg = fetch(HOSTS[node], "/primary")
    guard = json.loads((ROOT / "guard-status.json").read_text())
    return bool(
        pg["state"] == "running"
        and pg["role"] == "primary"
        and pg["timeline"] == timeline
        and not pg.get("watchdog_failed")
        and 0 <= time.time() - pg["dcs_last_seen"] <= 6
        and guard["state"] in ("ACTIVE", "DATA_PRIMARY")
        and 0 <= time.time() - guard["observed_at"] <= 5
        and (ROOT / "app/ARMED").is_file()
        and not (ROOT / "api-watchdog.pause").exists()
    )


def switchover(node: str, peer: str) -> int:
    import yaml  # type: ignore[import-untyped]

    config = yaml.safe_load((ROOT / "data/patroni.yml").read_text())
    if config["name"] != node or config["scope"] != "prettylisavpn-ha":
        raise ValueError("wrong cluster")
    auth = config["restapi"]["authentication"]
    token = base64.b64encode((auth["username"] + ":" + auth["password"]).encode()).decode()
    conn = HTTPConnection(HOSTS[node], 8008, timeout=25)
    try:
        conn.request(
            "POST",
            "/switchover",
            json.dumps(dict(leader=node, candidate=peer)),
            {"Authorization": "Basic " + token, "Content-Type": "application/json"},
        )
        return conn.getresponse().status
    finally:
        conn.close()


def image_id() -> str:
    services = json.loads((ROOT / "app/compose.yaml").read_text())["services"]
    image = services["backend"]["image"]
    if not image.startswith("sha256:") or any(v["image"] != image for v in services.values()):
        raise ValueError("unverified image")
    return str(image)


def prepared(image: str) -> bool:
    names = [
        "prettylisavpn-ha-app-" + service + "-1"
        for service in ("backend", "fleet-worker", "product-analytics")
    ]
    result = subprocess.run(
        ["docker", "inspect", "--format", "{{.Image}} {{.State.Running}}", *names],
        check=True,
        capture_output=True,
        text=True,
        timeout=3,
    )
    return result.stdout.splitlines() == [image + " false"] * len(names)


def restart_backend() -> None:
    subprocess.run(
        ["docker", "restart", "--time", "5", BACKEND], check=True, timeout=15, capture_output=True
    )


def witness(sock: socket.socket, epoch: tuple[str, int], image: str) -> PeerVote:
    value = PeerVote()
    for _ in range(32):
        try:
            data = sock.recv(512)
        except BlockingIOError:
            break
        value = PeerVote()
        try:
            vote = json.loads(data)
            age = time.time() - vote["at"]
            duration = float(vote["duration"])
            if (
                vote["epoch"] == list(epoch)
                and vote["image"] == image
                and -1 <= age <= 9
                and math.isfinite(duration)
                and duration >= 0
            ):
                # Legacy workers can vote on continuous failure only.
                end = vote.get("window_end", 0)
                encoded = vote.get("window", "")
                mask = 0
                if (
                    -1 <= age <= 4
                    and type(end) is int
                    and end == math.floor(vote["at"])
                    and isinstance(encoded, str)
                    and len(encoded) == 23
                    and all(c in "0123456789abcdef" for c in encoded)
                ):
                    candidate = int(encoded, 16)
                    if candidate <= WINDOW_MASK:
                        mask = candidate
                value = PeerVote(duration, end if type(end) is int else 0, mask)
        except (ValueError, TypeError, KeyError, OverflowError):
            continue
    return value


def tick(node: str, peer: str, sock: socket.socket, state: Incident) -> float:
    epoch = leader(node)
    active, timeline = epoch
    ok = ready(HOSTS[active])
    age = state.observe(epoch, ok, time.monotonic())
    image = image_id()
    enabled = (ROOT / "app/ARMED").is_file() and not (ROOT / "api-watchdog.pause").exists()
    if state.bind_window(image, time.monotonic(), time.time(), enabled):
        age = 0
    if node != active:
        guard = json.loads((ROOT / "guard-status.json").read_text())
        now, wall = time.monotonic(), time.time()
        mask = state.failure_mask(now, wall)
        eligible = (
            enabled
            and state.armed
            and guard["state"] == "STANDBY"
            and (max(age, bin(mask).count("1")) < 25 or prepared(image))
            and 0 <= time.time() - guard["observed_at"] <= 5
        )
        sock.send(
            json.dumps(
                dict(
                    epoch=epoch,
                    image=image,
                    at=wall,
                    duration=age if eligible else 0,
                    window_end=math.floor(wall),
                    window=f"{mask if eligible else 0:023x}",
                )
            ).encode()
        )
    else:
        vote = witness(sock, epoch, image)
        remote = vote.duration
        if remote >= 0:
            state.heard = time.monotonic()
        now, wall = time.monotonic(), time.time()
        rolling = (
            overlapping_seconds(state.failure_mask(now, wall), math.floor(wall), vote)
            if min(age, remote) > 0
            else 0
        )
        duration = max(min(age, remote), rolling)
        if remote > 0 and age == 0:
            log("peer_only_failure", peer_seconds=int(remote))
        if enabled and duration >= 30 and state.armed and not state.switched:
            started = time.monotonic()
            # A rolling-triggered restart must have time to recover before transfer.
            rolling_recovery = (
                state.rolling_restart_at is not None and started - state.rolling_restart_at >= 15
            )
            transfer_due = min(age, remote) >= 60 or (rolling >= 60 and rolling_recovery)
            safe = transfer_due and state.restarted and standby_safe(node, peer, timeline)
            if not owner(node, timeline):
                return 1
            if ready(HOSTS[node]):
                state.observe(epoch, True, time.monotonic())
                return 3
            if owner(node, timeline) and time.monotonic() - started < 6:
                action = state.action(age, remote, safe, rolling)
                if action == "restart":
                    log("restart_backend", seconds=int(duration), rolling_seconds=rolling)
                    restart_backend()
                    state.rolling_restart_at = time.monotonic()
                elif action == "switchover":
                    log(
                        "request_switchover",
                        seconds=int(duration),
                        rolling_seconds=rolling,
                        candidate=peer,
                    )
                    log("patroni_response", status=switchover(node, peer))
                elif duration >= 60 and not safe:
                    log(
                        "standby_not_ready" if transfer_due else "rolling_recovery_holdoff",
                        rolling_seconds=rolling,
                    )
        if age >= 15 or rolling >= 15:
            log(
                "api_unavailable",
                seconds=int(age),
                peer_seconds=int(remote),
                rolling_seconds=rolling,
                armed=state.armed,
            )
    return 1 if age >= 15 else 3


def main(node: str) -> None:
    (peer,) = [k for k in HOSTS if k != node]
    if node not in HOSTS or not (ROOT / "PRODUCTION_DATA").is_file():
        raise ValueError("production only")
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BINDTODEVICE, b"wg-ha")
        sock.bind((HOSTS[node], PORT))
        sock.connect((HOSTS[peer], PORT))
        sock.setblocking(False)
        state = Incident()
        last = None
        while True:
            try:
                delay = tick(node, peer, sock, state)
                heard = state.heard is not None and time.monotonic() - state.heard <= 12
                status = (state.epoch, state.armed, state.since is None, heard)
                if last != status:
                    log(
                        "observation",
                        epoch=state.epoch,
                        armed=state.armed,
                        healthy=state.since is None,
                        peer_reporting=heard if state.epoch and state.epoch[0] == node else None,
                    )
                    last = status
            except Exception as exc:
                state.clear_evidence()
                log("watchdog_error", kind=type(exc).__name__)
                delay = 3
            time.sleep(delay)


if __name__ == "__main__":
    main(sys.argv[1])
