// A <textarea value={...}> in markup that the browser renders again, in a page as the server sent it:
// node textarea.js <page.html> <runtime/dist>
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { JSDOM, VirtualConsole } = require('jsdom');

const [file, dist] = process.argv.slice(2);
const errors = [];
const console_ = new VirtualConsole().on('jsdomError', (e) => errors.push(e)).on('error', (e) => errors.push(e));
const page = fs.readFileSync(file, 'utf8');

/** The page with its scripts run, after [before] did something to the document that the server sent. */
async function open(html = page, before = () => {}) {
  const dom = new JSDOM(html, { url: 'http://localhost/', runScripts: 'outside-only', pretendToBeVisual: true, virtualConsole: console_ });
  before(dom.window.document);
  for (const script of [...dom.window.document.querySelectorAll('script:not([type])')]) {
    const src = script.getAttribute('src');
    dom.window.eval(src ? fs.readFileSync(path.join(dist, path.basename(src.split('?')[0])), 'utf8') : script.textContent);
  }
  const settle = () => new Promise((done) => setTimeout(done, 30));
  dom.window.document.dispatchEvent(new dom.window.Event('DOMContentLoaded'));
  await settle();
  const area = (name) => dom.window.document.querySelector(`textarea.${name}`);
  return {
    area, values: () => ['value', 'lines', 'empty', 'both'].map((n) => area(n).value), form: dom.window.document.querySelector('form'),
    async click(id) { dom.window.document.getElementById(id).click(); await settle(); },
    type(name, text) { area(name).value = text; area(name).dispatchEvent(new dom.window.Event('input', { bubbles: true })); return settle(); },
  };
}

(async () => {
  const p = await open();
  const first = p.area('value');
  assert.deepEqual(p.values(), ['saved text', '\nsecond', '', 'saved text'], 'as the server sent it');
  await p.click('again');
  assert.deepEqual(p.values(), ['saved text', '\nsecond', '', 'saved text'], 'rendered again');
  assert.equal(p.area('value'), first, 'the same element');
  assert.deepEqual(['hole', 'holechild', 'own', 'yes'].map((n) => p.area(n).value), ['saved text', 'saved text', 'its own', '1']);
  assert.equal(p.area('hole').defaultValue, 'saved text', 'so a reset brings it back');
  await p.type('value', 'typed');
  assert.deepEqual([p.area('hole').value, p.area('holechild').value], ['typed', 'typed']);
  assert.deepEqual(p.values(), ['typed', '\nsecond', '', 'typed']);
  await p.click('change');
  assert.deepEqual(p.values(), ['new', 'x\r\ny'.replace('\r', ''), '', 'new'], 'changed by the page');
  p.area('value').value = 'not saved';
  p.form.reset();
  assert.equal(p.area('value').value, 'new', 'what a reset brings back');
  await p.type('own', 'typed too');
  await p.click('unset');
  assert.match(p.area('own').value, /^child \d$/, 'without a value, the children are its text again');
  await p.click('hide');
  assert.equal(p.area('value'), null);
  await p.click('hide');
  assert.deepEqual(p.values(), ['new', 'x\ny', '', 'new'], 'made in the browser');

  const typed = await open(page, (doc) => { for (const a of doc.querySelectorAll('textarea')) a.value = 'typed before'; });
  assert.deepEqual(typed.values(), Array(4).fill('typed before'), 'what a visitor typed before the scripts ran stays');
  assert.deepEqual(['hole', 'holechild'].map((n) => typed.area(n).value), Array(2).fill('typed before'), 'in a condition inside markup too');
  await typed.type('value', 'typed on');
  assert.deepEqual(['value', 'both', 'hole'].map((n) => typed.area(n).value), Array(3).fill('typed on'));
  assert.deepEqual(errors, []);
})().catch((e) => { console.error(e.stack || e); process.exit(1); });
