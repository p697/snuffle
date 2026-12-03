// JSON responses and the errors every endpoint shares. Codes and statuses are the ones in PROTOCOL.md.

export type ErrorCode =
  | "invalid"
  | "quota"
  | "plan"
  | "attest"
  | "account"
  | "blocked"
  | "not_found"
  | "method"
  | "state"
  | "model_changed"
  | "upgrade"
  | "busy"
  | "region"
  | "model"
  | "paused"
  | "unavailable";

const STATUS: Record<ErrorCode, number> = {
  invalid: 400,
  quota: 402,
  plan: 402,
  attest: 403,
  account: 403,
  blocked: 403,
  not_found: 404,
  method: 405,
  state: 409,
  model_changed: 409,
  upgrade: 426,
  busy: 429,
  region: 451,
  model: 502,
  paused: 503,
  unavailable: 503,
};

/** An error answered as JSON `{ code, message, ...extra }` before any event stream starts. */
export class ApiError extends Error {
  constructor(readonly code: ErrorCode, message: string, readonly extra: Record<string, unknown> = {}) {
    super(message);
  }

  get status(): number {
    return STATUS[this.code];
  }
}

export function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

export function fail(code: ErrorCode, message: string, extra: Record<string, unknown> = {}): Response {
  return json(STATUS[code], { ...extra, code, message });
}
