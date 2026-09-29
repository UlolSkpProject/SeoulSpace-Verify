(function (global) {
  'use strict';

  function prevent(event) {
    event.preventDefault();
    event.stopPropagation();
  }

  function install() {
    window.addEventListener('contextmenu', prevent, true);
    window.addEventListener('dragstart', prevent, true);
    window.addEventListener('dragover', prevent, true);
    window.addEventListener('drop', prevent, true);
  }

  global.SeoulSpaceDialogGuard = { install: install };
}(window));
