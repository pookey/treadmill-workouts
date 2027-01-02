// The whole thing on this computer, kept in memory: node web/server/dev.mjs, then open the address it prints.
import { createHash } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { extname, join, normalize } from 'node:path';
import { api } from './api.mjs';

export function memory() {
  const items = new Map(), kept = new Map();
  return {
    items, kept,
    db: {
      get: async pk => structuredClone(items.get(pk)),
      put: async (i, { ifNew } = {}) => { if (ifNew && items.has(i.pk)) return false; items.set(i.pk, structuredClone(i)); return true; },
      take: async pk => { const i = items.get(pk); items.delete(pk); return i; },
      delete: async pk => { items.delete(pk); },
      add: async (pk, f, ttl, now) => { const i = items.get(pk); const n = i && i.ttl > now ? { ...i, [f]: i[f] + 1 } : { pk, [f]: 1, ttl }; items.set(pk, n); return n[f]; },
    },
    files: {
      list: async p => [...kept].filter(([k]) => k.startsWith(p)).map(([key, v]) => ({ key, tag: v.tag })),
      get: async k => kept.get(k)?.bytes ?? null,
      put: async (k, bytes) => { const tag = createHash('md5').update(bytes).digest('hex'); kept.set(k, { bytes, tag }); return tag; },
      delete: async k => { kept.delete(k); },
      clear: async p => { for (const k of [...kept.keys()]) if (k.startsWith(p)) kept.delete(k); },
    },
  };
}

export const invite = (m, word, name) => m.items.set(`invite#${createHash('sha256').update(word).digest('base64url')}`, { ttl: 9e9, ...(name && { name }) });

/// As in server/template.yaml.
export const CSP = "default-src 'none'; script-src 'self' 'wasm-unsafe-eval'; worker-src 'self'; style-src 'self'; img-src 'self' blob:; media-src blob:; connect-src 'self'; manifest-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'";
const TYPES = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css', '.png': 'image/png', '.wasm': 'application/wasm', '.webmanifest': 'application/manifest+json', '.json': 'application/json' };

export function serve(port = 0, m = memory()) {
  const answer = api(m), site = new URL('../site/', import.meta.url).pathname;
  const server = createServer(async (req, res) => {
    const path = new URL(req.url, 'http://x').pathname, chunks = [];
    for await (const c of req) chunks.push(c);
    if (path.startsWith('/api/')) {
      const { status, body } = await answer({ method: req.method, path, headers: req.headers, bytes: Buffer.concat(chunks) });
      res.writeHead(status, { 'content-type': Buffer.isBuffer(body) ? 'application/octet-stream' : 'application/json' }).end(Buffer.isBuffer(body) ? body : JSON.stringify(body));
      return;
    }
    try {
      const file = join(site, normalize(path === '/' ? '/index.html' : path));
      res.writeHead(200, { 'content-type': TYPES[extname(file)] || 'application/octet-stream', 'content-security-policy': CSP }).end(await readFile(file));
    } catch { res.writeHead(404).end(); }
  });
  return new Promise(ok => server.listen(port, '127.0.0.1', () => ok({ server, m, url: `http://localhost:${server.address().port}/` })));
}

if (process.argv[1] === new URL(import.meta.url).pathname) {
  const { m, url } = await serve(8080);
  invite(m, 'dev');
  console.log(`${url}#invite=dev`);
}
