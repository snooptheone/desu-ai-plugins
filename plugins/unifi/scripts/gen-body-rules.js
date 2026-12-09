#!/usr/bin/env node
'use strict';
// Builds mcp/body-rules.json (allowed, required and read-only top-level keys of every write body) from the
// UniFi Network API OpenAPI spec. The server never fetches the spec; run this when the supported version changes:
//   curl -sSLo spec.json https://developer.ui.com/network/v<version>/openapi.json
//   node plugins/unifi/scripts/gen-body-rules.js spec.json
// It also rewrites tests/fixtures/openapi-subset.json, the slice of the spec the table is built from, so the drift test
// can rebuild the table offline.
const fs = require('node:fs');
const path = require('node:path');

const HERE = __dirname;
const RULES_FILE = path.join(HERE, '..', 'mcp', 'body-rules.json');
const SUBSET_FILE = path.join(HERE, '..', 'tests', 'fixtures', 'openapi-subset.json');

const resolve = (spec, x) => (x && x.$ref ? spec.components.schemas[x.$ref.split('/').pop()] : x);
const sorted = (set) => [...set].sort();
const jsonBody = (op) => op.requestBody?.content?.['application/json']?.schema;
const key = (method, p) => `${method.toUpperCase()} ${p.replace(/^\/v\d+\//, '').replace(/\{[^}]*\}/g, '{}')}`;

function flatten(spec, schema) {
  const s = resolve(spec, schema);
  const props = new Set();
  const required = new Set(s.required || []);
  for (const part of s.allOf || []) {
    const sub = flatten(spec, part);
    sub.props.forEach((k) => props.add(k));
    sub.required.forEach((k) => required.add(k));
  }
  Object.keys(s.properties || {}).forEach((k) => props.add(k));
  return { props, required };
}

// A body schema is either one flat object or a discriminated union with one flat object per value.
function bodyShape(spec, schema) {
  const s = resolve(spec, schema);
  if (!s.discriminator) {
    const { props, required } = flatten(spec, s);
    return { allowed: sorted(props), required: sorted(required) };
  }
  const variants = {};
  for (const [value, ref] of Object.entries(s.discriminator.mapping)) {
    const { props, required } = flatten(spec, { $ref: ref });
    variants[value] = { allowed: sorted(props), required: sorted(required) };
  }
  return { discriminator: s.discriminator.propertyName, variants };
}

const allowedOf = (shape) => (shape.variants ? Object.values(shape.variants).flatMap((v) => v.allowed) : shape.allowed);

// The item path whose GET answers with the object that the write bodies of `p` create or replace.
function itemPath(spec, p) {
  if (p.endsWith('}')) return p;
  return Object.keys(spec.paths).find((q) => q.startsWith(`${p}/{`) && !q.slice(p.length + 1).includes('/'));
}

function readKeys(spec, p) {
  const schema = spec.paths[p]?.get?.responses?.['200']?.content?.['application/json']?.schema;
  if (!schema) return new Set();
  const s = resolve(spec, schema);
  const out = flatten(spec, s).props;
  for (const ref of Object.values(s.discriminator?.mapping || {})) flatten(spec, { $ref: ref }).props.forEach((k) => out.add(k));
  return out;
}

function buildRules(spec) {
  const rules = {};
  for (const [p, ops] of Object.entries(spec.paths)) {
    for (const method of ['post', 'put', 'patch']) {
      const schema = ops[method] && jsonBody(ops[method]);
      if (schema) rules[key(method, p)] = { path: p, shape: bodyShape(spec, schema) };
    }
  }
  const out = {};
  for (const [k, { path: p, shape }] of Object.entries(rules)) {
    // Read-only: the object has the key, but no write body of the same resource accepts it.
    const item = itemPath(spec, p);
    const writable = new Set();
    for (const r of Object.values(rules)) if (itemPath(spec, r.path) === item && item) allowedOf(r.shape).forEach((x) => writable.add(x));
    const readOnly = {};
    if (item && (spec.paths[item].put || spec.paths[item].patch)) {
      for (const name of sorted(readKeys(spec, item))) {
        if (writable.has(name)) continue;
        const ordering = `${p.endsWith('}') ? p.replace(/\/\{[^}]*\}$/, '') : p}/ordering`;
        readOnly[name] = name === 'index' && spec.paths[ordering]?.put ? `PUT ${ordering.replace(/^\/v\d+\//, '')}` : null;
      }
    }
    out[k] = { ...shape, ...(Object.keys(readOnly).length ? { readOnly } : {}) };
  }
  return { specVersion: spec.info.version, rules: Object.fromEntries(Object.entries(out).sort(([a], [b]) => a.localeCompare(b))) };
}

// The part of the spec that buildRules reads: the paths with a JSON write body or an item GET, and the schemas they reach.
function subsetOf(spec) {
  const strip = (x) => {
    if (Array.isArray(x)) return x.map(strip);
    if (!x || typeof x !== 'object') return x;
    return Object.fromEntries(Object.entries(x).filter(([k, v]) => !(['description', 'title'].includes(k) && typeof v === 'string') && !['example', 'examples'].includes(k)).map(([k, v]) => [k, strip(v)]));
  };
  const paths = {};
  for (const [p, ops] of Object.entries(spec.paths)) {
    const keep = {};
    for (const m of ['post', 'put', 'patch']) if (ops[m] && jsonBody(ops[m])) keep[m] = { requestBody: ops[m].requestBody };
    if (ops.get && p.endsWith('}')) keep.get = { responses: { 200: ops.get.responses?.['200'] } };
    if (Object.keys(keep).length) paths[p] = keep;
  }
  const schemas = {};
  const add = (ref) => {
    const name = ref.split('/').pop();
    if (!schemas[name]) { schemas[name] = spec.components.schemas[name]; visit(schemas[name]); }
  };
  const visit = (x) => {
    if (Array.isArray(x)) return x.forEach(visit);
    if (!x || typeof x !== 'object') return;
    for (const [k, v] of Object.entries(x)) {
      if (k === 'mapping') Object.values(v).forEach(add);
      else if (k === '$ref' && typeof v === 'string') add(v);
      else visit(v);
    }
  };
  visit(paths);
  // Only the top-level shape is read, so nested property schemas are cut to keep the fixture small.
  const slim = (s) => {
    const { properties, ...rest } = s;
    return { ...rest, ...(properties ? { properties: Object.fromEntries(Object.keys(properties).map((k) => [k, {}])) } : {}) };
  };
  return strip({
    info: { version: spec.info.version },
    paths,
    components: { schemas: Object.fromEntries(Object.entries(schemas).sort(([a], [b]) => a.localeCompare(b)).map(([n, s]) => [n, slim(s)])) },
  });
}

module.exports = { buildRules, subsetOf, RULES_FILE, SUBSET_FILE };

if (require.main === module) {
  const file = process.argv[2];
  if (!file) { console.error('usage: gen-body-rules.js <openapi.json>'); process.exit(2); }
  const spec = JSON.parse(fs.readFileSync(file, 'utf8'));
  const subset = subsetOf(spec);
  fs.mkdirSync(path.dirname(SUBSET_FILE), { recursive: true });
  fs.writeFileSync(SUBSET_FILE, `${JSON.stringify(subset, null, 1)}\n`);
  // Built from the subset, so the committed table is exactly what the drift test rebuilds.
  fs.writeFileSync(RULES_FILE, `${JSON.stringify(buildRules(subset), null, 1)}\n`);
  console.log(`wrote ${path.relative(process.cwd(), RULES_FILE)} and ${path.relative(process.cwd(), SUBSET_FILE)} for ${spec.info.version}`);
}
