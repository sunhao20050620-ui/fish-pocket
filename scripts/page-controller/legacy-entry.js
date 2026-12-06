import { PageController } from 'page-controller';
import { cleanUpHighlights } from 'page-controller-dom';
import { cancelActions, containsCredentialFields } from 'dsh-legacy-browser-protection';

// The legacy browser UI and takeover controls are native.
const controller = new PageController();

function clearIndex() {
  cancelActions();
  controller.dispose();
}

async function read() {
  try {
    return await controller.getBrowserState();
  } finally {
    cleanUpHighlights();
  }
}

addEventListener('pointerdown', (event) => {
  if (!event.isTrusted) return;
  clearIndex();
  globalThis.webkit?.messageHandlers?.dshPointer?.postMessage({ kind: 'takeover' });
}, true);

globalThis.__dshBrowser = Object.freeze({
  read,
  click: (index) => controller.clickElement(index),
  type: (index, text) => controller.inputText(index, text),
  scroll: (down, pages, pixels, index) => controller.scroll({ down, numPages: pages, pixels, index }),
  indexed: () => controller.selectorMap.size > 0,
  clearIndex,
  containsCredentialFields,
});
