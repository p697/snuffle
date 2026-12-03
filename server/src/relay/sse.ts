// An incremental text/event-stream parser: the relay passes the provider's bytes through untouched and reads the
// same bytes here to meter the call.

export class SseParser {
  private buffer = "";
  /** Where the next search for an event's end starts: the end can only lie past what was already searched. */
  private searched = 0;
  private readonly decoder = new TextDecoder();

  constructor(private readonly onEvent: (event: string, data: string) => void) {}

  push(bytes: Uint8Array): void {
    this.buffer += this.decoder.decode(bytes, { stream: true });
    for (;;) {
      const end = /\r?\n\r?\n/g;
      end.lastIndex = this.searched;
      const match = end.exec(this.buffer);
      if (!match) {
        // A separator may straddle the next chunk.
        this.searched = Math.max(0, this.buffer.length - 3);
        return;
      }
      const block = this.buffer.slice(0, match.index);
      this.buffer = this.buffer.slice(match.index + match[0].length);
      this.searched = 0;
      this.dispatch(block);
    }
  }

  /** True between events: a comment or another event may be written to the same stream here. */
  get atBoundary(): boolean {
    return this.buffer === "";
  }

  private dispatch(block: string): void {
    let event = "message";
    const data: string[] = [];
    for (const line of block.split(/\r?\n/)) {
      if (line.startsWith("event:")) event = line.slice(6).trim();
      else if (line.startsWith("data:")) data.push(line.slice(5).replace(/^ /, ""));
    }
    if (data.length > 0) this.onEvent(event, data.join("\n"));
  }
}

/** One event of the server's own (`snuffle.done`, `snuffle.error`). */
export function sseEvent(event: string, data: unknown): Uint8Array {
  return new TextEncoder().encode(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
}
