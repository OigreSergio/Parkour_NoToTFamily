/**
 * Controllo dei file caricati.
 *
 * Nome, estensione e tipo dichiarato dal browser li sceglie chi carica, quindi
 * non si guardano: contano solo i byte. Si ricopiano soltanto le parti
 * dell'immagine che servono a mostrarla: spariscono posizione GPS e altri
 * metadati, e qualunque cosa accodata dopo la fine dell'immagine.
 */
import { HttpError } from "./security.ts";

export const MAX_UPLOAD = 5 * 1024 * 1024;
const MAX_SIDE = 10_000;
type Bytes = Uint8Array<ArrayBuffer>;
export interface Image { mime: "image/jpeg" | "image/png" | "image/webp"; data: Bytes }

const bad = (): never => { throw new HttpError(415, "Il file non è un'immagine JPEG, PNG o WebP valida."); };
const ascii = (b: Uint8Array, at: number, length: number): string => String.fromCharCode(...b.subarray(at, at + length));
const join = (parts: Uint8Array[]): Bytes => {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) { out.set(p, at); at += p.length; }
  return out;
};
const checkSide = (w: number, h: number): void => {
  if (!w || !h) bad();
  if (w > MAX_SIDE || h > MAX_SIDE) throw new HttpError(413, "Immagine troppo grande: massimo 10.000 pixel per lato.");
};

function jpeg(b: Bytes): Bytes {
  const view = new DataView(b.buffer, b.byteOffset, b.length);
  const parts = [b.subarray(0, 2)];
  let at = 2, sized = false;
  while (at + 4 <= b.length) {
    if (b[at] !== 0xff) return bad();
    const marker = b[at + 1]!;
    if (marker === 0xff) { at++; continue; }
    const length = view.getUint16(at + 2);
    if (length < 2 || at + 2 + length > b.length) return bad();
    if (marker >= 0xc0 && marker <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(marker)) {
      if (length < 7) return bad();
      checkSide(view.getUint16(at + 7), view.getUint16(at + 5));
      sized = true;
    }
    // Via APP1-APP15 (EXIF, GPS, XMP) e commenti. Restano APP0 e APP14, che servono ai colori.
    const drop = (marker >= 0xe1 && marker <= 0xef && marker !== 0xee) || marker === 0xfe;
    if (!drop) parts.push(b.subarray(at, at + 2 + length));
    at += 2 + length;
    if (marker !== 0xda) continue;
    // Dati compressi: fino al prossimo marcatore vero.
    const start = at;
    while (at + 1 < b.length && !(b[at] === 0xff && b[at + 1] !== 0 && !(b[at + 1]! >= 0xd0 && b[at + 1]! <= 0xd7))) at++;
    if (at + 1 >= b.length) return bad();
    parts.push(b.subarray(start, at));
    if (b[at + 1] === 0xd9) return sized ? join([...parts, b.subarray(at, at + 2)]) : bad();
  }
  return bad();
}

function png(b: Bytes): Bytes {
  const view = new DataView(b.buffer, b.byteOffset, b.length);
  const keep = new Set(["IHDR", "PLTE", "IDAT", "IEND", "tRNS", "gAMA", "cHRM", "sRGB", "iCCP", "sBIT", "bKGD", "pHYs"]);
  const parts = [b.subarray(0, 8)];
  let at = 8;
  while (at + 12 <= b.length) {
    const length = view.getUint32(at), type = ascii(b, at + 4, 4), end = at + 12 + length;
    if (end > b.length || (at === 8 && type !== "IHDR")) return bad();
    if (type === "IHDR") checkSide(view.getUint32(at + 8), view.getUint32(at + 12));
    if (keep.has(type)) parts.push(b.subarray(at, end));
    if (type === "IEND") return join(parts);
    at = end;
  }
  return bad();
}

function webp(b: Bytes): Bytes {
  const view = new DataView(b.buffer, b.byteOffset, b.length);
  const total = 8 + view.getUint32(4, true);
  if (total > b.length) return bad();
  const parts: Uint8Array[] = [];
  let at = 12, image = false;
  while (at + 8 <= total) {
    const type = ascii(b, at, 4), length = view.getUint32(at + 4, true), end = at + 8 + length + (length % 2);
    if (end > total) return bad();
    const chunk = b.slice(at, end);
    if (type === "VP8X") {
      if (length < 10) return bad();
      const u24 = (o: number): number => chunk[o]! | (chunk[o + 1]! << 8) | (chunk[o + 2]! << 16);
      checkSide(u24(12) + 1, u24(15) + 1);
      chunk[8]! &= ~0x0c; // spegne i segnali "c'è EXIF" e "c'è XMP"
    }
    if (type === "VP8 " || type === "VP8L" || type === "ANMF") image = true;
    if (["VP8X", "VP8 ", "VP8L", "ALPH", "ANIM", "ANMF", "ICCP"].includes(type)) parts.push(chunk);
    at = end;
  }
  if (!image) return bad();
  const body = join(parts);
  const head = b.slice(0, 12);
  new DataView(head.buffer).setUint32(4, body.length + 4, true);
  return join([head, body]);
}

export function cleanImage(b: Bytes): Image {
  if (b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff) return { mime: "image/jpeg", data: jpeg(b) };
  if (b.length > 8 && b[0] === 0x89 && ascii(b, 1, 7) === "PNG\r\n\x1a\n") return { mime: "image/png", data: png(b) };
  if (b.length > 12 && ascii(b, 0, 4) === "RIFF" && ascii(b, 8, 4) === "WEBP") return { mime: "image/webp", data: webp(b) };
  return bad();
}
