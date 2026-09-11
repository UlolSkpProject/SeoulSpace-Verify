(function (global) {
  'use strict';

  function prevent(event) {
    event.preventDefault();
    event.stopPropagation();
  }

  function isExternalFileDrag(event) {
    var transfer = event.dataTransfer;
    if (!transfer) return false;
    if (transfer.files && transfer.files.length > 0) return true;

    return Array.prototype.indexOf.call(transfer.types || [], 'Files') !== -1;
  }

  function preventExternalFileDrop(event) {
    if (!isExternalFileDrag(event)) return;

    prevent(event);
    if (event.type === 'dragover' && event.dataTransfer) {
      event.dataTransfer.dropEffect = 'none';
    }
  }

  function restrictElementDrag(event) {
    var target = event.target instanceof Element ? event.target : null;
    var allowed = target ? target.closest('[data-allow-drag="true"]') : null;
    if (!allowed) {
      prevent(event);
      return;
    }

    var text = allowed.getAttribute('data-drag-text') || allowed.textContent.trim();
    if (!text) {
      prevent(event);
      return;
    }

    if (event.dataTransfer) {
      event.dataTransfer.effectAllowed = 'copy';
      event.dataTransfer.setData('text/plain', text);
    }
  }

  function install() {
    window.addEventListener('contextmenu', prevent, true);
    window.addEventListener('dragstart', restrictElementDrag, true);
    window.addEventListener('dragover', preventExternalFileDrop, true);
    window.addEventListener('drop', preventExternalFileDrop, true);
  }

  global.SeoulSpaceDialogGuard = { install: install };
}(window));
