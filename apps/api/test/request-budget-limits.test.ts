import {test} from 'node:test';
import assert from 'node:assert/strict';
import {RequestBudget} from '../src/request-budget.js';

test('each key and everyone together are limited, and both recover after the window', () => {
  let now = 1_000;
  const budget = new RequestBudget({perKey: 2, global: 3, windowMs: 100, now: () => now});
  assert.deepEqual([budget.take('a'), budget.take('a'), budget.take('a')], [true, true, false]);
  assert.deepEqual([budget.take('b'), budget.take('b')], [true, false]);
  now = 1_099;
  assert.equal(budget.take('c'), false);
  now = 1_100;
  assert.deepEqual([budget.take('a'), budget.take('b'), budget.take('c'), budget.take('d')], [true, true, true, false]);
});

test('tracked keys are bounded without refusing a key already tracked', () => {
  const budget = new RequestBudget({perKey: 5, global: 100, maxKeys: 1, now: () => 5_000});
  assert.deepEqual([budget.take('a'), budget.take('b'), budget.take('a')], [true, false, true]);
});
