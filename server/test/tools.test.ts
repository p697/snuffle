// The tool and answer schemas must stay valid for OpenAI strict mode: every property required, nothing extra,
// optional arguments nullable (the phone gets them absent).
import { describe, expect, it } from "vitest";
import { ANSWER_FORMAT, TOOLS } from "../src/ask/tools.ts";

function checkStrict(schema: any, path: string) {
  const types = [schema.type].flat();
  if (schema.enum && types.includes("null")) expect(schema.enum, path).toContain(null);
  if (types.includes("object")) {
    expect(schema.additionalProperties, path).toBe(false);
    expect([...schema.required].sort(), path).toEqual(Object.keys(schema.properties).sort());
    for (const [key, value] of Object.entries(schema.properties)) checkStrict(value, `${path}.${key}`);
  }
  if (types.includes("array")) checkStrict(schema.items, `${path}[]`);
}

describe("schemas", () => {
  it("are strict", () => {
    for (const tool of TOOLS) {
      expect(tool.strict).toBe(true);
      checkStrict(tool.parameters, tool.name);
    }
    checkStrict(ANSWER_FORMAT.schema, "answer");
  });

  it("follow PROTOCOL.md: project may be null, the metric tools keep one platform", () => {
    const properties = (name: string) => (TOOLS.find((tool) => tool.name === name)!.parameters.properties as any);
    for (const tool of TOOLS) expect(properties(tool.name).project.type).toEqual(["string", "null"]);
    for (const name of ["metric_daily", "metric_window"]) expect(properties(name).platform.type).toEqual(["string", "null"]);
    expect(properties("metric_window").window.enum).toContain(null);
  });
});
