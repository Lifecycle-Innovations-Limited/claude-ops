/**
 * injectContinuation tests (node --test).
 *
 * Run: node --test claude-ops/scripts/account-rotation/__tests__/inject-continuation.test.mjs
 *
 * F4 is DEFAULT-OFF (CLAUDE_ROTATION_INJECT_CONTINUATION must be '1' to enable).
 * We verify the off path is a true no-op: it never logs and never invokes claude.
 * (The on-path spawns a real `claude --resume` and is intentionally not exercised
 * in unit tests — it is experimental and gated.)
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';

import { injectContinuation } from '../bg-respawn.mjs';

test('injectContinuation: default-off is a no-op (no log, no throw)', () => {
  // The module reads CLAUDE_ROTATION_INJECT_CONTINUATION at import time; in the
  // test process the flag is unset, so this must short-circuit before any work.
  assert.equal(process.env.CLAUDE_ROTATION_INJECT_CONTINUATION, undefined);
  let logged = false;
  assert.doesNotThrow(() =>
    injectContinuation('unit-test-sid', () => {
      logged = true;
    }),
  );
  assert.equal(logged, false, 'must not log or do work when flag is off');
});

// The enabled path runs in a child process: the flag is read at import time.
async function runEnabled(sid, prepare) {
  const { spawnSync } = await import('node:child_process');
  const { mkdtempSync, writeFileSync, chmodSync, readFileSync, existsSync, utimesSync, rmSync } =
    await import('node:fs');
  const { tmpdir } = await import('node:os');
  const { join } = await import('node:path');
  const dir = mkdtempSync(join(tmpdir(), 'inject-'));
  const calls = join(dir, 'calls');
  const bin = join(dir, 'claude');
  writeFileSync(bin, `#!/bin/sh\necho "$@" >> ${calls}\n`);
  chmodSync(bin, 0o755);
  const lock = `/tmp/claude-continuation-lock-${sid}`;
  rmSync(lock, { force: true });
  prepare({ lock, writeFileSync, utimesSync });
  const mod = new URL('../bg-respawn.mjs', import.meta.url).href;
  const code = `import { injectContinuation } from ${JSON.stringify(mod)}; injectContinuation(${JSON.stringify(sid)}, () => {});`;
  const child = spawnSync(process.execPath, ['--input-type=module', '-e', code], {
    env: { ...process.env, CLAUDE_ROTATION_INJECT_CONTINUATION: '1', CLAUDE_BIN: bin },
    timeout: 20_000,
  });
  assert.equal(child.error, undefined);
  assert.equal(child.status, 0, String(child.stderr));
  const result = {
    calls: existsSync(calls) ? readFileSync(calls, 'utf8').trim().split('\n') : [],
    lockLeft: existsSync(lock),
  };
  rmSync(lock, { force: true });
  rmSync(dir, { recursive: true, force: true });
  return result;
}

test('injectContinuation enabled: one headless resume, lock released', async () => {
  const r = await runEnabled(`t-free-${process.pid}`, () => {});
  assert.equal(r.calls.length, 1);
  assert.match(r.calls[0], /^--resume t-free-\d+ -p /);
  assert.equal(r.lockLeft, false);
});

test('injectContinuation enabled: a lock held by a live run blocks it and survives', async () => {
  const r = await runEnabled(`t-held-${process.pid}`, ({ lock, writeFileSync }) =>
    writeFileSync(lock, `${process.pid}-live-owner`),
  );
  assert.deepEqual(r.calls, []);
  assert.equal(r.lockLeft, true);
});

test('injectContinuation enabled: an old lock whose owner is alive is kept', async () => {
  const r = await runEnabled(`t-old-${process.pid}`, ({ lock, writeFileSync, utimesSync }) => {
    writeFileSync(lock, `${process.pid}-slow-owner`);
    const old = new Date(Date.now() - 10 * 60_000);
    utimesSync(lock, old, old);
  });
  assert.deepEqual(r.calls, []);
  assert.equal(r.lockLeft, true);
});

test('injectContinuation enabled: an empty or malformed lock is treated as held', async () => {
  for (const [name, body] of [
    ['empty', ''],
    ['junk', 'junk'],
  ]) {
    const r = await runEnabled(`t-${name}-${process.pid}`, ({ lock, writeFileSync }) => writeFileSync(lock, body));
    assert.deepEqual(r.calls, [], name);
    assert.equal(r.lockLeft, true, name);
  }
});

test('injectContinuation enabled: a lock whose owner died is reclaimed', async () => {
  const r = await runEnabled(`t-stale-${process.pid}`, ({ lock, writeFileSync, utimesSync }) => {
    writeFileSync(lock, '2147483646-dead-owner');
    const old = new Date(Date.now() - 10 * 60_000);
    utimesSync(lock, old, old);
  });
  assert.equal(r.calls.length, 1);
  assert.equal(r.lockLeft, false);
});
