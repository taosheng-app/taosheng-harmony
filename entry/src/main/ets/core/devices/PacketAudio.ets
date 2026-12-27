import { leBytes } from './Transport';
import { validOpus20 } from './BeanProtocol';

function checksumTable(ogg: boolean): Uint32Array {
  const table = new Uint32Array(256);
  for (let i = 0; i < 256; i++) {
    let n = ogg ? (i << 24) : i;
    for (let bit = 0; bit < 8; bit++) {
      n = ogg ? (n << 1) ^ (n < 0 ? 0x04c11db7 : 0) : (n >>> 1) ^ ((n & 1) ? 0xedb88320 : 0);
    }
    table[i] = n >>> 0;
  }
  return table;
}

const CRC = checksumTable(false);
const PAGE = checksumTable(true);

export function crc32(bytes: Uint8Array, previous: number = 0): number {
  let sum = previous ^ 0xffffffff;
  for (let i = 0; i < bytes.length; i++) sum = (sum >>> 8) ^ CRC[(sum ^ bytes[i]) & 255];
  return (sum ^ 0xffffffff) >>> 0;
}

function ascii(s: string, size: number): Uint8Array {
  const b = new Uint8Array(size);
  for (let i = 0; i < s.length && i < size; i++) b[i] = s.charCodeAt(i);
  return b;
}

/** 每个原始包 20 ms，每页最多一秒。只封装，不重新编码。 */
export class OpusPages {
  private sequence: number = 0;
  private granule: number = 0;
  private stereo: boolean = false;
  private width: number;

  constructor(width: number) {
    if (width !== 40 && width !== 160) throw new Error('card_frame');
    this.width = width;
  }

  private page(data: Uint8Array, width: number, flags: number): Uint8Array {
    const count = data.length / width;
    if (count < 1 || count > 50 || !Number.isInteger(count)) throw new Error('card_frame');
    const result = ascii('OggS', 27 + count + data.length);
    result[5] = flags;
    result.set(leBytes(this.granule, 6), 6);
    result.set(leBytes(0x44333230, 4), 14);
    result.set(leBytes(this.sequence++, 4), 18);
    result[26] = count;
    result.fill(width, 27, 27 + count);
    result.set(data, 27 + count);
    let crc = 0;
    for (let i = 0; i < result.length; i++) crc = (crc << 8) ^ PAGE[(crc >>> 24) ^ result[i]];
    result.set(leBytes(crc >>> 0, 4), 22);
    return result;
  }

  encode(data: Uint8Array, last: boolean): Uint8Array[] {
    if (!data.length || data.length % this.width !== 0) throw new Error('card_frame');
    const pages: Uint8Array[] = [];
    if (this.sequence === 0) {
      this.stereo = !!(data[0] & 4);
      const header = ascii('OpusHead', 19);
      header[8] = 1;
      header[9] = this.stereo ? 2 : 1;
      header.set(leBytes(48000, 4), 12);
      const vendor = this.width === 160 ? 'TaoSheng D3200' : 'TaoSheng';
      const tags = ascii('OpusTags', 16 + vendor.length);
      tags[8] = vendor.length;
      tags.set(ascii(vendor, vendor.length), 12);
      pages.push(this.page(header, header.length, 2));
      pages.push(this.page(tags, tags.length, 0));
    }
    for (let at = 0; at < data.length; at += this.width) {
      if (!!(data[at] & 4) !== this.stereo || !validOpus20(data.subarray(at, at + this.width))) {
        throw new Error('card_frame');
      }
      this.granule += 960;
    }
    pages.push(this.page(data, this.width, last ? 4 : 0));
    return pages;
  }
}
