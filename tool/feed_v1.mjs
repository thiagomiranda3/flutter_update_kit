// Independent, deliberately narrow v1 Linux installer reader. Standard Node
// modules only. No network requests, artifact execution, or private key files.
import { createHash, createPublicKey, generateKeyPairSync, sign, verify } from 'node:crypto';
import { readFileSync, writeFileSync } from 'node:fs';
import { strict as assert } from 'node:assert';

const corpus = new URL('../test/fixtures/feed-v1.json', import.meta.url);
const prefix = Buffer.from('flutter_update_kit/v1\0');
const utf8 = new TextDecoder('utf-8', {fatal:true});
function bytes(encoded) {
  assert.equal(typeof encoded, 'string');
  const value = Buffer.from(encoded, 'base64');
  assert.equal(value.toString('base64'), encoded);
  return value;
}

function read(wire, publicKey) {
  assert(Buffer.byteLength(wire) <= 131072);
  const envelope = JSON.parse(wire);
  const payload = bytes(envelope.data);
  const signature = bytes(envelope.signature);
  const rawKey = bytes(publicKey);
  assert.equal(rawKey.length, 32);
  assert.equal(signature.length, 64);
  const key = createPublicKey({
    format: 'jwk', key: {kty:'OKP', crv:'Ed25519', x:rawKey.toString('base64url')},
  });
  assert(verify(null, Buffer.concat([prefix, payload]), key, signature));
  const f = JSON.parse(utf8.decode(payload));
  if ('requiredFeatures' in f) assert.deepEqual(f.requiredFeatures, []);
  assert.equal(f.app, 'demo');
  assert.equal(f.target, 'linux-x64');
  assert.equal(f.channel, 'stable');
  assert.equal(f.sparkle, false);
  assert.equal(typeof f.notes, 'string');
  const version = v => typeof v === 'string' && /^\d+\.\d+\.\d+$/.test(v);
  assert(version(f.version));
  assert(Number.isInteger(f.rollout) && f.rollout >= 0 && f.rollout <= 100);
  if (f.mandatory != null) assert.equal(typeof f.mandatory, 'boolean');
  if (f.mandatory) assert.equal(f.rollout, 100);
  const sequence = f.sequence ?? 0;
  assert(Number.isSafeInteger(sequence) && sequence >= 0);
  const withdrawn = f.revoked ?? [];
  assert(Array.isArray(withdrawn) && withdrawn.every(version));
  if (withdrawn.length) assert(sequence > 0);
  // Only implements a full or fixed-block installer without a deadline.
  for (const name of ['module','aot','mandatoryAfter','baseline','abi']) {
    assert(f[name] == null);
  }
  const a = f.installer;
  assert(typeof a.name === 'string' && a.name.length <= 180 &&
    /^[A-Za-z0-9][A-Za-z0-9._+-]*\.(AppImage|deb|rpm)$/.test(a.name));
  assert(Number.isInteger(a.size) && a.size >= 1 && a.size <= 2147483648);
  const digest = h => typeof h === 'string' && /^[a-f0-9]{64}$/.test(h);
  assert(digest(a.sha256));
  assert(a.fastcdc1 == null);
  const blocks = a.blocks ?? [];
  assert(Array.isArray(blocks) && blocks.every(digest));
  if (blocks.length) assert.equal(blocks.length, Math.ceil(a.size / 2097152));
  return f;
}

// Regenerate a complete disposable corpus with a fresh key. Never save the
// private key or use these example payloads in an actual application.
function generate() {
  const {publicKey, privateKey} = generateKeyPairSync('ed25519');
  const sha256 = createHash('sha256').update('sample').digest('hex');
  const installer = {name:'demo.AppImage', size:6, sha256};
  const defaults = {app:'demo', target:'linux-x64', channel:'stable',
    version:'2.0.0', notes:'revisão ✓', rollout:100, sparkle:false, installer};
  const cases = [];
  function add(name, changes, accept, legacy = accept, domain = prefix) {
    // Preserve noncanonical whitespace to test exact-octet verification.
    const data = Buffer.from(JSON.stringify({...defaults, ...changes}, null, 1));
    const signature = sign(null, Buffer.concat([domain, data]), privateKey);
    const wire = JSON.stringify({data:data.toString('base64'),signature:signature.toString('base64')});
    cases.push({name, accept, legacy, wire});
  }
  add('legacy', {}, true);
  add('optional', {sequence:3, futureHint:42, requiredFeatures:[]}, true);
  add('fixed-block', {sequence:4, installer:{...installer, blocks:[sha256]}}, true);
  add('withdrawal', {sequence:5, rollout:0, revoked:['2.0.0']}, true);
  add('unknown-required', {requiredFeatures:['unsupported']}, false, true);
  add('malformed-required', {requiredFeatures:'unsupported'}, false, true);
  add('new-domain', {requiredFeatures:['unsupported']}, false, false, Buffer.from('flutter_update_kit/v2\0'));
  add('path-escape', {installer:{...installer,name:'../demo.AppImage'}}, false);
  add('wrong-format', {installer:{...installer,name:'demo.exe'}}, false);
  add('wrong-digest-shape', {installer:{...installer,sha256:'a'}}, false);
  add('wrong-block-count', {installer:{...installer,blocks:[sha256,sha256]}}, false);
  add('unversioned-withdrawal', {revoked:['2.0.0']}, false);
  add('mandatory-pause', {mandatory:true,rollout:0}, false);
  add('negative-sequence', {sequence:-1}, false);
  const altered = JSON.parse(cases[0].wire);
  altered.data = Buffer.concat([bytes(altered.data), Buffer.from(' ')]).toString('base64');
  cases.push({name:'appended-space',accept:false,legacy:false,wire:JSON.stringify(altered)});
  const key = publicKey.export({format:'jwk'});
  return {publicKey:Buffer.from(key.x,'base64url').toString('base64'),cases};
}

if (process.argv[2] === '--regenerate') {
  writeFileSync(corpus, JSON.stringify(generate(), null, 2) + '\n');
}
const fixture = JSON.parse(readFileSync(corpus, 'utf8'));
for (const item of fixture.cases) {
  let accepted = false;
  try {
    read(item.wire, fixture.publicKey);
    accepted = true;
  } catch (error) {
    if (item.accept) throw error;
  }
  assert.equal(accepted, item.accept, item.name);
}
console.log('Node verified ' + fixture.cases.length + ' signed feed cases');
