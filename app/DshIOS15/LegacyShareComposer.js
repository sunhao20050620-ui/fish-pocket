(function () {
  const selector = '[data-composer-input][contenteditable="true"]';
  let pending;

  function currentEditor() {
    const editors = [...document.querySelectorAll(selector)].filter(editor => {
      if (editor.closest('[inert], [hidden], [aria-hidden="true"]')) return false;
      const rect = editor.getBoundingClientRect();
      return rect.width > 0 && rect.height > 0 && rect.right > 0 && rect.bottom > 0
        && rect.left < innerWidth && rect.top < innerHeight;
    });
    return editors.find(editor => editor === document.activeElement)
      ?? (editors.length === 1 ? editors[0] : null);
  }

  function attachmentCount(card) {
    return card.querySelector('[data-slot="conversation.input.attachments"] [role="group"]')?.children.length ?? 0;
  }

  function sessionID(card) {
    return card?.closest('[data-conversation-session]')?.getAttribute('data-conversation-session');
  }

  function discard() {
    if (pending) clearTimeout(pending.timeout);
    pending = undefined;
  }

  function pasteText(editor, text) {
    if (!text) return true;
    editor.focus({ preventScroll: true });
    const selection = document.getSelection();
    const range = document.createRange();
    range.selectNodeContents(editor);
    range.collapse(false);
    if (selection) {
      selection.removeAllRanges();
      selection.addRange(range);
    }
    const transfer = new DataTransfer();
    transfer.setData('text/plain', text);
    const event = new ClipboardEvent('paste', { bubbles: true, cancelable: true, clipboardData: transfer });
    if (!event.clipboardData) Object.defineProperty(event, 'clipboardData', { value: transfer });
    // Lexical checks the clipboard items for files before reading the pasted text.
    if (!event.clipboardData.items) Object.defineProperty(event.clipboardData, 'items', { value: [] });
    return !editor.dispatchEvent(event);
  }

  window.__fishPocketShareImport = async function (step, input) {
    if (location.origin !== input.origin) return 'unavailable';
    if (step === 'start') {
      discard();
      const editor = currentEditor();
      const card = editor?.closest('[data-composer-card]');
      const session = sessionID(card);
      if (!editor || !card || !session || typeof DataTransfer !== 'function') return 'unavailable';
      pending = { editor, card, session, id: input.id, parts: [], files: [], timeout: setTimeout(discard, 120000) };
      return 'ok';
    }
    if (!pending || pending.id !== input.id) return 'unavailable';
    if (step === 'discard') {
      discard();
      return 'ok';
    }
    if (step === 'chunk') {
      const decoded = atob(input.data);
      const bytes = new Uint8Array(decoded.length);
      for (let index = 0; index < bytes.length; index += 1) bytes[index] = decoded.charCodeAt(index);
      pending.parts.push(bytes);
      return 'ok';
    }
    if (step === 'file') {
      pending.files.push(new File(pending.parts, input.name, { type: input.mediaType }));
      pending.parts = [];
      return 'ok';
    }
    if (step !== 'finish') return 'unavailable';

    const { editor, card, session, files } = pending;
    discard();
    if (editor !== currentEditor() || sessionID(card) !== session) {
      return 'unavailable';
    }
    if (files.length > 0) {
      const picker = card.querySelector('input[type="file"]');
      if (!picker || picker.disabled) return 'unavailable';
      const before = attachmentCount(card);
      const transfer = new DataTransfer();
      if (typeof transfer.items?.add === 'function') {
        for (const file of files) transfer.items.add(file);
        picker.files = transfer.files;
        picker.dispatchEvent(new Event('change', { bubbles: true }));
      } else {
        // Some WebKit 15 builds expose DataTransfer without mutable items. The composer's
        // change handler synchronously reads the iterable and then resets the input.
        Object.defineProperty(picker, 'files', { value: files, configurable: true });
        try { picker.dispatchEvent(new Event('change', { bubbles: true })); }
        finally { delete picker.files; }
      }
      // The normal intake either adds the whole batch or refuses it. Check the rendered rail
      // so a locked draft, rejected format or exceeded model limit leaves the local draft intact.
      for (let retry = 0; retry < 12 && attachmentCount(card) < before + files.length; retry += 1) {
        await new Promise(resolve => setTimeout(resolve, 40));
      }
      if (attachmentCount(card) < before + files.length) return 'rejected';
    }
    // A WebKit error after accepting the attachments must not cause a retry to add them again.
    try {
      if (editor === currentEditor() && sessionID(card) === session && pasteText(editor, input.text)) return 'ok';
    } catch (_) {
      // Keep any unhandled text in the native inbox.
    }
    return files.length > 0 ? 'files' : 'rejected';
  };
}());
