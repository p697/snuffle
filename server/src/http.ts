// JSON responses and the errors every endpoint shares. Codes and statuses are the ones in PROTOCOL.md.

export type ErrorCode =
  | "invalid"
  | "trial_over"
  | "quota"
  | "pro"
  | "attest"
  | "account"
  | "not_found"
  | "method"
  | "state"
  | "model_changed"
  | "upgrade"
  | "busy"
  | "region"
  | "model"
  | "unavailable";

const STATUS: Record<ErrorCode, number> = {
  invalid: 400,
  trial_over: 402,
  quota: 402,
  pro: 402,
  attest: 403,
  account: 403,
  not_found: 404,
  method: 405,
  state: 409,
  model_changed: 409,
  upgrade: 426,
  busy: 429,
  region: 451,
  model: 502,
  unavailable: 503,
};

/** An error answered as JSON `{ code, message }` before any event stream starts. */
export class ApiError extends Error {
  constructor(readonly code: ErrorCode, message: string) {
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

export function fail(code: ErrorCode, message: string): Response {
  return json(STATUS[code], { code, message });
}
