// Exercise the production WebKit scripts offline. No web session or credentials.
import fs from 'node:fs';
import vm from 'node:vm';
import assert from 'node:assert/strict';

const source = fs.readFileSync(new URL('../Sources/QuotaBarCore/Providers/ClaudeMonthlyCreditSession.swift', import.meta.url), 'utf8');
const observer = source.match(/private static let observer = #"""([\s\S]*?)"""#/)[1]
  .replaceAll('__SESSION_GENERATION__', 'test-generation');
const refresh = source.match(/private static let refreshQuery = #"""([\s\S]*?)"""#/)[1];
const payload = {
  status: 'linked', monthly_credit_usd: '12.34', next_grant_at: '2027-02-15T14:49:22Z',
  granted_total_usd: '999', private_account_field: 'excluded',
};
// Every definitive account answer must carry its place in the page: the
// document and a positive whole sequence number. Compare the rest.
const timed = value => {
  if (!value || typeof value !== 'object') return value;
  if (!('signedOut' in value) && !('uuid' in value)) return value;
  assert.ok(value.at && Number.isFinite(value.at.doc) && Number.isInteger(value.at.seq) && value.at.seq > 0,
    'definitive answer without its place in the page');
  const { at, ...rest } = value;
  return rest;
};
const messages = [];
// One page: the observer and both scripts share its evidence sequence.
const window = {
  fetch: async response => response,
  webkit: { messageHandlers: { monthlyCredit: { postMessage: body => messages.push(body) } } },
};
vm.runInNewContext(observer, { window, URL });
const response = (url, ok = true) => ({
  url, ok, clone: () => ({ json: async () => payload }), headers: { get: () => '600' },
});
const endpoint = 'https://claude.ai/api/quirky-lollipop/link-state?organization_uuid=fixture&include_candidates=false';
await window.fetch(response(endpoint));
assert.equal(messages.length, 1);
assert.equal(messages[0].generation, 'test-generation');
assert.equal(JSON.parse(messages[0].payload).monthly_credit_usd, '12.34');
assert.equal('private_account_field' in JSON.parse(messages[0].payload), false);
assert.equal('granted_total_usd' in JSON.parse(messages[0].payload), false);
// The billing answer carries its place in the page's sequence.
assert.ok(Number.isFinite(Number(messages[0].doc)));
assert.equal(messages[0].seq, '1');
for (const url of [
  endpoint.replace('claude.ai', 'other.test'),
  endpoint.replace('/link-state', '/other'),
  endpoint.replace('include_candidates=false', 'include_candidates=true'),
]) await window.fetch(response(url));
assert.equal(messages.length, 1);
await window.fetch(response(endpoint, false));
assert.equal(messages[1].retryAfter, '600');
assert.deepEqual(JSON.parse(messages[1].payload), { _failed: true });
// FrugalBar's own bracketed read is not reported as the page's fetch.
await window.fetch(response(endpoint), { credentials: 'same-origin', frugalbarOwnRead: true });
assert.equal(messages.length, 2);

const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const run = new AsyncFunction('fetch', 'query', 'AbortController', 'setTimeout', 'clearTimeout', 'window', refresh);
let timer, cleared;
const setTimer = (callback, milliseconds) => {
  assert.equal(milliseconds, 4000);
  timer = callback;
  return 1;
};
const clearTimer = id => { assert.equal(id, 1); cleared = true; };
const accountUUID = '11111111-1111-4111-8111-111111111111';
const account = { uuid: accountUUID, email_address: 'private@example.test', full_name: 'Private' };
// One evaluation reads the account, then billing, then the account again.
const calls = [];
const options = [];
const stub = (billing = () => ({ ok: true, json: async () => payload }),
              who = () => ({ ok: true, status: 200, json: async () => account })) => async (url, opts) => {
  calls.push(url);
  options.push(opts);
  return url === '/api/account' ? who(calls.length) : billing();
};
const result = JSON.parse(await run(stub(), '/fixture', AbortController, setTimer, clearTimer, window));
assert.deepEqual(calls, ['/api/account', '/fixture', '/api/account']);
assert.deepEqual(timed(result.before), { uuid: accountUUID });
assert.deepEqual(timed(result.after), { uuid: accountUUID });
// Both account answers take later places in the same sequence as the billing
// answer the observer stamped above: one page, one order.
assert.equal(result.before.at.doc, Number(messages[0].doc));
assert.ok(result.before.at.seq > Number(messages[0].seq));
assert.equal(result.after.at.seq, result.before.at.seq + 1);
// The account crosses as its UUID only: no email or name.
assert.equal(JSON.stringify(result).includes('private@example.test'), false);
assert.equal(result.billing.monthly_credit_usd, '12.34');
assert.equal('private_account_field' in result.billing, false);
assert.equal('granted_total_usd' in result.billing, false);
assert.ok(options.every(o => o.credentials === 'same-origin' && o.signal.aborted === false));
assert.equal(options[1].frugalbarOwnRead, true);
timer();
assert.ok(options.every(o => o.signal.aborted === true));
assert.equal(cleared, true);
// HTTP failure never forwards an error body as entitlement data.
calls.length = 0;
const failure = JSON.parse(await run(stub(() => ({ ok: false, headers: { get: () => '600' } })),
  '/fixture', AbortController, setTimer, clearTimer, window));
assert.deepEqual(failure.billing, { _retryAfter: '600' });
// A signed-out session reports it, and a failed account read is null, never a guess.
calls.length = 0;
const signedOut = JSON.parse(await run(stub(undefined, n => n === 1
  ? { ok: false, status: 401 } : { ok: false, status: 500 }), '/fixture', AbortController, setTimer, clearTimer, window));
assert.deepEqual(timed(signedOut.before), { signedOut: true });
assert.equal(signedOut.after, null);
// A 403 is a sign-out only when claude.ai's own error says the session is not
// authenticated. A firewall page, a malformed body labelled JSON, or an
// unrelated denial is no answer.
const forbidden = body => ({ ok: false, status: 403, headers: { get: () => 'application/json' },
  json: async () => { if (body === undefined) throw new SyntaxError('malformed fixture'); return body; } });
const sessionInvalid = { type: 'error', error: { type: 'permission_error', message: 'Invalid authorization',
  details: { error_code: 'account_session_invalid' } } };
const authError = { type: 'error', error: { type: 'authentication_error', message: 'fixture' } };
const otherDenial = { type: 'error', error: { type: 'permission_error', message: 'fixture' } };
for (const [answer, expected] of [
  [forbidden(sessionInvalid), { signedOut: true }],
  [forbidden(authError), { signedOut: true }],
  [forbidden(otherDenial), null],
  [forbidden(undefined), null],
  [{ ok: false, status: 403, headers: { get: () => 'text/html' }, json: async () => { throw new SyntaxError('html'); } }, null],
]) {
  calls.length = 0;
  const bracket = JSON.parse(await run(stub(undefined, () => answer), '/fixture', AbortController, setTimer, clearTimer, window));
  assert.deepEqual(timed(bracket.before), expected);
}

// The account check run when the page never published a billing query.
const accountSource = source.match(/private static let accountQuery = #"""([\s\S]*?)"""#/)[1];
const check = new AsyncFunction('fetch', 'AbortController', 'setTimeout', 'clearTimeout', 'window', accountSource);
const checkWith = async answer => {
  const seen = [];
  cleared = false;
  const text = await check(async (url, opts) => { seen.push([url, opts]); return answer(); },
    AbortController, setTimer, clearTimer, window);
  assert.deepEqual(seen.map(([url]) => url), ['/api/account']);
  assert.equal(seen[0][1].credentials, 'same-origin');
  assert.equal(cleared, true);
  return timed(JSON.parse(text));
};
assert.deepEqual(await checkWith(() => ({ ok: false, status: 401, headers: { get: () => '' } })), { signedOut: true });
assert.deepEqual(await checkWith(() => forbidden(sessionInvalid)), { signedOut: true });
assert.deepEqual(await checkWith(() => forbidden(authError)), { signedOut: true });
assert.deepEqual(await checkWith(() => forbidden(otherDenial)), {});
assert.deepEqual(await checkWith(() => forbidden(undefined)), {});
assert.deepEqual(await checkWith(() => ({ ok: false, status: 500, headers: { get: () => '' } })), {});
assert.deepEqual(await checkWith(() => { throw new Error('offline fixture'); }), {});
const named = await checkWith(() => ({ ok: true, status: 200, json: async () => ({ account }) }));
// The account crosses as its UUID only.
assert.deepEqual(named, { uuid: accountUUID });

// Timer cleanup also runs when fetching or reading the billing body throws,
// and the failure is reported as a failed read rather than thrown.
for (const billing of [
  () => { throw new Error('offline fixture'); },
  () => ({ ok: true, json: async () => { throw new Error('invalid fixture'); } }),
]) {
  cleared = false;
  calls.length = 0;
  const thrown = JSON.parse(await run(stub(billing), '/fixture', AbortController, setTimer, clearTimer, window));
  assert.deepEqual(thrown.billing, { _failed: true });
  assert.equal(cleared, true);
}
console.log('Production WebKit scripts passed: field projection, account bracketing, origin/path filters, generation, HTTP failure, abort and cleanup');
