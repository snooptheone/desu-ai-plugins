'use strict';
// Run: node --test plugins/unifi/tests/*.test.js
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const { CHANGE_ROUTES } = require('../mcp/server.js');
const { buildRules, RULES_FILE, SUBSET_FILE } = require('../scripts/gen-body-rules.js');

const read = (f) => JSON.parse(fs.readFileSync(f, 'utf8'));

test('mcp/body-rules.json is what the generator builds from the checked-in spec subset', () => {
  assert.deepEqual(read(RULES_FILE), buildRules(read(SUBSET_FILE)));
});

test('the table keeps the spec facts the planner relies on (11.1.61)', () => {
  const { specVersion, rules } = read(RULES_FILE);
  assert.equal(specVersion, '11.1.61');
  assert.deepEqual(rules['PATCH sites/{}/firewall/policies/{}'].allowed, ['loggingEnabled', 'reportFlowEnabled']);
  const put = rules['PUT sites/{}/firewall/policies/{}'];
  assert.deepEqual(put.required, ['action', 'destination', 'enabled', 'ipProtocolScope', 'loggingEnabled', 'name', 'source']);
  assert.ok(!put.allowed.includes('index'));
  assert.match(put.readOnly.index, /firewall\/policies\/ordering$/);
});

test('every non-DELETE entry of CHANGE_ROUTES has a body rule', () => {
  const { rules } = read(RULES_FILE);
  const samples = Object.keys(rules).map((k) => k.split(' ')).map(([method, pattern]) => [method, pattern.replace(/\{\}/g, 'X')]);
  for (const [method, re] of CHANGE_ROUTES.filter(([m]) => m !== 'DELETE')) {
    assert.ok(samples.some(([m, p]) => m === method && new RegExp(`^${re}$`).test(p)), `${method} ${re} has no rule in body-rules.json`);
  }
});
