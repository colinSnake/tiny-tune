import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { brotliCompressSync, gzipSync } from 'node:zlib';
import test from 'node:test';
import { createServer } from '../src/server';

test('production assets negotiate compression and only fingerprinted files receive immutable caching', async t => {
  const root = await mkdtemp(join(tmpdir(), 'tinytune-web-assets-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  await mkdir(join(root, 'assets'));
  const asset = Buffer.from('console.log("production asset");\n'.repeat(100));
  const html = '<!doctype html><title>听页</title>';
  const script = 'assets/index-ABCdef12.js';
  await Promise.all([
    writeFile(join(root, script), asset),
    writeFile(join(root, `${script}.gz`), gzipSync(asset)),
    writeFile(join(root, `${script}.br`), brotliCompressSync(asset)),
    writeFile(join(root, 'index.html'), html),
    writeFile(join(root, 'index.html.br'), brotliCompressSync(Buffer.from(html))),
    writeFile(join(root, 'icon.svg'), '<svg />'),
    writeFile(join(root, 'assets/unversioned.js'), 'console.log("unversioned")'),
  ]);
  const app = await createServer({ staticRoot: root });
  t.after(() => app.close());
  for (const [encoding, bytes] of [['br', brotliCompressSync(asset)], ['gzip', gzipSync(asset)], ['identity', asset]] as const) {
    const response = await app.inject({ url: `/${script}`, headers: { 'accept-encoding': encoding } });
    assert.equal(response.statusCode, 200);
    assert.equal(response.headers['content-encoding'], encoding === 'identity' ? undefined : encoding);
    assert.match(String(response.headers['vary']), /Accept-Encoding/i);
    assert.equal(response.headers['cache-control'], 'public, max-age=31536000, immutable');
    assert.match(String(response.headers['content-type']), /javascript/);
    assert.deepEqual(response.rawPayload, bytes);
  }
  for (const path of ['/', '/index.html', '/icon.svg', '/assets/unversioned.js']) {
    const response = await app.inject({ url: path });
    assert.equal(response.statusCode, 200);
    assert.equal(response.headers['cache-control'], 'no-cache', path);
  }
  const compressedIndex = await app.inject({ url: '/', headers: { 'accept-encoding': 'br' } });
  assert.equal(compressedIndex.headers['cache-control'], 'no-cache');
  assert.equal(compressedIndex.headers['content-encoding'], 'br');
  const missingApi = await app.inject({ url: '/api/missing', headers: { 'accept-encoding': 'br' } });
  assert.equal(missingApi.statusCode, 404);
  assert.notEqual(missingApi.headers['cache-control'], 'public, max-age=31536000, immutable');
});
