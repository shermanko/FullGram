import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import test from 'node:test';

const source = await readFile(new URL('../src/index.js', import.meta.url), 'utf8');
// Test the actual persistence boundary without exporting internal APIs in production.
const { saveBetaUsers } = await import(`data:text/javascript;base64,${Buffer.from(source + '\nexport { saveBetaUsers };').toString('base64')}`);

test('beta persistence removes usernames from new and existing users and preserves access state', async () => {
  let stored;
  const data = { version: 1, users: {
    '12345': { username: 'old_name', code: 'invite', deviceHash: 'hash', revoked: false },
    '23456': { username: 'new_name', revoked: true, activatedAt: 123 }
  } };
  await saveBetaUsers({ FULLGRAM_KV: { put: async (key, value) => {
    assert.equal(key, 'beta_users_v1'); stored = JSON.parse(value);
  } } }, data);
  assert.deepEqual(stored, { version: 1, users: {
    '12345': { code: 'invite', deviceHash: 'hash', revoked: false },
    '23456': { revoked: true, activatedAt: 123 }
  } });
});
