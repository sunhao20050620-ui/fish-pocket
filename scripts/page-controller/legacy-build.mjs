import { readFile } from 'node:fs/promises';
import { dirname } from 'node:path';

function insertAfter(source, marker, statement) {
  if (!source.includes(marker)) throw new Error('Review the iOS 15 PageController patch at ' + marker);
  return source.replace(marker, marker + '\n\t' + statement);
}

// The pinned library has no DOM filtering or cancellation hook at these points.
// Keep the checks inside its tree walk and after its awaited click preparation.
export function protectLegacyController() {
  return {
    name: 'dsh-legacy-browser-protection',
    setup(build) {
      build.onLoad({ filter: /[\\/]page-controller[\\/]src[\\/]dom[\\/]dom_tree[\\/]index\.js$/ }, async ({ path }) => {
        const source = await readFile(path, 'utf8');
        return {
          contents: "import { isCredentialField } from 'dsh-legacy-browser-protection';\n"
            + insertAfter(source, 'function buildDomTree(node, parentIframe = null, isParentHighlighted = false) {',
              'if (isCredentialField(node)) return null;'),
          loader: 'js',
          resolveDir: dirname(path),
        };
      });
      build.onLoad({ filter: /[\\/]page-controller[\\/]src[\\/]actions\.ts$/ }, async ({ path }) => {
        let source = await readFile(path, 'utf8');
        for (const signature of [
          'export async function clickElement(element: HTMLElement) {',
          'export async function inputTextElement(element: HTMLElement, text: string) {',
        ]) {
          source = insertAfter(source, signature, 'const action = startAction(element);');
        }
        source = insertAfter(source, 'hitTarget instanceof HTMLElement && element.contains(hitTarget) ? hitTarget : element',
          'checkAction(action, element, target);');
        source = insertAfter(source, 'await clickElement(element)', 'checkAction(action, element);');
        return {
          contents: "import { startAction, checkAction } from 'dsh-legacy-browser-protection';\n" + source,
          loader: 'ts',
          resolveDir: dirname(path),
        };
      });
    },
  };
}
