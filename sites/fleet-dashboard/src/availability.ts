export const availabilityStates = ["HEALTHY", "RETRY", "DEGRADED", "FAILED", "UNKNOWN", "PENDING", "NOT_REGISTERED"] as const;
export type AvailabilityStatus = typeof availabilityStates[number];
export type AvailabilityHour = { at: string; status: AvailabilityStatus; modes: string[]; checks: number; measurements?: { status: string; first_pass?: boolean; clean?: boolean }[] };
export type CombinedHour = AvailabilityHour & { counts: Record<AvailabilityStatus, number> };

export const availabilityNames: Record<AvailabilityStatus, string> = {
  HEALTHY: "Доступен", RETRY: "После повтора", DEGRADED: "С ограничениями", FAILED: "Сбой",
  UNKNOWN: "Нет подтверждения", PENDING: "Ожидается проверка", NOT_REGISTERED: "Узел ещё не добавлен",
};
const colors: Record<AvailabilityStatus, string> = {
  HEALTHY: "#51d6ca", RETRY: "#ed9b26", DEGRADED: "#d7ad0d", FAILED: "#c82b28",
  UNKNOWN: "#b7aec9", PENDING: "#e5def0", NOT_REGISTERED: "#eeeef2",
};

function emptyCounts() {
  return Object.fromEntries(availabilityStates.map(status => [status, 0])) as Record<AvailabilityStatus, number>;
}

function samples(hour: AvailabilityHour) {
  const values = hour.measurements;
  if (!values?.length || values.length !== hour.checks) return undefined;
  const counts = emptyCounts();
  for (const { status } of values) {
    const state = availabilityStates.find(value => value === status) ?? "UNKNOWN";
    counts[state]++;
  }
  return counts;
}

export function successText(values: { status: string }[]) {
  if (!values.length) return "Нет проверок";
  const passed = values.filter(item => item.status === "HEALTHY").length;
  const percent = (100 * passed / values.length).toLocaleString("ru-RU", { maximumFractionDigits: 1 });
  return `Успешно: ${passed} из ${values.length} (${percent}%)`;
}

export function stabilityHistory(history: AvailabilityHour[]): AvailabilityHour[] {
  return history.map(hour => {
    if (hour.status !== "HEALTHY") return hour;
    const pass = hour.measurements?.[0]?.first_pass;
    const status = pass === true ? "HEALTHY" : pass === false ? "RETRY" : "UNKNOWN";
    return { ...hour, status, measurements: hour.measurements?.map(m => ({ ...m, status })) };
  });
}

export function stabilityTotals(nodes: { history: AvailabilityHour[] }[], now: string) {
  const end = Math.floor(Date.parse(now) / 3600000) * 3600000;
  const hours = nodes.flatMap(n => n.history).filter(h =>
    Date.parse(h.at) < end && h.status !== "NOT_REGISTERED" && h.status !== "PENDING");
  const ready = hours.filter(h => h.status === "HEALTHY");
  return {
    total: hours.length, available: ready.length,
    immediate: ready.filter(h => h.measurements?.[0]?.first_pass).length,
    clean: ready.filter(h => h.measurements?.[0]?.clean).length,
    unknown: hours.filter(h => h.status === "UNKNOWN").length,
  };
}

export function checkTotals(nodes: { history?: AvailabilityHour[]; known_hours: number; successful_hours: number }[]) {
  const hours = nodes.flatMap(node => node.history ?? []);
  if (hours.length && hours.every(hour => (hour.measurements?.length ?? 0) === hour.checks)) {
    const values = hours.flatMap(hour => hour.measurements ?? []);
    return { passed: values.filter(value => value.status === "HEALTHY").length, total: values.length };
  }
  return {
    passed: nodes.reduce((sum, node) => sum + node.successful_hours, 0),
    total: nodes.reduce((sum, node) => sum + node.known_hours, 0),
  };
}

export function combineAvailability(nodes: { history: AvailabilityHour[] }[]): CombinedHour[] {
  // Match actual UTC hours, not array positions; a gap is unknown, never another hour's result.
  const histories = nodes.map(node => new Map(node.history.map(hour => [Date.parse(hour.at), hour])));
  const times = [...new Set(histories.flatMap(history => [...history.keys()]))].filter(Number.isFinite).sort((a, b) => a - b);
  return times.map(time => {
    const values = histories.map(history => history.get(time));
    const counts = emptyCounts();
    for (const hour of values) {
      const measured = hour && samples(hour);
      if (!hour || !measured) counts[hour?.status ?? "UNKNOWN"]++;
      else for (const state of availabilityStates) counts[state] += measured[state] / hour.checks;
    }
    const status = (["FAILED", "RETRY", "DEGRADED", "UNKNOWN", "PENDING", "HEALTHY"] as const).find(value => counts[value] > 0) ?? "NOT_REGISTERED";
    return {
      at: new Date(time).toISOString(), status, counts,
      measurements: values.flatMap(hour => hour?.measurements ?? []),
      checks: values.reduce((sum, hour) => sum + (hour?.checks ?? 0), 0),
      modes: [...new Set(values.flatMap(hour => hour?.modes ?? []))],
    };
  });
}

export function availabilityFill(hour: AvailabilityHour | CombinedHour): string | undefined {
  const counts = "counts" in hour ? hour.counts : samples(hour);
  if (!counts) return undefined;
  // Servers which did not yet exist cannot dilute a real outage or inflate availability.
  const states = availabilityStates.filter(status => status !== "NOT_REGISTERED" && counts[status] > 0);
  const total = states.reduce((sum, status) => sum + counts[status], 0);
  if (!total) return colors.NOT_REGISTERED;
  if (states.length === 1) return colors[states[0]];
  let position = 0;
  const stops = states.map(status => {
    const start = position;
    position += 100 * counts[status] / total;
    return `${colors[status]} ${start.toFixed(3)}% ${position.toFixed(3)}%`;
  });
  return `linear-gradient(to top, ${stops.join(", ")})`;
}

export function availabilityDescription(hour: AvailabilityHour | CombinedHour): string {
  if (!("counts" in hour) && hour.status === "RETRY") return availabilityNames.RETRY;
  if (hour.measurements?.length && hour.measurements.length === hour.checks) {
    const text = hour.measurements.some(m => m.status === "RETRY") ? "Без повторов · " + successText(hour.measurements) : successText(hour.measurements);
    if (!("counts" in hour)) return text;
    const total = availabilityStates.reduce((sum, state) => sum + hour.counts[state], 0) - hour.counts.NOT_REGISTERED;
    if (total <= 1) return text;
    const shares = availabilityStates.filter(state => state !== "NOT_REGISTERED" && hour.counts[state] > 0)
      .map(state => `${availabilityNames[state]}: ${(100 * hour.counts[state] / total).toLocaleString("ru-RU", { maximumFractionDigits: 1 })}%`);
    return [text, "По серверам", ...shares].join(" · ");
  }
  if (!("counts" in hour)) return availabilityNames[hour.status];
  const registered = availabilityStates.filter(status => status !== "NOT_REGISTERED").reduce((sum, status) => sum + hour.counts[status], 0);
  return availabilityStates.filter(status => hour.counts[status] > 0).map(status => {
    const count = hour.counts[status];
    return status === "NOT_REGISTERED" ? `${availabilityNames[status]}: ${count}` : `${availabilityNames[status]}: ${count} из ${registered}`;
  }).join(" · ");
}
