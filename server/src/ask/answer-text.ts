// Streams the `answer` field of the final JSON while the model writes it. Structured Outputs keep the schema's key
// order, so the message opens with {"answer":"; after that the JSON string is decoded chunk by chunk, holding back
// an escape or a surrogate pair until it is complete. Anything unexpected stops the stream of deltas; the full
// answer still arrives in the `answer` event.

const ESCAPES: Record<string, string> = { '"': '"', "\\": "\\", "/": "/", b: "\b", f: "\f", n: "\n", r: "\r", t: "\t" };
const OPENING = /^\s*\{\s*"answer"\s*:\s*"/;

export class AnswerText {
  private phase: "opening" | "string" | "closed" = "opening";
  private head = "";
  private tail = "";

  /** Feeds the next piece of the message and returns the answer text it completes (often empty). */
  push(chunk: string): string {
    if (this.phase === "closed") return "";
    let text = chunk;
    if (this.phase === "opening") {
      this.head += chunk;
      const match = OPENING.exec(this.head);
      if (!match) {
        if (this.head.length > 200) this.phase = "closed";
        return "";
      }
      text = this.head.slice(match[0].length);
      this.head = "";
      this.phase = "string";
    }
    return this.decode(this.tail + text);
  }

  private decode(input: string): string {
    this.tail = "";
    let out = "";
    let index = 0;
    while (index < input.length) {
      const char = input[index];
      if (char === '"') {
        this.phase = "closed";
        break;
      }
      if (char !== "\\") {
        out += char;
        index += 1;
        continue;
      }
      const kind = input[index + 1];
      if (kind === undefined || (kind === "u" && index + 6 > input.length)) {
        this.tail = input.slice(index);
        break;
      }
      if (kind === "u") {
        const hex = input.slice(index + 2, index + 6);
        if (!/^[0-9a-fA-F]{4}$/.test(hex)) {
          this.phase = "closed";
          break;
        }
        out += String.fromCharCode(parseInt(hex, 16));
        index += 6;
        continue;
      }
      out += ESCAPES[kind] ?? kind;
      index += 2;
    }
    // A high surrogate waits for its low half, so no delta ever carries half a character.
    const last = out.charCodeAt(out.length - 1);
    if (this.phase === "string" && last >= 0xd800 && last <= 0xdbff) {
      this.tail = out.slice(-1) + this.tail;
      out = out.slice(0, -1);
    }
    return out;
  }
}
