#!/usr/bin/env node
// A page of test/headers_test.dart in jsdom: what the browser never makes, one broken component among others, form fields
// named like the DOM's own properties, half an emoji, and the focus in rows that move.
//   node test/browser-fixes.mjs <page.html>
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { JSDOM, VirtualConsole } from 'jsdom';

const html = fs.readFileSync(process.argv[2], 'utf8');
const sent = [];
const uncaught = [];
const reported = [];
const consoles = new VirtualConsole();
consoles.on('jsdomError', (e) => uncaught.push(String(e.detail || e)));
const { window } = new JSDOM(html, {
  url: 'http://localhost:8080/', runScripts: 'dangerously', virtualConsole: consoles,
  beforeParse(w) {
    w.addEventListener('lyn:error', (e) => reported.push([e.detail.component, e.detail.where, String(e.detail.error)]));
    w.fetch = async (url, options = {}) => {
      sent.push(String(options.body || ''));
      const text = '{"ok":true,"result":"saved"}';
      return { ok: true, status: 200, headers: { get: () => 'application/json' }, text: async () => text, json: async () => JSON.parse(text) };
    };
  },
});
const { document } = window;
const settle = () => new Promise((done) => setTimeout(done, 30));
const $ = (selector) => document.querySelector(selector);
await settle();

// One component that throws while it starts is reported by its name; the others work
assert.deepEqual(reported, [['Broken', 'registering', 'Error: kaput']]);
$('#fine').click();
await settle();
assert.equal($('#fine').textContent, 'fine 1');

// The island with form fields named closest and parentElement started, and its text changes
$('#named').click();
await settle();
assert.equal($('#named').textContent, 'named 1');

// Rows that move keep their elements, and the focus stays where it was
const row = $('#row-c');
row.focus();
$('#go').click();
await settle();
assert.deepEqual([...document.querySelectorAll('li input')].map((el) => el.id), ['row-c', 'row-b', 'row-a']);
assert.equal(document.activeElement, row);

// Neither <script> nor <base> is made in the browser, and what they would have been is said once; the rest is there
assert.equal($('#shown').textContent, 'window.ran = true');
assert.equal(document.querySelectorAll('main script:not([type="application/json"]), base').length, 0);
assert.equal(window.ran, undefined);
assert.deepEqual(reported.slice(1).map(([name, where]) => [name, where]).sort(), [['Index', 'rendering <base>'], ['Index', 'rendering <script>']]);
assert.equal($('#object').getAttribute('data'), 'about:blank');

// Half an emoji goes out as U+FFFD, which the server can read
$('#cut').click();
await settle();
assert.equal(JSON.parse(sent.at(-1)).args[0], '\uFFFD!');
assert.deepEqual(uncaught, []);
window.close();
console.log('ok');
