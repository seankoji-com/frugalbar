// Exercise the shipped WebKit request offline with a fetch stub.
import assert from 'node:assert/strict';
import fs from 'node:fs';

const swift = fs.readFileSync(new URL('../Sources/QuotaBarCore/Providers/ClaudeConsoleWebSession.swift', import.meta.url), 'utf8');
const script = swift.match(/private static let get = #"""([\s\S]*?)"""#/)[1];
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor;
const run = new AsyncFunction('location', 'path', 'fetch', 'setTimeout', 'clearTimeout', script);
const origin = 'https://platform.claude.com';
const directory = '/api/organizations';
const credits = `${directory}/00000000-0000-4000-8000-000000000001/prepaid/credits`;

async function evaluate(pageOrigin, path, response) {
  const calls = [];
  let timerCleared = false;
  const fetch = async (url, options) => {
    calls.push({ url, options });
    if (response instanceof Error) throw response;
    return response;
  };
  const setTimer = (_, milliseconds) => { assert.equal(milliseconds, 7000); return 1; };
  const clearTimer = token => { assert.equal(token, 1); timerCleared = true; };
  const result = await run({origin: pageOrigin}, path, fetch, setTimer, clearTimer);
  return { body: result === 'timeout' ? result : JSON.parse(result), calls, timerCleared };
}

for (const [pageOrigin, path] of [[origin + '.example.test', credits], [origin, '//example.test'],
  [origin, credits + '?ignored=true'], [origin, credits.replace('/prepaid', '/../prepaid')],
  [origin, credits.replace(/0/g, '-')]]) {
  const rejected = await evaluate(pageOrigin, path);
  assert.deepEqual(rejected.body, {status: 0});
  assert.equal(rejected.calls.length, 0);
}

for (const path of [directory, credits]) {
  const response = {status: 200, url: origin + path, headers: new Headers(), text: async () => '{"amount":0}'};
  const read = await evaluate(origin, path, response);
  assert.deepEqual(read.body, {status: 200, retryAfter: null, body: '{"amount":0}'});
  assert.equal(read.calls.length, 1);
  const {url, options: {method, credentials, redirect, cache, headers, signal}} = read.calls[0];
  assert.equal(url.href, origin + path);
  assert.deepEqual({method, credentials, redirect, cache, headers}, {method: 'GET', credentials: 'same-origin',
    redirect: 'manual', cache: 'no-store', headers: {Accept: 'application/json'}});
  assert.ok(signal instanceof AbortSignal && read.timerCleared);
}

const redirect = await evaluate(origin, credits, {type: 'opaqueredirect'});
assert.deepEqual(redirect.body, {status: 401});
assert.equal(redirect.calls.length, 1);
assert.deepEqual((await evaluate(origin, credits, { status: 200, url: 'https://example.test' })).body, {status: 0});
const throttle = await evaluate(origin, credits, {status: 429, url: origin + credits, headers: new Headers({'Retry-After': '45'})});
assert.deepEqual(throttle.body, {status: 429, retryAfter: '45', body: ''});
const timeout = await evaluate(origin, credits, new DOMException('aborted', 'AbortError'));
assert.equal(timeout.body, 'timeout');
assert.ok(timeout.timerCleared);
assert.deepEqual((await evaluate(origin, credits, new Error('transport'))).body, {transport: true});

console.log('Claude Console WebKit request fixtures passed.');
