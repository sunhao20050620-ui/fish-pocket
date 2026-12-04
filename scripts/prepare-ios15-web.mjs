import { readdir, readFile, writeFile } from 'node:fs/promises';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const [modulePath, bundledEngine = fileURLToPath(new URL('../app/build/nodejs-project/', import.meta.url))] =
  process.argv.slice(2);
if (!modulePath) {
  throw new Error('Usage: node scripts/prepare-ios15-web.mjs <esbuild module path> [bundled engine path]');
}

const toolsModule = pathToFileURL(path.resolve(modulePath));
const { default: esbuild } = await import(toolsModule.href);
if (esbuild.version !== '0.25.12') {
  throw new Error(`Expected esbuild 0.25.12, found ${esbuild.version}`);
}

const require = createRequire(toolsModule);
const coreJS = require.resolve('core-js/package.json');
const { version } = require(coreJS);
if (version !== '3.47.0') {
  throw new Error(`Expected core-js 3.47.0, found ${version}`);
}
const coreJSLicense = await readFile(path.join(path.dirname(coreJS), 'LICENSE'), 'utf8');
const segmenterPath = fileURLToPath(new URL('../engine/runtime/intl-segmenter.mjs', import.meta.url));
const menuPositionPath = fileURLToPath(new URL('./ios15-menu-position.mjs', import.meta.url));
const thinkingStylePath = fileURLToPath(new URL('./ios15-thinking-style.mjs', import.meta.url));
const polyfills = await esbuild.build({
  stdin: {
    contents: `
      import 'core-js/modules/es.array.at.js';
      import 'core-js/modules/es.array.find-last.js';
      import 'core-js/modules/es.array.find-last-index.js';
      import 'core-js/modules/es.array.to-reversed.js';
      import 'core-js/modules/es.array.to-sorted.js';
      import 'core-js/modules/es.object.has-own.js';
      import 'core-js/modules/es.promise.with-resolvers.js';
      import 'core-js/modules/web.structured-clone.js';
      import 'core-js/modules/web.url.can-parse.js';
      import { Segmenter } from ${JSON.stringify(segmenterPath)};
      import ${JSON.stringify(menuPositionPath)};
      import ${JSON.stringify(thinkingStylePath)};

      if (!Intl.Segmenter) {
        Object.defineProperty(Intl, 'Segmenter', { value: Segmenter, configurable: true, writable: true });
      }

      if (!('reason' in AbortSignal.prototype)) {
        const reasons = new WeakMap();
        const abort = AbortController.prototype.abort;
        Object.defineProperty(AbortSignal.prototype, 'reason', {
          configurable: true,
          get() { return reasons.get(this); },
        });
        Object.defineProperty(AbortController.prototype, 'abort', {
          configurable: true,
          writable: true,
          value(reason = new DOMException('The operation was aborted.', 'AbortError')) {
            if (!this.signal.aborted) reasons.set(this.signal, reason);
            return abort.call(this);
          },
        });
      }
      if (!AbortSignal.prototype.throwIfAborted) {
        Object.defineProperty(AbortSignal.prototype, 'throwIfAborted', {
          configurable: true,
          writable: true,
          value() {
            if (this.aborted) throw this.reason;
          },
        });
      }
      if (!AbortSignal.timeout) {
        Object.defineProperty(AbortSignal, 'timeout', {
          configurable: true,
          writable: true,
          value(milliseconds) {
            const controller = new AbortController();
            setTimeout(() => controller.abort(new DOMException('The operation timed out.', 'TimeoutError')), milliseconds);
            return controller.signal;
          },
        });
      }
      if (!AbortSignal.any) {
        Object.defineProperty(AbortSignal, 'any', {
          configurable: true,
          writable: true,
          value(signals) {
            const controller = new AbortController();
            const candidates = Array.from(new Set(signals));
            const aborted = candidates.find((signal) => signal.aborted);
            if (aborted) controller.abort(aborted.reason);
            else {
              const finish = (event) => {
                for (const signal of candidates) signal.removeEventListener('abort', finish);
                controller.abort(event.target.reason);
              };
              for (const signal of candidates) signal.addEventListener('abort', finish, { once: true });
            }
            return controller.signal;
          },
        });
      }

      if (globalThis.crypto && !crypto.randomUUID) {
        Object.defineProperty(crypto, 'randomUUID', {
          configurable: true,
          writable: true,
          value: function () {
            const bytes = crypto.getRandomValues(new Uint8Array(16));
            bytes[6] = (bytes[6] & 0x0f) | 0x40;
            bytes[8] = (bytes[8] & 0x3f) | 0x80;
            const hex = Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0'));
            return [hex.slice(0, 4), hex.slice(4, 6), hex.slice(6, 8), hex.slice(8, 10), hex.slice(10)]
              .map((part) => part.join('')).join('-');
          },
        });
      }
    `,
    resolveDir: path.dirname(coreJS),
    sourcefile: 'ios15-web-compat.js',
  },
  bundle: true,
  format: 'iife',
  target: 'safari15.2',
  write: false,
  minify: true,
  banner: { js: `/*!\n${coreJSLicense}*/` },
});
await writeFile(path.join(bundledEngine, 'ios15-web-compat.js'), polyfills.outputFiles[0].contents);

const modules = path.join(bundledEngine, 'node_modules');
const frontend = path.join(modules, '@deepseek-ai', 'dsh-web-frontend', 'dist');

async function javaScriptFiles(directory, matchesName) {
  const entries = await readdir(directory, { recursive: true, withFileTypes: true });
  return entries
    .filter((entry) => entry.isFile() && matchesName.test(entry.name))
    .map((entry) => path.join(entry.parentPath, entry.name));
}

const files = (await javaScriptFiles(frontend, /\.[cm]?js$/)).map((file) => ({ file }));
if (files.length === 0) {
  throw new Error(`No packaged frontend JavaScript found in ${frontend}`);
}

// These files register browser plugins in the host's module loader. Some are served
// as individual assets and some are sent with neighboring scripts in a combo URL.
const clientFiles = await javaScriptFiles(modules, /^client(?:\.[\w-]+)*\.[cm]?js$/);
for (const file of clientFiles) {
  if ((await readFile(file, 'utf8')).includes('__ModuleLoader__')) files.push({ file, format: 'iife' });
}

// Safari 15 does not support lookbehind. esbuild converts these literals to
// RegExp constructors, which still throw on the device. Rewrite the specific
// expressions in the pinned browser clients after transpiling.
function replaceMatches(source, pattern, replacement, count, file) {
  const matches = [...source.matchAll(pattern)];
  if (matches.length !== count) {
    throw new Error(`${file}: expected ${count} matches for ${pattern}, found ${matches.length}`);
  }
  return source.replace(pattern, replacement);
}

function patchLookbehind(file, source) {
  if (/^@deepseek-ai\/dsh-web-frontend\/dist\/assets\/vendor-[^/]+\.js$/.test(file)) {
    // GFM's email autolinker checks the previous Unicode character. rereg passes
    // the original input and offset to its replacement callback.
    const emailAutolink = /(new RegExp\(")\(\?<=\^\|\\\\s\|\\\\p\{P\}\|\\\\p\{S\}\)([^"]+","gu"\)),(\w+)\]/g;
    return replaceMatches(source, emailAutolink, (_, start, pattern, autolink) =>
      start + pattern + ',(value,local,domain,match)=>'
      + '(match.index===0||/[\\s\\p{P}\\p{S}]$/u.test(match.input.slice(Math.max(0,match.index-2),match.index)))'
      + '?' + autolink + '(value,local,domain,match):false]', 1, file);
  }

  if (file === 'ds-bot/client.js') {
    // Preserve the delimiter when scaling CSS lengths. Brand patterns only use .test().
    const css = /=new RegExp\("\(\?<!\[\\\\w\.-\]\)([^"]+)","g"\),(\w+)=100,(\w+)=(\w+)=>\4\.replace\((\w+),\((\w+),(\w+)\)=>\{const (\w+)=Number\(\7\);return \8>0&&\8<\2\?([^:]+):\6\}\)/g;
    source = replaceMatches(source, css,
      (_, pattern, limit, wrapper, input, regexp, whole, number, amount, scaled) =>
        '=new RegExp("(^|[^\\\\w.-])' + pattern + '","g"),' + limit + '=100,' + wrapper + '=' + input
        + '=>' + input + '.replace(' + regexp + ',(' + whole + ',prefix,' + number + ')=>{const ' + amount
        + '=Number(' + number + ');return ' + amount + '>0&&' + amount + '<' + limit
        + '?prefix+' + scaled + ':' + whole + '})',
      1, file);
    return replaceMatches(source, /\(\?<!\[([a-z0-9-]+)\]\)/g, '(?:^|[^$1])', 22, file);
  }

  if (file === '@deepseek-ai/dsh-client-ui-goal/lib/client.js') {
    // This presence check is followed by validation of each command's boundaries.
    return replaceMatches(source, /\(\?<!\\\\S\)/g, '', 1, file);
  }

  if (/^@deepseek-ai\/dsh-client-ui-(?:reference|skill)\/lib\/client\.js$/.test(file)) {
    source = replaceMatches(source, /\(\?<!\\\\S\)/g, '', 1, file);
    const loop = /for\(let (\w+)=(\w+)\.exec\((\w+)\);\1!==null;\1=\2\.exec\(\3\)\)\{/g;
    return replaceMatches(source, loop, (header, match, regexp, input) =>
      header + 'if(' + match + '.index>0&&/\\S/u.test(' + input + '.slice(' + match + '.index-1,'
      + match + '.index))){' + regexp + '.lastIndex=' + match + '.index+1;continue;}', 1, file);
  }

  return source;
}

function patchDeepSeekLogin(file, source) {
  if (file !== '@deepseek-ai/dsh-client-ui-settings-account/lib/client.js') return source;

  // WKWebView cannot keep the browser client's preopened tab. Let the iOS
  // host open the authorization URL when the account service returns it.
  const handler = 'window.webkit?.messageHandlers?.fishPocketDeepSeekLogin';
  const navigatePopup = /this\.popup&&!this\.popup\.closed&&this\.popup\.location\.replace\(this\.destination\((\w+)\.authorizeUrl\)\)/g;
  source = replaceMatches(source, navigatePopup, 'this.openAuthorization($1.authorizeUrl)', 1, file);
  const begin = /begin\(\)\{this\.dispose\(\),this\.popup=window\.open\("about:blank","_blank"\),this\.popup&&\(this\.popup\.opener=null\)\}/g;
  return replaceMatches(source, begin, `
    begin() {
      this.dispose();
      if (typeof ${handler}?.postMessage === 'function') return;
      this.popup = window.open('about:blank', '_blank');
      if (this.popup) this.popup.opener = null;
    }
    openAuthorization(authorizeUrl) {
      const handler = ${handler};
      if (typeof handler?.postMessage === 'function') {
        try { handler.postMessage(this.destination(authorizeUrl)); } catch {}
      } else if (this.popup && !this.popup.closed) {
        this.popup.location.replace(this.destination(authorizeUrl));
      }
    }
  `, 1, file);
}

function markMenuAnchors(file, source) {
  if (!/^@deepseek-ai\/dsh-web-frontend\/dist\/assets\/index-[^/]+\.js$/.test(file)) return source;

  // WebKit drops unknown CSS properties, so expose the existing trigger keys
  // with custom properties that are also readable on iOS 15.
  const trigger = '--dsh-legacy-menu-trigger';
  const target = '--dsh-legacy-menu-target';
  source = replaceMatches(source, /style:(\w+)\?\{positionAnchor:(\w+)\}:void 0,"data-anchor-side"/g,
    (_, portal, anchor) => 'style:' + portal + '?{positionAnchor:' + anchor + ',"' + target + '":' + anchor + '}:void 0,"data-anchor-side"', 1, file);
  source = replaceMatches(source, /style:\{anchorName:(\w+===void 0\?\w+:void 0),\.\.\./g,
    (_, anchor) => 'style:{anchorName:' + anchor + ',"' + trigger + '":' + anchor + ',...', 1, file);
  source = replaceMatches(source, /(\w+)\.style\.setProperty\("anchor-name",(\w+)\),\(\)=>\{\1\.style\.setProperty\("anchor-name",(\w+),(\w+)\)\}/g,
    (_, element, anchor, previous, priority) => element + '.style.setProperty("anchor-name",' + anchor + '),'
      + element + '.style.setProperty("' + trigger + '",' + anchor + '),()=>{'
      + element + '.style.setProperty("anchor-name",' + previous + ',' + priority + ');'
      + element + '.style.removeProperty("' + trigger + '")}', 1, file);
  source = replaceMatches(source, /style:\{anchorName:(\w+\.parentAnchor)\}/g,
    (_, anchor) => 'style:{anchorName:' + anchor + ',"' + trigger + '":' + anchor + '}', 1, file);
  return replaceMatches(source, /"--dsh-submenu-parent":(\w+\.parentAnchor),/g,
    (_, anchor) => '"--dsh-submenu-parent":' + anchor + ',"' + target + '":' + anchor + ',', 1, file);
}

// Transpile each module in place so the packaged entry points and chunk links still resolve.
for (const { file, format } of files) {
  const sourcefile = path.relative(modules, file).split(path.sep).join('/');
  const source = await readFile(file, 'utf8');
  const result = await esbuild.transform(source, {
    loader: 'js',
    format,
    sourcefile,
    target: 'safari15.2',
    minify: true,
  });
  const warnings = await esbuild.formatMessages(result.warnings, { kind: 'warning' });
  for (const warning of warnings) console.warn(warning);
  const compatibleSource = patchLookbehind(sourcefile, result.code);
  await writeFile(file, markMenuAnchors(sourcefile, patchDeepSeekLogin(sourcefile, compatibleSource)));
}

console.log(`Prepared ${files.length} frontend modules for Safari 15.2.`);
