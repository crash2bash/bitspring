#!/usr/bin/env node
// Tiny App Store Connect API client for BitSpring (team ZYVJ4SQ3GZ).
// Usage: node scripts/asc.mjs GET /v1/apps
//        node scripts/asc.mjs POST /v1/certificates '{"data":...}'
// Reads the key id, issuer and .p8 path from ~/.appstore/bitspring.env (never in the repo):
//   ASC_KEY_ID=…  ASC_ISSUER_ID=…  ASC_KEY_PATH=$HOME/.appstore/AuthKey_….p8
import { readFileSync } from 'node:fs';
import { createSign, createPrivateKey } from 'node:crypto';
import { homedir } from 'node:os';

const env = Object.fromEntries(
  readFileSync(`${homedir()}/.appstore/bitspring.env`, 'utf8')
    .split('\n')
    .filter((l) => l && !l.startsWith('#'))
    .map((l) => {
      const i = l.indexOf('=');
      return [l.slice(0, i), l.slice(i + 1).replace('$HOME', homedir())];
    }),
);

export function token() {
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const head = b64({ alg: 'ES256', kid: env.ASC_KEY_ID, typ: 'JWT' });
  const body = b64({ iss: env.ASC_ISSUER_ID, iat: now, exp: now + 1200, aud: 'appstoreconnect-v1' });
  const key = createPrivateKey(readFileSync(env.ASC_KEY_PATH));
  const sig = createSign('SHA256').update(`${head}.${body}`).sign({ key, dsaEncoding: 'ieee-p1363' });
  return `${head}.${body}.${sig.toString('base64url')}`;
}

export async function asc(method, path, body) {
  const url = path.startsWith('http') ? path : `https://api.appstoreconnect.apple.com${path}`;
  const res = await fetch(url, {
    method,
    headers: { Authorization: `Bearer ${token()}`, 'Content-Type': 'application/json' },
    body: body ? (typeof body === 'string' ? body : JSON.stringify(body)) : undefined,
  });
  const text = await res.text();
  let json;
  try { json = text ? JSON.parse(text) : null; } catch { json = text; }
  if (!res.ok) {
    const err = new Error(`${method} ${path} → ${res.status}: ${typeof json === 'string' ? json : JSON.stringify(json?.errors ?? json)}`);
    err.status = res.status;
    throw err;
  }
  return json;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const [method, path, body] = process.argv.slice(2);
  asc(method, path, body)
    .then((j) => console.log(JSON.stringify(j, null, 2)))
    .catch((e) => { console.error(e.message); process.exit(1); });
}
