import assert from 'node:assert/strict';
import { File } from 'node:buffer';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';
import { runInNewContext } from 'node:vm';

const source = await readFile(new URL('../app/DshIOS15/LegacyShareComposer.js', import.meta.url), 'utf8');

function page({ limit = 20, acceptsText = true, mutableTransfer = true } = {}) {
  const state = { draft: 'Existing draft: ', files: [], session: 'initial', pastes: 0, sends: 0 };
  const origin = 'http://127.0.0.1:8080';
  let rangeAtEnd = false;
  const fileInput = {
    get files() { return this.selectedFiles; },
    set files(files) { this.selectedFiles = files; },
    disabled: false,
    dispatchEvent(event) {
      assert.equal(event.type, 'change');
      if (this.files.length <= limit) state.files.push(...this.files);
      this.selectedFiles = [];
    },
  };
  const picker = Object.assign(Object.create(fileInput), { selectedFiles: [] });
  const card = {
    closest(selector) {
      assert.equal(selector, '[data-conversation-session]');
      return { getAttribute: () => state.session };
    },
    querySelector(selector) {
      if (selector === 'input[type="file"]') return picker;
      assert.equal(selector, '[data-slot="conversation.input.attachments"] [role="group"]');
      return { children: state.files };
    },
  };
  const editor = {
    focus() { document.activeElement = this; },
    getBoundingClientRect() { return { top: 20, left: 20, bottom: 50, right: 300, width: 280, height: 30 }; },
    closest(selector) { return selector === '[data-composer-card]' ? card : null; },
    dispatchEvent(event) {
      assert.equal(event.type, 'paste');
      assert.equal(rangeAtEnd, true);
      assert.equal(typeof event.clipboardData.items[Symbol.iterator], 'function');
      ++state.pastes;
      if (!acceptsText) return true;
      state.draft += event.clipboardData.getData('text/plain');
      return false;
    },
  };
  const document = {
    activeElement: null,
    querySelectorAll: () => [editor],
    getSelection: () => ({ removeAllRanges() {}, addRange() {} }),
    createRange: () => ({
      selectNodeContents: target => assert.equal(target, editor),
      collapse: toStart => { rangeAtEnd = !toStart; },
    }),
    querySelector() { ++state.sends; throw new Error('No form or send button should be accessed'); },
  };
  class DataTransfer {
    files = [];
    text = new Map();
    items = mutableTransfer ? Object.assign([], { add: file => this.files.push(file) }) : undefined;
    setData(type, text) { this.text.set(type, text); }
    getData(type) { return this.text.get(type); }
  }
  class BrowserEvent {
    constructor(type) { this.type = type; }
  }
  const window = {};
  runInNewContext(source, {
    window, document, location: { origin }, innerWidth: 800, innerHeight: 600,
    DataTransfer, File, Event: BrowserEvent, ClipboardEvent: BrowserEvent, atob,
    setTimeout(callback, delay) { return delay < 500 ? setTimeout(callback, 0) : 0; },
    clearTimeout,
  });
  return {
    state, picker,
    call: (step, args = {}) => window.__fishPocketShareImport(step, { origin, id: 'draft', ...args }),
  };
}

test('appends plain text and URLs to an existing draft without sending', async () => {
  const { state, call } = page();
  const text = '新的文字\nhttps://example.com/share?q=%22test%22';
  assert.equal(await call('start'), 'ok');
  assert.equal(state.pastes, 0);
  assert.equal(await call('finish', { text }), 'ok');
  assert.equal(state.draft, `Existing draft: ${text}`);
  assert.equal(state.sends, 0);
  assert.equal(await call('finish', { text }), 'unavailable');
});

test('assembles an exact binary attachment and hands it to the composer file picker', async () => {
  const { state, call } = page();
  assert.equal(await call('start'), 'ok');
  assert.equal(await call('chunk', { data: 'AP8=' }), 'ok');
  assert.equal(await call('chunk', { data: 'EUQ=' }), 'ok');
  assert.equal(await call('file', { name: 'report.pdf', mediaType: 'application/pdf' }), 'ok');
  assert.equal(state.files.length, 0);
  assert.equal(await call('finish', { text: '' }), 'ok');
  assert.equal(state.files[0].name, 'report.pdf');
  assert.equal(state.files[0].type, 'application/pdf');
  assert.deepEqual([...new Uint8Array(await state.files[0].arrayBuffer())], [0, 255, 17, 68]);
  assert.equal(state.sends, 0);
});

test('imports files and text when older WebKit does not expose DataTransfer items', async () => {
  const { state, picker, call } = page({ mutableTransfer: false });
  assert.equal(await call('start'), 'ok');
  assert.equal(await call('file', { name: 'legacy.png', mediaType: 'image/png' }), 'ok');
  assert.equal(await call('finish', { text: '旧版 WebKit\nhttps://example.com/' }), 'ok');
  assert.equal(state.files[0].name, 'legacy.png');
  assert.equal(state.draft, 'Existing draft: 旧版 WebKit\nhttps://example.com/');
  assert.equal(Object.hasOwn(picker, 'files'), false);
  assert.deepEqual(picker.files, []);
});

test('leaves a draft intact if the composer refuses its attachment batch', async () => {
  const { state, call } = page({ limit: 1 });
  assert.equal(await call('start'), 'ok');
  assert.equal(await call('file', { name: 'one.png', mediaType: 'image/png' }), 'ok');
  assert.equal(await call('file', { name: 'two.png', mediaType: 'image/png' }), 'ok');
  assert.equal(await call('finish', { text: 'Keep this pending' }), 'rejected');
  assert.equal(state.files.length, 0);
  assert.equal(state.pastes, 0);
});

test('reports partial acceptance to keep just the unhandled text', async () => {
  const { state, call } = page({ acceptsText: false });
  assert.equal(await call('start'), 'ok');
  assert.equal(await call('file', { name: 'one.png', mediaType: 'image/png' }), 'ok');
  assert.equal(await call('finish', { text: 'Keep just this text pending' }), 'files');
  assert.equal(state.files.length, 1);
  assert.equal(state.sends, 0);
});

test('refuses handoff after a conversation change, on another origin or while uploads are disabled', async () => {
  const { state, picker, call } = page();
  assert.equal(await call('start', { origin: 'https://example.com' }), 'unavailable');
  assert.equal(await call('start'), 'ok');
  state.session = 'changed';
  assert.equal(await call('finish', { text: 'Do not route to the next conversation' }), 'unavailable');
  assert.equal(state.pastes, 0);
  assert.equal(await call('start'), 'ok');
  assert.equal(await call('file', { name: 'one.png', mediaType: 'image/png' }), 'ok');
  picker.disabled = true;
  assert.equal(await call('finish', { text: '' }), 'unavailable');
  assert.equal(state.files.length, 0);
});
