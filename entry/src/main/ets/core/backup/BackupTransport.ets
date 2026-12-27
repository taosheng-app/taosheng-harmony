import { fileIo } from '@kit.CoreFileKit';
import { rcp } from '@kit.RemoteCommunicationKit';
import { asText } from '../official/OfficialCrypto';
import { httpResult, Outgoing } from '../push/PushHttp';
import { MAX_UNPACKED } from './VolumeFiles';

export const INDEX_LIMIT = 4 * 1024 * 1024;

export interface BackupResponse {
  status: number;
  etag: string;
  text: string;
}

/** ZIPs stream from/to private files. Only the small history document is held in memory. */
export async function transferBackup(req: Outgoing, upload: string = '', destination: string = ''): Promise<BackupResponse> {
  const session = rcp.createSession({ requestConfiguration: {
    transfer: { autoRedirect: false, timeout: { connectMs: 15000, transferMs: 600000, inactivityMs: 60000 } }
  } });
  let target: fileIo.File | undefined = undefined;
  try {
    if (upload) req.headers['Content-Length'] = String(fileIo.statSync(upload).size);
    const request = new rcp.Request(req.url, req.method, req.headers);
    if (upload) {
      // Some S3-compatible servers reject PUT with an unknown content length.
      request.content = new rcp.UploadFromFile(upload);
    } else if (req.body) {
      request.content = req.body.buffer.slice(req.body.byteOffset, req.body.byteOffset + req.body.byteLength) as ArrayBuffer;
    }
    if (destination) {
      target = fileIo.openSync(destination, fileIo.OpenMode.CREATE | fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.TRUNC);
    }
    let received: number = 0;
    const chunks: Uint8Array[] = [];
    let failure: string = '';
    request.destination = (chunk: ArrayBuffer): void => {
      if (failure || !chunk.byteLength) return;
      received += chunk.byteLength;
      if (received > (destination ? MAX_UNPACKED : INDEX_LIMIT)) {
        failure = 'size';
      } else if (target) {
        try {
          if (fileIo.writeSync(target.fd, chunk) !== chunk.byteLength) failure = 'write';
        } catch (_) {
          failure = 'write';
        }
      } else if (req.method === 'GET') {
        chunks.push(new Uint8Array(chunk).slice());
      }
      if (failure) session.cancel(request);
    };
    const response = await session.fetch(request);
    if (failure) throw new Error(failure);
    const status = response.statusCode;
    const missing = status === 404 && !destination && (req.method === 'GET' || req.method === 'HEAD');
    const present = status === 405 && req.method === 'MKCOL';
    if (status === 206 || (!(status >= 200 && status < 300) && !missing && !present)) throw new Error(httpResult(status));
    let text: string = '';
    if (!missing && chunks.length) {
      const bytes = new Uint8Array(received);
      let offset = 0;
      for (const chunk of chunks) {
        bytes.set(chunk, offset);
        offset += chunk.length;
      }
      text = asText(bytes);
    }
    if (target && (!received || fileIo.statSync(target.fd).size !== received)) throw new Error('write');
    const raw = response.headers['etag'] ?? response.headers['ETag'];
    return { status: status, etag: typeof raw === 'string' ? raw : '', text: text };
  } catch (e) {
    const kind = (e as Error).message;
    if (['size', 'write', 'auth', 'limited', 'unavailable', 'missing', 'conflict', 'rejected'].includes(kind)) {
      throw new Error(kind);
    }
    throw new Error('network');
  } finally {
    if (target) fileIo.closeSync(target);
    session.close();
  }
}
