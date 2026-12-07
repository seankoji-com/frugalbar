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
const messages = [];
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
const run = new AsyncFunction('fetch', 'query', 'AbortController', 'setTimeout', 'clearTimeout', refresh);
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
const result = JSON.parse(await run(stub(), '/fixture', AbortController, setTimer, clearTimer));
assert.deepEqual(calls, ['/api/account', '/fixture', '/api/account']);
assert.deepEqual(result.before, { uuid: accountUUID });
assert.deepEqual(result.after, { uuid: accountUUID });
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
  '/fixture', AbortController, setTimer, clearTimer));
assert.deepEqual(failure.billing, { _retryAfter: '600' });
// A signed-out session reports it, and a failed account read is null, never a guess.
calls.length = 0;
const signedOut = JSON.parse(await run(stub(undefined, n => n === 1
  ? { ok: false, status: 401 } : { ok: false, status: 500 }), '/fixture', AbortController, setTimer, clearTimer));
assert.deepEqual(signedOut.before, { signedOut: true });
assert.equal(signedOut.after, null);
// A 403 is a sign-out only when it is claude.ai's JSON error; a firewall's
// HTML page is no answer.
const forbidden = type => ({ ok: false, status: 403, headers: { get: () => type } });
calls.length = 0;
const jsonForbidden = JSON.parse(await run(stub(undefined, () => forbidden('application/json')),
  '/fixture', AbortController, setTimer, clearTimer));
assert.deepEqual(jsonForbidden.before, { signedOut: true });
calls.length = 0;
const htmlForbidden = JSON.parse(await run(stub(undefined, () => forbidden('text/html')),
  '/fixture', AbortController, setTimer, clearTimer));
assert.equal(htmlForbidden.before, null);

// The account check run when the page never published a billing query.
const accountSource = source.match(/private static let accountQuery = #"""([\s\S]*?)"""#/)[1];
const check = new AsyncFunction('fetch', 'AbortController', 'setTimeout', 'clearTimeout', accountSource);
const checkWith = async answer => {
  const seen = [];
  cleared = false;
  const text = await check(async (url, opts) => { seen.push([url, opts]); return answer(); },
    AbortController, setTimer, clearTimer);
  assert.deepEqual(seen.map(([url]) => url), ['/api/account']);
  assert.equal(seen[0][1].credentials, 'same-origin');
  assert.equal(cleared, true);
  return JSON.parse(text);
};
assert.deepEqual(await checkWith(() => ({ ok: false, status: 401, headers: { get: () => '' } })), { signedOut: true });
assert.deepEqual(await checkWith(() => forbidden('application/json; charset=utf-8')), { signedOut: true });
assert.deepEqual(await checkWith(() => forbidden('text/html')), {});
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
  const thrown = JSON.parse(await run(stub(billing), '/fixture', AbortController, setTimer, clearTimer));
  assert.deepEqual(thrown.billing, { _failed: true });
  assert.equal(cleared, true);
}
console.log('Production WebKit scripts passed: field projection, account bracketing, origin/path filters, generation, HTTP failure, abort and cleanup');
