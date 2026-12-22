import {test} from 'node:test';
import assert from 'node:assert/strict';
import {waitForContextSlot} from '../src/rpc-slot-wait.js';

const behind = () => Response.json({jsonrpc: '2.0', id: 1, error: {code: -32016, message: 'Minimum context slot has not been reached', data: {contextSlot: 9}}});
const fresh = () => Response.json({jsonrpc: '2.0', id: 1, result: {context: {slot: 10}, value: 1}});
const read = {method: 'POST', body: JSON.stringify({method: 'simulateTransaction', params: ['x', {minContextSlot: 10}]})};

function script(...answers: (() => Response)[]) {
  let calls = 0;
  const waits: number[] = [];
  const ask = waitForContextSlot(async () => answers[Math.min(calls++, answers.length - 1)]!(), async ms => { waits.push(ms); });
  return {ask, waits, calls: () => calls};
}

test('a read that reaches a node slightly behind is asked again until it catches up', async () => {
  const s = script(behind, behind, fresh);
  assert.deepEqual(await (await s.ask('https://rpc.example', read)).json(), await fresh().json());
  assert.deepEqual([s.calls(), s.waits.length], [3, 2]);
});

test('a node that stays behind gives its own refusal after a bounded wait', async () => {
  const s = script(behind);
  assert.equal((await (await s.ask('https://rpc.example', read)).json()).error.code, -32016);
  assert.equal(s.calls(), 5);
  assert.ok(s.waits.reduce((a, b) => a + b, 0) <= 3_000);
});

test('other answers, reads without a slot and anything that sends are never repeated', async () => {
  const other = script(() => Response.json({jsonrpc: '2.0', id: 1, error: {code: -32002, message: 'failed'}}));
  await other.ask('https://rpc.example', read);
  const large = script(() => Response.json({result: 'x'.repeat(10_000)}));
  assert.equal((await (await large.ask('https://rpc.example', read)).json()).result.length, 10_000);
  const plain = script(behind);
  await plain.ask('https://rpc.example', {method: 'POST', body: JSON.stringify({method: 'getBlockHeight', params: []})});
  const send = script(behind);
  await send.ask('https://rpc.example', {method: 'POST', body: JSON.stringify({method: 'sendTransaction', params: ['x', {minContextSlot: 10}]})});
  assert.deepEqual([other.calls(), large.calls(), plain.calls(), send.calls()], [1, 1, 1, 1]);
});

test('a caller that gives up stops the waiting', async () => {
  const abort = new AbortController();
  let calls = 0;
  const ask = waitForContextSlot(async () => { calls++; return behind(); }, async () => { abort.abort(); });
  await ask('https://rpc.example', {...read, signal: abort.signal});
  assert.equal(calls, 1);
});
