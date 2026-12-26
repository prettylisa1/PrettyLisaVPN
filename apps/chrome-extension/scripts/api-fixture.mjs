// Intercept all control-plane origins before a production build can probe or retry.
export function apiFixture(backend) {
  const origins =
    backend === "https://api.prettylisavpn.com"
      ? [
          backend,
          "https://api-a.prettylisavpn.com",
          "https://api-b.prettylisavpn.com",
        ]
      : [backend];
  const matches = (url) => origins.includes(url.origin);
  return {
    matches,
    route(context, handler) {
      return context.route(matches, (route) => {
        if (new URL(route.request().url()).pathname === "/ready")
          return route.fulfill({
            json: {
              status: "ready",
              dependencies: { postgresql: true, valkey: true },
            },
          });
        return handler(route);
      });
    },
  };
}
