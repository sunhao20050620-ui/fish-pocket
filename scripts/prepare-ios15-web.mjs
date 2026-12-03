import { readdir, readFile, writeFile } from 'node:fs/promises';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const [modulePath, bundledEngine = fileURLToPath(new URL('../app/build/nodejs-project/', import.meta.url))] =
  process.argv.slice(2);
if (!modulePath) {
  throw new Error('Usage: node scripts/prepare-ios15-web.mjs <esbuild module path> [bundled engine path]');
}

const { default: esbuild } = await import(pathToFileURL(path.resolve(modulePath)).href);
if (esbuild.version !== '0.25.12') {
  throw new Error(`Expected esbuild 0.25.12, found ${esbuild.version}`);
}

const frontend = path.join(bundledEngine, 'node_modules', '@deepseek-ai', 'dsh-web-frontend', 'dist');
const entries = await readdir(frontend, { recursive: true, withFileTypes: true });
const files = entries
  .filter((entry) => entry.isFile() && /\.[cm]?js$/.test(entry.name))
  .map((entry) => path.join(entry.parentPath, entry.name));
if (files.length === 0) {
  throw new Error(`No packaged frontend JavaScript found in ${frontend}`);
}

// Transpile each module in place so the packaged entry points and chunk links still resolve.
for (const file of files) {
  const sourcefile = path.relative(frontend, file);
  const source = await readFile(file, 'utf8');
  const result = await esbuild.transform(source, {
    loader: 'js',
    sourcefile,
    target: 'safari15.2',
    minify: true,
  });
  const warnings = await esbuild.formatMessages(result.warnings, { kind: 'warning' });
  for (const warning of warnings) console.warn(warning);
  await writeFile(file, result.code);
}

console.log(`Prepared ${files.length} frontend modules for Safari 15.2.`);
