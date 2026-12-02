// A minimal CBOR (RFC 8949) decoder for App Attest attestation and assertion objects. Apple sends definite-length
// maps, byte strings, text and integers only; anything outside that is refused rather than guessed at.

export type CborValue = number | string | Uint8Array | boolean | null | undefined | CborValue[] | CborMap;
export interface CborMap {
  [key: string]: CborValue;
}

export class CborError extends Error {}

const MAX_DEPTH = 16;

export function decodeCbor(bytes: Uint8Array): CborValue {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  let offset = 0;

  function need(count: number) {
    if (count > bytes.length - offset) throw new CborError("truncated");
  }

  function argument(info: number): number {
    if (info < 24) return info;
    let value: number;
    if (info === 24) {
      need(1);
      value = bytes[offset];
      offset += 1;
    } else if (info === 25) {
      need(2);
      value = view.getUint16(offset);
      offset += 2;
    } else if (info === 26) {
      need(4);
      value = view.getUint32(offset);
      offset += 4;
    } else if (info === 27) {
      need(8);
      const big = view.getBigUint64(offset);
      offset += 8;
      if (big > BigInt(Number.MAX_SAFE_INTEGER)) throw new CborError("integer too large");
      value = Number(big);
    } else {
      throw new CborError("indefinite or reserved length");
    }
    return value;
  }

  function item(depth: number): CborValue {
    if (depth > MAX_DEPTH) throw new CborError("nested too deeply");
    need(1);
    const initial = bytes[offset];
    offset += 1;
    const major = initial >> 5;
    const info = initial & 0x1f;
    switch (major) {
      case 0:
        return argument(info);
      case 1:
        return -1 - argument(info);
      case 2: {
        const length = argument(info);
        need(length);
        const value = bytes.slice(offset, offset + length);
        offset += length;
        return value;
      }
      case 3: {
        const length = argument(info);
        need(length);
        const value = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes.subarray(offset, offset + length));
        offset += length;
        return value;
      }
      case 4: {
        const length = argument(info);
        need(length); // every item takes at least a byte: refuse impossible lengths before allocating
        const value: CborValue[] = [];
        for (let index = 0; index < length; index++) value.push(item(depth + 1));
        return value;
      }
      case 5: {
        const length = argument(info);
        need(length * 2);
        const value: CborMap = Object.create(null);
        for (let index = 0; index < length; index++) {
          const key = item(depth + 1);
          if (typeof key !== "string" && typeof key !== "number") throw new CborError("unsupported map key");
          value[String(key)] = item(depth + 1);
        }
        return value;
      }
      case 6:
        argument(info); // a tag: keep the tagged value
        return item(depth + 1);
      default:
        if (info === 20) return false;
        if (info === 21) return true;
        if (info === 22) return null;
        if (info === 23) return undefined;
        throw new CborError("unsupported simple value or float");
    }
  }

  const value = item(0);
  if (offset !== bytes.length) throw new CborError("trailing bytes");
  return value;
}

export function isCborMap(value: CborValue): value is CborMap {
  return typeof value === "object" && value !== null && !(value instanceof Uint8Array) && !Array.isArray(value);
}
