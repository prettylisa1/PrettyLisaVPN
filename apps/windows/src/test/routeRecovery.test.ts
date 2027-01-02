import { afterEach, expect, it, vi } from "vitest";
import { createVpnConnectionManager } from "../vpn/connection";
import type { ConnectionAdapter } from "../vpn/protocol";

afterEach(() => {
  vi.unstubAllGlobals();
  vi.useRealTimers();
});
const country = { mode: "COUNTRY", country_code: "DE" } as const;

async function setup() {
  vi.useFakeTimers();
  const expires = Date.now() + 3600000;
  const adapter: ConnectionAdapter = {
    id: "wireguard_relay",
    name: "WireGuard+",
    connect: vi.fn(async () => ({
      connected: true as const,
      internetVerified: true as const,
      details: {
        protocol: "wireguard",
        transport: "udp",
        server: "test",
        encryption: "test",
        obfuscation: "none",
      },
      session: {
        sessionId: "test",
        countryCode: "DE",
        remainingSeconds: null,
        expiresAt: new Date(expires).toISOString(),
      },
    })),
    disconnect: vi.fn(async () => {}),
  };
  const manager = createVpnConnectionManager([adapter]);
  manager.setOwner?.("test");
  await vi.advanceTimersByTimeAsync(0);
  await manager.connect("", country);
  expect(manager.current().phase).toBe("CONNECTED");
  return { manager, adapter };
}

it("resumes the same country only after cleanup and network restoration", async () => {
  const { manager, adapter } = await setup();
  const net = { onLine: false };
  vi.stubGlobal("navigator", net);
  const recovering = manager.connectionLost!("VPN_NETWORK_ERROR");
  await vi.advanceTimersByTimeAsync(9000);
  expect(adapter.disconnect).toHaveBeenCalledOnce();
  expect(adapter.connect).toHaveBeenCalledOnce();
  net.onLine = true;
  await vi.advanceTimersByTimeAsync(3000);
  await recovering;
  expect(adapter.connect).toHaveBeenLastCalledWith(
    country,
    expect.any(AbortSignal),
  );
  expect(adapter.connect).toHaveBeenCalledTimes(2);
  expect(manager.current().phase).toBe("CONNECTED");
});

it.each(["disconnect", "logout", "dispose"])(
  "cancels recovery on %s",
  async (action) => {
    const { manager, adapter } = await setup();
    const recovering = manager.connectionLost!("VPN_TUNNEL_DOWN");
    await vi.advanceTimersByTimeAsync(100);
    if (action === "disconnect") await manager.disconnect("");
    if (action === "logout") manager.setOwner?.(null);
    if (action === "dispose") manager.dispose();
    await vi.advanceTimersByTimeAsync(6000);
    await recovering;
    expect(adapter.connect).toHaveBeenCalledOnce();
    expect(manager.current().phase).not.toBe("CONNECTED");
  },
);
it.each([
  "DEVICE_REVOKED",
  "VPN_ACCESS_ENDED",
  "FREE_QUOTA_EXHAUSTED",
  "VPN_EGRESS_MISMATCH",
])("stops on %s", async (reason) => {
  const { manager, adapter } = await setup();
  await manager.connectionLost!(reason);
  expect(adapter.connect).toHaveBeenCalledOnce();
  expect(manager.current().phase).toBe("FAILED");
});
it("fences an ambiguous cleanup", async () => {
  const { manager, adapter } = await setup();
  vi.mocked(adapter.disconnect).mockRejectedValueOnce(
    Error("VPN_CLEANUP_PENDING"),
  );
  await manager.connectionLost!("VPN_NETWORK_ERROR");
  expect(manager.current()).toMatchObject({
    phase: "FAILED",
    failure_code: "CLEANUP_FAILED",
  });
  expect(adapter.connect).toHaveBeenCalledOnce();
});
it("limits repeated recoveries", async () => {
  const { manager, adapter } = await setup();
  for (let i = 0; i < 4; i++) {
    const recovering = manager.connectionLost!("VPN_TUNNEL_DOWN");
    await vi.advanceTimersByTimeAsync(3100);
    await recovering;
  }
  expect(adapter.connect).toHaveBeenCalledTimes(4);
  expect(manager.current().phase).toBe("FAILED");
});

it("retries a lost revoke response before another admission", async () => {
  const { manager, adapter } = await setup();
  vi.mocked(adapter.disconnect).mockRejectedValueOnce(
    Error("VPN_NETWORK_ERROR"),
  );
  const done = manager.connectionLost!("VPN_NETWORK_ERROR");
  await vi.advanceTimersByTimeAsync(4999);
  expect(adapter.connect).toHaveBeenCalledOnce();
  await vi.advanceTimersByTimeAsync(3002);
  await done;
  expect(adapter.disconnect).toHaveBeenCalledTimes(2);
  expect(adapter.connect).toHaveBeenCalledTimes(2);
  expect(manager.current().phase).toBe("CONNECTED");
});

it("does not start after the last known access deadline", async () => {
  const { manager, adapter } = await setup();
  adapter.leaseExpiry = () => new Date(Date.now() + 1500).toISOString();
  const done = manager.connectionLost!("VPN_NETWORK_ERROR");
  await vi.advanceTimersByTimeAsync(3000);
  await done;
  expect(adapter.connect).toHaveBeenCalledOnce();
  expect(manager.current()).toMatchObject({
    phase: "FAILED",
    failure_code: "VPN_ACCESS_ENDED",
  });
});
