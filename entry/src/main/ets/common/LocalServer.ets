import socket from '@ohos.net.socket';
import fs from '@ohos.file.fs';
import common from '@ohos.app.ability.common';
import hilog from '@ohos.hilog';

const TAG: string = 'wdLocal';
const DOMAIN: number = 0x0000;
const PORT: number = 8497;
const CHUNK: number = 262144;

interface HttpReq {
  method: string;
  path: string;
  hasRange: boolean;
  rangeStart: number;
  rangeEnd: number;
}

interface RawEntry {
  fd: number;
  offset: number;
  total: number;
}

class ClientState {
  conn: socket.TCPSocketConnection;
  buf: Uint8Array = new Uint8Array(0);
  handled: boolean = false;

  constructor(conn: socket.TCPSocketConnection) {
    this.conn = conn;
  }
}

/**
 * 进程内静态文件服务器（只监听 127.0.0.1:8497）。
 *
 * 只认白名单路径，所有文件都从 HAP 的 rawfile 里按 Range 流式读出，
 * 不复制到沙箱、不联网、不依赖外部服务。响应头带 COOP/COEP/CORP，
 * 让 127.0.0.1 成为可用的跨源隔离环境（SharedArrayBuffer + OPFS）。
 */
export class LocalServer {
  private server: socket.TCPSocketServer | null = null;
  private ctx: common.UIAbilityContext | null = null;
  private running: boolean = false;
  private clients: Map<number, ClientState> = new Map<number, ClientState>();
  // 同一个 HAP 的所有 rawfile 共用一个底层 fd（offset/length 区分文件）。
  // 绝不能在流式响应中途 closeRawFd，否则并发请求会互相把 fd 关掉；这里每路径只取一次，stop 时统一关闭。
  private descs: Map<string, RawEntry> = new Map<string, RawEntry>();

  isRunning(): boolean {
    return this.running;
  }

  async start(ctx: common.UIAbilityContext): Promise<void> {
    if (this.running) {
      return;
    }
    this.ctx = ctx;
    const srv: socket.TCPSocketServer = socket.constructTCPSocketServerInstance();
    srv.on('connect', (conn: socket.TCPSocketConnection) => {
      this.onConnect(conn);
    });
    const addr: socket.NetAddress = { address: '127.0.0.1', port: PORT, family: 1 };
    await srv.listen(addr);
    this.server = srv;
    this.running = true;
    hilog.info(DOMAIN, TAG, 'local server listening on 127.0.0.1:8497');
  }

  async stop(): Promise<void> {
    this.running = false;
    for (const client of this.clients.values()) {
      try {
        await client.conn.close();
      } catch (e) {
      }
    }
    this.clients.clear();
    const srv: socket.TCPSocketServer | null = this.server;
    this.server = null;
    if (srv !== null) {
      try {
        await srv.close();
      } catch (e) {
      }
    }
    const ctx: common.UIAbilityContext | null = this.ctx;
    if (ctx !== null) {
      for (const path of this.descs.keys()) {
        try {
          await ctx.resourceManager.closeRawFd(path);
        } catch (e) {
        }
      }
    }
    this.descs.clear();
  }

  private onConnect(conn: socket.TCPSocketConnection): void {
    const state: ClientState = new ClientState(conn);
    this.clients.set(conn.clientId, state);
    conn.on('message', (info: socket.SocketMessageInfo) => {
      this.onMessage(state, info);
    });
    conn.on('close', () => {
      this.clients.delete(conn.clientId);
    });
    conn.on('error', () => {
      this.clients.delete(conn.clientId);
    });
  }

  private onMessage(state: ClientState, info: socket.SocketMessageInfo): void {
    if (state.handled) {
      return;
    }
    const incoming: Uint8Array = new Uint8Array(info.message);
    state.buf = this.concat(state.buf, incoming);
    const split: number = this.findHeaderEnd(state.buf);
    if (split < 0) {
      if (state.buf.length > 32768) {
        state.handled = true;
        this.sendSimple(state, 431, 'Request Header Fields Too Large', 'header too large').catch(() => {
        });
      }
      return;
    }
    state.handled = true;
    const head: string = this.ascii(state.buf.subarray(0, split));
    this.route(state, head).catch((err: Error) => {
      hilog.warn(DOMAIN, TAG, 'route failed: %{public}s', JSON.stringify(err));
      this.closeConn(state).catch(() => {
      });
    });
  }

  private async route(state: ClientState, head: string): Promise<void> {
    const lines: string[] = head.split('\r\n');
    if (lines.length === 0) {
      await this.sendSimple(state, 400, 'Bad Request', 'empty request');
      return;
    }
    const first: string[] = lines[0].split(' ');
    if (first.length < 2) {
      await this.sendSimple(state, 400, 'Bad Request', 'bad request line');
      return;
    }
    const method: string = first[0].toUpperCase();
    let target: string = first[1];
    const q: number = target.indexOf('?');
    if (q >= 0) {
      target = target.substring(0, q);
    }
    let range: string = '';
    let upgrade: string = '';
    for (let i = 1; i < lines.length; i++) {
      const line: string = lines[i];
      const colon: number = line.indexOf(':');
      if (colon <= 0) {
        continue;
      }
      const key: string = line.substring(0, colon).trim().toLowerCase();
      const val: string = line.substring(colon + 1).trim();
      if (key === 'range') {
        range = val;
      } else if (key === 'upgrade') {
        upgrade = val.toLowerCase();
      }
    }

    // 本地模式没有 Wisp 中继：明确拒绝 WebSocket 升级，页面会自己降级成离线状态。
    if (upgrade === 'websocket' || target === '/wisp/' || target.startsWith('/share/')) {
      await this.sendSimple(state, 503, 'Service Unavailable', 'local mode: relay not available');
      return;
    }
    if (target === '/session') {
      await this.sendSession(state);
      return;
    }
    if (target === '/__health') {
      await this.sendJson(state, '{"ok":true,"mode":"local"}');
      return;
    }
    if (method === 'OPTIONS') {
      await this.sendEmpty(state, 204, 'No Content');
      return;
    }
    if (method !== 'GET' && method !== 'HEAD') {
      await this.sendSimple(state, 405, 'Method Not Allowed', 'method not allowed');
      return;
    }
    const rawPath: string = this.resolve(target);
    if (rawPath.length === 0) {
      await this.sendSimple(state, 404, 'Not Found', 'not found');
      return;
    }

    const req: HttpReq = {
      method: method,
      path: target,
      hasRange: false,
      rangeStart: 0,
      rangeEnd: -1
    };
    if (range.toLowerCase().startsWith('bytes=')) {
      const spec: string = range.substring(6).split(',')[0].trim();
      const dash: number = spec.indexOf('-');
      if (dash >= 0) {
        const a: string = spec.substring(0, dash).trim();
        const b: string = spec.substring(dash + 1).trim();
        if (a.length === 0) {
          const n: number = Number.parseInt(b, 10);
          if (!Number.isNaN(n) && n > 0) {
            req.hasRange = true;
            req.rangeStart = -n;
            req.rangeEnd = -1;
          }
        } else {
          const s: number = Number.parseInt(a, 10);
          const e: number = b.length > 0 ? Number.parseInt(b, 10) : -1;
          if (!Number.isNaN(s) && s >= 0 && (e < 0 || !Number.isNaN(e))) {
            req.hasRange = true;
            req.rangeStart = s;
            req.rangeEnd = e;
          }
        }
      }
    }
    await this.serveFile(state, rawPath, req);
  }

  /** 只把固定资源路径映射到 rawfile，禁止路径穿越和任意文件读取。 */
  private resolve(path: string): string {
    if (path === '/' || path === '/index.html') {
      return 'web/index.html';
    }
    if (path === '/licenses.md' || path === '/relay.sh' || path === '/relay.ps1') {
      return 'web' + path;
    }
    // 先匹配快照/数据盘：页面会从 /lineage/... 或 /files/lineage/... 下请求这两个文件，
    // 如果放在 /lineage/ 静态分支后面就永远走不到。
    if (path.endsWith('/home.kwsnap.gz') || path.endsWith('/data.kwsparse.gz')) {
      if (path.indexOf('/1440/') >= 0) {
        return '';
      }
      const is8: boolean = path.indexOf('light-8') >= 0;
      if (path.endsWith('/home.kwsnap.gz')) {
        return is8 ? 'files/set-1080-8cpus-home.kwsnap.gz' : 'files/set-1080-4cpus-home.kwsnap.gz';
      }
      return is8 ? 'files/set-1080-8cpus-data.kwsparse.gz' : 'files/set-1080-4cpus-data.kwsparse.gz';
    }
    if (path.startsWith('/assets/') || path.startsWith('/_android/') || path.startsWith('/lineage/')) {
      if (path.indexOf('..') >= 0) {
        return '';
      }
      return 'web' + path;
    }
    if (path === '/files/distros/android-25b3694716302df8.erofs' ||
      path === '/files/distros/android.erofs') {
      return 'files/android-25b3694716302df8.erofs';
    }
    if (path === '/files/lineage/v6/1080/light/home.kwsnap.gz') {
      return 'files/set-1080-4cpus-home.kwsnap.gz';
    }
    if (path === '/files/lineage/v6/1080/light/data.kwsparse.gz') {
      return 'files/set-1080-4cpus-data.kwsparse.gz';
    }
    // 页面会把 manifest 同目录下的 home.kwsnap.gz / data.kwsparse.gz 当作相对 URL 请求，
    // 也就是 /lineage/v6/1080/light/...（不是 /files/lineage/...）。两套路径都要映射。
    if (path === '/lineage/v6/1080/light/home.kwsnap.gz') {
      return 'files/set-1080-4cpus-home.kwsnap.gz';
    }
    if (path === '/lineage/v6/1080/light/data.kwsparse.gz') {
      return 'files/set-1080-4cpus-data.kwsparse.gz';
    }
    if (path === '/lineage/v6/1080/light-8/home.kwsnap.gz') {
      return 'files/set-1080-8cpus-home.kwsnap.gz';
    }
    if (path === '/lineage/v6/1080/light-8/data.kwsparse.gz') {
      return 'files/set-1080-8cpus-data.kwsparse.gz';
    }
    if (path === '/files/lineage/v6/1080/light-8/home.kwsnap.gz') {
      return 'files/set-1080-8cpus-home.kwsnap.gz';
    }
    if (path === '/files/lineage/v6/1080/light-8/data.kwsparse.gz') {
      return 'files/set-1080-8cpus-data.kwsparse.gz';
    }
    if (path === '/favicon.ico') {
      return '';
    }
    return '';
  }

  private async serveFile(state: ClientState, rawPath: string, req: HttpReq): Promise<void> {
    const ctx: common.UIAbilityContext | null = this.ctx;
    if (ctx === null) {
      await this.sendSimple(state, 500, 'Internal Server Error', 'no context');
      return;
    }
    let headersSent: boolean = false;
    let rawFd: number = -1;
    let rawOffset: number = 0;
    try {
      let entry: RawEntry | undefined = this.descs.get(rawPath);
      if (entry === undefined) {
        const raw = await ctx.resourceManager.getRawFd(rawPath);
        entry = { fd: raw.fd, offset: raw.offset, total: raw.length };
        this.descs.set(rawPath, entry);
      }
      rawFd = entry.fd;
      rawOffset = entry.offset;
      const total: number = entry.total;

      let start: number = 0;
      let end: number = total > 0 ? total - 1 : 0;
      let partial: boolean = false;
      if (req.hasRange && total > 0) {
        let s: number = req.rangeStart;
        let e: number = req.rangeEnd;
        if (s < 0) {
          s = total + s;
          if (s < 0) {
            s = 0;
          }
          e = total - 1;
        } else if (e < 0 || e >= total) {
          e = total - 1;
        }
        if (s > e || s >= total) {
          let invalidHead: string = 'HTTP/1.1 416 Range Not Satisfiable\r\n' +
            'Content-Range: bytes */' + total + '\r\n' +
            'Content-Length: 0\r\n' + this.isolationHeaders() + 'Connection: close\r\n\r\n';
          headersSent = true;
          const badOpt: socket.TCPSendOptions = { data: this.toArrayBuffer(this.asciiBytes(invalidHead)) };
          await state.conn.send(badOpt);
          await this.closeConn(state);
          return;
        }
        start = s;
        end = e;
        partial = true;
      }
      const len: number = total > 0 ? end - start + 1 : 0;

      let header: string = 'HTTP/1.1 ' + (partial ? '206 Partial Content' : '200 OK') + '\r\n' +
        'Content-Type: ' + this.mime(rawPath) + '\r\n' +
        'Content-Length: ' + len + '\r\n' +
        'Accept-Ranges: bytes\r\n' +
        'Cache-Control: no-store\r\n' +
        this.isolationHeaders();
      if (partial) {
        header += 'Content-Range: bytes ' + start + '-' + end + '/' + total + '\r\n';
      }
      header += 'Connection: close\r\n\r\n';
      headersSent = true;
      const headOpt: socket.TCPSendOptions = { data: this.toArrayBuffer(this.asciiBytes(header)) };
      await state.conn.send(headOpt);

      if (req.method !== 'HEAD' && len > 0) {
        let pos: number = start;
        while (pos <= end) {
          const want: number = Math.min(CHUNK, end - pos + 1);
          const buffer: ArrayBuffer = new ArrayBuffer(want);
          const got: number = fs.readSync(rawFd, buffer, { offset: rawOffset + pos, length: want });
          if (got <= 0) {
            break;
          }
          const chunkOpt: socket.TCPSendOptions = { data: buffer.slice(0, got) };
          await state.conn.send(chunkOpt);
          pos += got;
        }
      }
      await this.closeConn(state);
    } catch (e) {
      if (!headersSent) {
        await this.sendSimple(state, 404, 'Not Found', 'not found');
      } else {
        await this.closeConn(state);
      }
    }
  }

  private async sendSession(state: ClientState): Promise<void> {
    const body: string = '{"ok":true}';
    const header: string = 'HTTP/1.1 200 OK\r\n' +
      'Content-Type: application/json\r\n' +
      'Content-Length: ' + body.length + '\r\n' +
      'Set-Cookie: wd=local; Path=/; SameSite=Lax\r\n' +
      'x-wasmdroid: 1\r\n' +
      'Cache-Control: no-store\r\n' +
      this.isolationHeaders() +
      'Connection: close\r\n\r\n';
    try {
      const opt: socket.TCPSendOptions = { data: this.toArrayBuffer(this.asciiBytes(header + body)) };
      await state.conn.send(opt);
    } catch (e) {
    }
    await this.closeConn(state);
  }

  private async sendJson(state: ClientState, body: string): Promise<void> {
    const header: string = 'HTTP/1.1 200 OK\r\n' +
      'Content-Type: application/json\r\n' +
      'Content-Length: ' + body.length + '\r\n' +
      this.isolationHeaders() +
      'Connection: close\r\n\r\n';
    try {
      const opt: socket.TCPSendOptions = { data: this.toArrayBuffer(this.asciiBytes(header + body)) };
      await state.conn.send(opt);
    } catch (e) {
    }
    await this.closeConn(state);
  }

  private async sendSimple(state: ClientState, status: number, reason: string, body: string): Promise<void> {
    const header: string = 'HTTP/1.1 ' + status + ' ' + reason + '\r\n' +
      'Content-Type: text/plain; charset=utf-8\r\n' +
      'Content-Length: ' + body.length + '\r\n' +
      'Cache-Control: no-store\r\n' +
      this.isolationHeaders() +
      'Connection: close\r\n\r\n';
    try {
      const opt: socket.TCPSendOptions = { data: this.toArrayBuffer(this.asciiBytes(header + body)) };
      await state.conn.send(opt);
    } catch (e) {
    }
    await this.closeConn(state);
  }

  private async sendEmpty(state: ClientState, status: number, reason: string): Promise<void> {
    const header: string = 'HTTP/1.1 ' + status + ' ' + reason + '\r\n' +
      'Content-Length: 0\r\n' + this.isolationHeaders() + 'Connection: close\r\n\r\n';
    try {
      const opt: socket.TCPSendOptions = { data: this.toArrayBuffer(this.asciiBytes(header)) };
      await state.conn.send(opt);
    } catch (e) {
    }
    await this.closeConn(state);
  }

  private async closeConn(state: ClientState): Promise<void> {
    try {
      await state.conn.close();
    } catch (e) {
    }
    this.clients.delete(state.conn.clientId);
  }

  private isolationHeaders(): string {
    return 'Cross-Origin-Opener-Policy: same-origin\r\n' +
      'Cross-Origin-Embedder-Policy: require-corp\r\n' +
      'Cross-Origin-Resource-Policy: same-origin\r\n';
  }

  private mime(path: string): string {
    let name: string = path;
    const cut: number = name.lastIndexOf('/');
    if (cut >= 0) {
      name = name.substring(cut + 1);
    }
    const dot: number = name.lastIndexOf('.');
    const ext: string = dot >= 0 ? name.substring(dot + 1).toLowerCase() : '';
    if (ext === 'html') {
      return 'text/html; charset=utf-8';
    }
    if (ext === 'js' || ext === 'mjs') {
      return 'text/javascript; charset=utf-8';
    }
    if (ext === 'css') {
      return 'text/css; charset=utf-8';
    }
    if (ext === 'json') {
      return 'application/json';
    }
    if (ext === 'wasm') {
      return 'application/wasm';
    }
    if (ext === 'svg') {
      return 'image/svg+xml';
    }
    if (ext === 'woff2') {
      return 'font/woff2';
    }
    if (ext === 'md') {
      return 'text/markdown; charset=utf-8';
    }
    if (ext === 'sh' || ext === 'ps1' || ext === 'txt') {
      return 'text/plain; charset=utf-8';
    }
    return 'application/octet-stream';
  }

  private concat(a: Uint8Array, b: Uint8Array): Uint8Array {
    const out: Uint8Array = new Uint8Array(a.length + b.length);
    out.set(a, 0);
    out.set(b, a.length);
    return out;
  }

  private findHeaderEnd(buf: Uint8Array): number {
    for (let i = 0; i + 3 < buf.length; i++) {
      if (buf[i] === 13 && buf[i + 1] === 10 && buf[i + 2] === 13 && buf[i + 3] === 10) {
        return i;
      }
    }
    return -1;
  }

  private ascii(buf: Uint8Array): string {
    let s: string = '';
    for (let i = 0; i < buf.length; i++) {
      s += String.fromCharCode(buf[i]);
    }
    return s;
  }

  private asciiBytes(s: string): Uint8Array {
    const out: Uint8Array = new Uint8Array(s.length);
    for (let i = 0; i < s.length; i++) {
      out[i] = s.charCodeAt(i) & 0xff;
    }
    return out;
  }

  private toArrayBuffer(bytes: Uint8Array): ArrayBuffer {
    const copy: Uint8Array = new Uint8Array(bytes.length);
    copy.set(bytes, 0);
    return copy.buffer;
  }
}
