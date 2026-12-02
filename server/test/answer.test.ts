// The answer text streamed out of the model's JSON, the finished answer's checks, and the sealed state.
import { describe, expect, it } from "vitest";
import { AnswerText } from "../src/ask/answer-text.ts";
import { parseAnswer } from "../src/ask/answer.ts";
import { openState, sealState, type AskState } from "../src/ask/state.ts";
import { deriveKeys } from "../src/keys.ts";

function streamed(json: string, piece: number) {
  const decoder = new AnswerText();
  let text = "";
  for (let index = 0; index < json.length; index += piece) text += decoder.push(json.slice(index, index + piece));
  return text;
}

describe("answer text", () => {
  const answer = 'Android 跌了 "38%"\\ 反斜杠\n\t- 第二行 😀 é </script>';
  const json = JSON.stringify({ answer, cards: [{ label: "x" }], followUps: [] });
  // JSON.stringify writes characters raw; models also escape them as \uXXXX, emoji as surrogate pairs.
  const escaped = json.replace(/[\u0080-￿]/g, (char) => `\\u${char.charCodeAt(0).toString(16).padStart(4, "0")}`);

  it("decodes the answer field across every possible chunk boundary", () => {
    for (const source of [json, escaped, ` \n{ "answer" :  ${json.slice(10)}`]) {
      for (let piece = 1; piece <= 13; piece++) expect(streamed(source, piece)).toBe(answer);
    }
  });

  it("never emits half a surrogate pair", () => {
    const decoder = new AnswerText();
    const pieces = ['{"answer":"a', "\\ud83d", "\\ude00", 'b"}'].map((chunk) => decoder.push(chunk));
    expect(pieces).toEqual(["a", "", "😀", "b"]);
  });

  it("stops at the end of the field and when the message is not the expected shape", () => {
    const decoder = new AnswerText();
    expect(decoder.push('{"answer":"done","cards":[{"label":"x\\"y"}]}')).toBe("done");
    expect(decoder.push('"more"')).toBe("");
    const other = new AnswerText();
    expect(other.push('{"cards":[],"answer":"late"}')).toBe("");
    expect(other.push("x".repeat(300))).toBe("");
  });
});

describe("finished answer", () => {
  it("keeps the protocol's limits and renumbers markers of dropped cards", () => {
    const card = (label: string, value: unknown, source = "posthog") => ({
      label, value, format: "count", currency: null, previous: null, previousLabel: null, note: null, source, callId: "call_1",
    });
    const answer = parseAnswer(JSON.stringify({
      answer: "A 12[1], B [2], C 3[3], ghost [9].",
      cards: [card("A", 12), card("", 5), card("C", 3, "context")],
      followUps: ["one", "two", "three", "four", ""],
      links: [{ title: "Docs", url: "https://example.com/a" }, { title: "Bad", url: "javascript:alert(1)" }],
    }), [{ title: "", url: "https://example.com/b" }, { title: "Dup", url: "https://example.com/a" }]);
    expect(answer.answer).toBe("A 12[1], B , C 3[2], ghost .");
    expect(answer.cards.map((c) => [c.label, c.callId])).toEqual([["A", "call_1"], ["C", null]]);
    expect(answer.followUps).toEqual(["one", "two", "three"]);
    expect(answer.links).toEqual([
      { title: "Docs", url: "https://example.com/a" },
      { title: "example.com", url: "https://example.com/b" },
    ]);
    expect(() => parseAnswer('{"answer":"","cards":[]}')).toThrow(/empty/);
    const cited = parseAnswer(JSON.stringify({
      answer: "基准是 **8.6%**。([spreadcast.app](https://spreadcast.app/r?utm_source=openai)) 见 [报告](https://example.com/x)。",
      cards: [], followUps: [], links: [{ title: "R", url: "https://spreadcast.app/r" }],
    }), [{ title: "Spreadcast", url: "https://spreadcast.app/r?utm_source=openai" }]);
    expect(cited.answer).toBe("基准是 8.6%。 见 报告。");
    expect(cited.links).toEqual([{ title: "R", url: "https://spreadcast.app/r" }]);
    expect(() => parseAnswer('{"answer":"cut')).toThrow(/JSON/);
  });

  it("shows a number with a currency as money", () => {
    const card = (format: string, currency: string | null) => ({
      label: "收入", value: 9572, format, currency, previous: 8285, previousLabel: null, note: null, source: "context", callId: null,
    });
    const answer = parseAnswer(JSON.stringify({
      answer: "收入 9,572 美元[1]。",
      cards: [card("number", "USD"), card("count", "CNY"), card("count", null), card("percent", "USD")],
      followUps: [], links: [],
    }));
    expect(answer.cards.map((c) => c.format)).toEqual(["money", "money", "count", "percent"]);
  });
});

describe("question state", () => {
  const state: AskState = {
    v: 1,
    input: [{ role: "user", content: "x".repeat(50_000) }, { type: "reasoning", encrypted_content: "abc" }],
    pending: ["call_1"],
    steps: 2,
    searches: 1,
    usage: { input: 1, cached: 0, output: 2, reasoning: 1 },
    costUsd: 0.001,
    startedAt: 1,
  };
  const question = "6b2b6e8a-0b4e-4f7a-9c1d-5e0b6b5d1a01";
  const install = "0f1e2d3c-4b5a-4968-8776-655443322110";

  it("round-trips compressed, and only for its question and install", async () => {
    const { state: key } = await deriveKeys("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=");
    const sealed = await sealState(state, key, question, install);
    expect(sealed.length).toBeLessThan(2_000); // gzip: 50,000 repeated characters
    expect(await openState(sealed, key, question, install)).toEqual(state);

    await expect(openState(sealed, key, "6b2b6e8a-0b4e-4f7a-9c1d-5e0b6b5d1a02", install)).rejects.toThrow(/belong/);
    await expect(openState(sealed, key, question, "0f1e2d3c-4b5a-4968-8776-655443322111")).rejects.toThrow(/belong/);
    const tampered = sealed.slice(0, 40) + (sealed[40] === "A" ? "B" : "A") + sealed.slice(41);
    await expect(openState(tampered, key, question, install)).rejects.toThrow(/belong/);
    await expect(openState("AAAA", key, question, install)).rejects.toThrow(/version/);
    const { state: otherKey } = await deriveKeys("HxwdHh8AAQIDBAUGBwgJCgsMDQ4PEBESExQVFhcYGRo=");
    await expect(openState(sealed, otherKey, question, install)).rejects.toThrow(/belong/);
  });
});
