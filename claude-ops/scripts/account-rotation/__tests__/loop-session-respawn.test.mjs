/**
 * An idle /loop session must survive the post-rotation respawn pass.
 *
 * Run: node --test claude-ops/scripts/account-rotation/__tests__/loop-session-respawn.test.mjs
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { once } from 'node:events';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

test('post-rotation pass defers idle /loop sessions and refreshes the rest', async (t) => {
  const home = mkdtempSync(join(tmpdir(), 'loop-respawn-'));
  process.env.HOME = home;
  const sessions = join(home, '.claude', 'sessions');
  mkdirSync(sessions, { recursive: true });

  const ids = ['detail', 'transcript', 'spare'].map((kind) => `test-${process.pid}-${kind}`);
  const [byDetail, byTranscript, spare] = ids;
  const children = ids.map(() => spawn('sleep', ['60']));
  t.after(() => {
    for (const child of children) child.kill('SIGKILL');
    for (const id of ids) {
      rmSync(`/tmp/claude-respawn-deferred-${id}`, { force: true });
      rmSync(`/tmp/claude-rotation-respawned-${id}`, { force: true });
    }
    rmSync(home, { recursive: true, force: true });
  });

  ids.forEach((id, i) => {
    const record = { kind: 'bg', jobId: id, pid: children[i].pid, status: 'idle' };
    writeFileSync(join(sessions, `${children[i].pid}.json`), JSON.stringify(record));
  });
  const saveState = (id, state) => {
    mkdirSync(join(home, '.claude', 'jobs', id), { recursive: true });
    writeFileSync(join(home, '.claude', 'jobs', id, 'state.json'), JSON.stringify(state));
  };
  saveState(byDetail, { detail: '/loop 15m check the deploy' });
  const transcript = join(home, 'transcript.jsonl');
  writeFileSync(transcript, '{"content":"<command-name>/loop</command-name>"}\n');
  saveState(byTranscript, { detail: 'waiting', linkScanPath: transcript });

  const { respawnBgSessions } = await import('../bg-respawn.mjs');
  const spareExit = once(children[2], 'exit');
  // A session without saved state is a spare: refreshing it terminates it.
  assert.deepEqual(respawnBgSessions(), { respawned: 1, deferred: 2 });
  assert.equal((await spareExit)[1], 'SIGTERM', `${spare} should have been refreshed`);
  assert.equal(children[0].exitCode ?? children[0].signalCode, null);
  assert.equal(children[1].exitCode ?? children[1].signalCode, null);
});
