// What a visitor typed or chose in a served page before its scripts ran, or the browser filled in after a reload, in inputs
// inside markup that the browser renders again: node typed.js <page.html> <runtime/dist>. (lyn-php's cases, in jsdom)
'use strict';
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { JSDOM, VirtualConsole } = require('jsdom');

const [file, dist] = process.argv.slice(2);
const html = fs.readFileSync(file, 'utf8');

const SAVED = {
  text: 'saved', search: 'saved', email: 'saved@example.com', number: '5', range: '5', date: '2026-01-02',
  null: '', false: '', zero: '0', double: '5.0', hidden: 'saved',
};
const TYPED = {
  text: 'typed', search: 'typed', email: 'typed@example.com', number: '7', range: '7', date: '2026-03-04',
  null: 'typed', false: 'typed', zero: '12', double: '5.75', free: '80',
};
const BOTH = ['keep', 'copy'];

/** Opens the page; before($) is the visitor, who comes before the scripts; edit changes the state it carries. */
async function open(before = () => {}, edit = (page) => page) {
  const errors = [];
  const say = new VirtualConsole();
  for (const type of ['jsdomError', 'error', 'warn']) say.on(type, (...all) => errors.push(all.map(String).join(' ')));
  const win = new JSDOM(edit(html), { url: 'http://localhost/', runScripts: 'outside-only', pretendToBeVisual: true, virtualConsole: say }).window;
  const $ = (id) => {
    const el = win.document.getElementById(id);
    assert.ok(el, 'on the page: ' + id);
    return el;
  };
  before($);
  const all = () => [...win.document.querySelectorAll('form *')];
  const served = all();
  for (const script of [...win.document.querySelectorAll('script:not([type])')]) {
    const src = script.getAttribute('src');
    win.eval(src ? fs.readFileSync(path.join(dist, path.basename(src.split('?')[0])), 'utf8') : script.textContent);
  }
  const settle = () => new Promise((done) => setTimeout(done, 20));
  win.document.dispatchEvent(new win.Event('DOMContentLoaded'));
  await settle();
  if (edit(html) === html) all().forEach((el, i) => assert.ok(el === served[i], `the server's element stays: ${el.id || el.tagName}`));
  const S = win.document.querySelector('[data-pe-id]').__peState;
  assert.ok(S, 'the page has started');
  return { $, S, errors, win, settle };
}

const values = ($, block, of) => Object.fromEntries(Object.keys(of).map((id) => [id, $(block + '-' + id).value]));
const checks = ($, ids) => ids.filter((id) => $(id).checked);
const fire = (p, el, type) => el.dispatchEvent(new p.win.Event(type, { bubbles: true }));

function type($) {
  for (const block of BOTH) for (const [id, value] of Object.entries(TYPED)) $(block + '-' + id).value = value;
}

function choose($) {
  for (const block of BOTH) {
    $(block + '-on').checked = false;
    $(block + '-off').checked = true;
    $(block + '-c').checked = true;
  }
  $('row-2').checked = true;
  $('both-keep').checked = true;
}

const cases = {
  async untouched() {
    const p = await open();
    for (const n of [0, 1]) { // the first render, and another
      p.S.n = n;
      await p.settle();
      for (const block of BOTH) {
        assert.deepEqual(values(p.$, block, SAVED), SAVED, block);
        assert.equal(p.$(block + '-true').value, '1', 'the server writes value={true} without a text: the state counts');
        assert.deepEqual(checks(p.$, ['on', 'off', 'a', 'b', 'c'].map((id) => block + '-' + id)), [block + '-on', block + '-a']);
        assert.equal(p.$(block + '-on').value, 'saved');
        assert.deepEqual(['off', 'alone'].map((id) => p.$(block + '-' + id).value), ['', ''], 'one without a value attribute has the state\'s too');
      }
      assert.deepEqual(checks(p.$, ['row-1', 'row-2', 'row-3']), ['row-1']);
    }
    Object.assign(p.S, { text: 'new', none: 'x', pick: 'b', yes: false, zero: 2 });
    await p.settle();
    for (const block of BOTH) {
      assert.deepEqual(['text', 'null', 'false', 'hidden', 'on'].map((id) => p.$(block + '-' + id).value), ['new', 'x', '', 'new', 'new']);
      assert.deepEqual(checks(p.$, ['on', 'off', 'a', 'b', 'c'].map((id) => block + '-' + id)), [block + '-b']);
      assert.equal(p.$(block + '-true').value, '');
    }
    assert.deepEqual(checks(p.$, ['row-1', 'row-2', 'row-3']), ['row-3']);
    assert.equal(p.$('keep-text').defaultValue, 'new', 'what a form\'s reset brings back');
    return p;
  },

  // Also what a browser fills in after a reload: it sets the values the same way, without an event
  async typed() {
    const p = await open(($) => {
      type($);
      for (const block of BOTH) $(block + '-true').value = 'typed';
    });
    for (const block of BOTH) {
      assert.deepEqual(values(p.$, block, TYPED), TYPED, block + ': kept');
      assert.equal(p.$(block + '-true').value, '1', 'the server\'s markup has another value: the state counts');
      assert.equal(p.$(block + '-hidden').value, 'saved');
    }
    p.S.n = 1; // nothing told the state
    await p.settle();
    assert.deepEqual(values(p.$, 'keep', SAVED), SAVED, 'the next render shows the state');
    assert.deepEqual(values(p.$, 'copy', SAVED), SAVED);
    return p;
  },

  async reported() {
    for (const block of BOTH) {
      const p = await open(type);
      fire(p, p.$(block + '-text'), 'input'); // (typing on: the browser's event says what the input shows)
      assert.equal(p.S.text, 'typed', 'the first handler sees what was typed before');
      fire(p, p.$(block + '-number'), 'input');
      assert.equal(p.S.num, 7);
      await p.settle();
      for (const other of BOTH) {
        assert.deepEqual(['text', 'search', 'number', 'range', 'hidden'].map((id) => p.$(other + '-' + id).value), ['typed', 'typed', '7', '7', 'typed']);
      }
      assert.deepEqual(p.errors, []);
    }
    return open();
  },

  async chosen() {
    const p = await open(choose);
    const all = (block) => ['on', 'off', 'a', 'b', 'c'].map((id) => block + '-' + id);
    for (const block of BOTH) assert.deepEqual(checks(p.$, all(block)), [block + '-off', block + '-c'], 'kept');
    assert.deepEqual(checks(p.$, ['row-1', 'row-2', 'row-3']), ['row-2'], 'a group over the rows of a list');
    assert.deepEqual(checks(p.$, ['both-keep', 'both-copy']), ['both-keep'], 'a group over two blocks');
    fire(p, p.$('copy-on'), 'change');
    assert.equal(p.S.yes, false, 'the first handler sees what was chosen before');
    await p.settle();
    for (const block of BOTH) assert.deepEqual(checks(p.$, all(block)), [block + '-a'], 'the next render shows the state');
    return p;
  },

  // A page whose markup isn't of its state (one cached before a change): the state counts, whatever was typed
  async anotherState() {
    const p = await open(($) => { type($); choose($); $('copy-file').value = 'typed'; }, (page) => {
      const changes = [['id="copy-file" type="file"', 'id="copy-file" type="text"'], ['"text":"saved"', '"text":"newer"'], ['"num":5', '"num":6'], ['"none":null', '"none":"some"'], ['"zero":0', '"zero":2'], ['"yes":true', '"yes":false'], ['"no":false', '"no":true']];
      return changes.reduce((all, [from, to]) => {
        assert.equal(all.split(from).length, 2, 'once in the page: ' + from);
        return all.replace(from, to);
      }, page);
    });
    for (const block of BOTH) {
      assert.deepEqual(
        ['text', 'search', 'number', 'range', 'null', 'false', 'zero', 'true', 'hidden', 'on'].map((id) => p.$(block + '-' + id).value),
        ['newer', 'newer', '6', '6', 'some', '1', '2', '', 'newer', 'newer'], block,
      );
      assert.equal(p.$(block + '-email').value, 'typed@example.com', 'the ones of the same value keep theirs');
      assert.equal(p.$(block + '-file').value, '', 'nothing typed goes into an input of another type');
      assert.deepEqual(checks(p.$, ['on', 'off', 'left', 'alone'].map((id) => block + '-' + id)), [block + '-off']);
    }
    assert.deepEqual(checks(p.$, ['row-1', 'row-2', 'row-3']), ['row-3']);
    return p;
  },

  async anotherChoice() {
    const p = await open(($) => { for (const block of BOTH) $(block + '-c').checked = true; }, (page) => page.replace('"pick":"a"', '"pick":"b"'));
    assert.equal(p.S.pick, 'b');
    for (const block of BOTH) assert.deepEqual(checks(p.$, ['a', 'b', 'c'].map((id) => block + '-' + id)), [block + '-b'], 'one is checked: the state\'s');
    return p;
  },

  // No script can choose a file: the inputs that the server sent stay
  async chosenFile() {
    const chosen = 'C:\\fakepath\\a.txt';
    const p = await open(($) => {
      for (const block of BOTH) Object.defineProperty($(block + '-file'), 'value', { get: () => chosen, set() { throw new Error('InvalidStateError'); } });
    });
    assert.deepEqual(BOTH.map((block) => p.$(block + '-file').value), [chosen, chosen]);
    return p;
  },

  // The server writes texts next to each other as one: what follows them stays, and each changes on its own
  async mixedText() {
    const p = await open(($) => { $('mixed-in').value = 'typed'; });
    const [bold, input, text] = [p.$('bold'), p.$('mixed-in'), () => p.$('mixed').textContent];
    assert.deepEqual([text(), input.value], ['b 0 of 5!', 'typed']);
    p.S.n = 12;
    await p.settle();
    assert.equal(text(), 'b 12 of 5!');
    assert.ok(p.$('bold') === bold && p.$('mixed-in') === input);
    Object.assign(p.S, { none: '-', empty: '-', num: 6 });
    await p.settle();
    assert.equal(text(), '--b 12 of 6!-');
    const other = await open(undefined, (page) => page.replace('b</b> 0 of 5!', 'b</b><i>old</i>').replace('"none":null', '"none":"+"'));
    assert.equal(other.$('mixed').textContent, '+b 0 of 5!+', 'a page out of date');
    const older = await open(undefined, (page) => page.replace('b</b> 0 of 5!', 'b</b> 3 of 9'));
    assert.equal(older.$('mixed').textContent, 'b 0 of 5!');
    return p;
  },
};

(async () => {
  for (const [name, run] of Object.entries(cases)) {
    try {
      assert.deepEqual((await run()).errors, []);
    } catch (e) {
      throw new Error(`${name}: ${e.stack || e}`);
    }
  }
  process.exit(0);
})().catch((e) => { console.error(e.message); process.exit(1); });
