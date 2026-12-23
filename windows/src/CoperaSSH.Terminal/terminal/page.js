"use strict";
// The page side of TerminalBridge.cs. Messages are objects with a type in "t"; both files must change together.
(() => {
  const host = window.chrome.webview;
  const post = (t, more) => host.postMessage({ t, ...more });
  const element = document.getElementById("terminal");
  const maxClipboard = 1024 * 1024;
  let term = null;
  let fit = null;
  let shortcuts = new Set();
  let flashOnBell = false;

  const bytes = base64 => Uint8Array.from(atob(base64), character => character.charCodeAt(0));

  const settings = options => ({
    cursorBlink: options.cursorBlink,
    cursorStyle: options.cursorStyle,
    fontFamily: JSON.stringify(options.fontName) + ', "Cascadia Mono", Consolas, monospace',
    fontSize: options.fontSize,
    scrollback: options.scrollback,
    theme: options.theme,
  });

  function apply(options) {
    shortcuts = new Set(options.shortcuts);
    flashOnBell = options.flashOnBell;
    document.body.style.background = options.theme.background;
    if (term) {
      Object.assign(term.options, settings(options));
      fit.fit();
    } else {
      open(options);
    }
  }

  function open(options) {
    // A link opens with Ctrl+click, and only through the host. Without a handler, xterm.js opens OSC 8 links itself.
    const activate = (event, uri) => {
      if (event.ctrlKey) {
        post("link", { d: uri });
      }
    };
    term = new Terminal({ ...settings(options), allowProposedApi: true, linkHandler: { activate } });
    fit = new FitAddon.FitAddon();
    term.loadAddon(fit);
    term.loadAddon(new Unicode11Addon.Unicode11Addon());
    term.unicode.activeVersion = "11";
    term.loadAddon(new WebLinksAddon.WebLinksAddon(activate));
    term.open(element);
    useGpu();
    fit.fit();

    let half = ""; // injected emoji arrive as two lone surrogates, which JSON readers reject
    term.onData(data => {
      const text = half + data;
      half = /[\uD800-\uDBFF]$/.test(text) ? text.slice(-1) : "";
      if (text.length > half.length) {
        post("in", { d: half ? text.slice(0, -1) : text });
      }
    });
    term.onBinary(data => post("bin", { d: btoa(data) }));
    term.onResize(({ cols, rows }) => post("size", { cols, rows }));
    term.onTitleChange(title => post("title", { d: title }));
    term.onBell(bell);
    term.parser.registerOscHandler(52, setClipboard);
    term.attachCustomKeyEventHandler(onKey);
    new ResizeObserver(() => fit.fit()).observe(element);
    post("ready", { cols: term.cols, rows: term.rows });
  }

  function useGpu() {
    try {
      const gpu = new WebglAddon.WebglAddon();
      gpu.onContextLoss(() => gpu.dispose()); // xterm.js goes back to its DOM renderer
      term.loadAddon(gpu);
    } catch (error) {
      post("log", { d: "No WebGL, using the DOM renderer: " + error.message });
    }
  }

  function bell() {
    post("bell");
    if (flashOnBell) {
      document.body.classList.add("bell");
      setTimeout(() => document.body.classList.remove("bell"), 100);
    }
  }

  // OSC 52: a program sets the clipboard. Reading it ("?") is never answered.
  function setClipboard(data) {
    const content = data.slice(data.indexOf(";") + 1);
    if (content !== "?" && content.length <= maxClipboard) {
      try {
        post("copy", { d: new TextDecoder().decode(bytes(content)) });
      } catch {
        // not base64
      }
    }
    return true;
  }

  function copySelection() {
    if (term.hasSelection()) {
      post("copy", { d: term.getSelection() });
      term.clearSelection();
    }
  }

  function keyName(event) {
    const digit = /^Digit([0-9])$/.exec(event.code); // with Shift, event.key would be a sign
    const key = digit ? digit[1] : event.key.toLowerCase();
    return (event.ctrlKey ? "ctrl+" : "") + (event.altKey ? "alt+" : "") + (event.shiftKey ? "shift+" : "") + key;
  }

  // Returns false for keys the terminal must not see.
  function onKey(event) {
    if (event.keyCode === 231) {
      return event.type !== "keydown"; // injected text: here event.key repeats the first character, keypress has the right one
    }
    if (event.getModifierState("AltGraph")) {
      return true; // AltGr looks like Ctrl+Alt but types a character
    }
    const key = keyName(event);
    let action = null;
    if (shortcuts.has(key)) {
      action = () => post("key", { d: key });
    } else if (key === "ctrl+shift+c" || key === "ctrl+insert" || (key === "ctrl+c" && term.hasSelection())) {
      action = copySelection;
    } else if (key === "ctrl+v" || key === "ctrl+shift+v" || key === "shift+insert") {
      action = () => post("paste");
    }
    if (!action) {
      return true;
    }
    if (event.type === "keydown") {
      action();
    }
    event.preventDefault();
    return false;
  }

  // Another session follows. The text on the screen moves to the scrollback: a Windows server begins by clearing the screen.
  // What the last session left on ends: a cut sequence, alternate screen, mouse reports, bracketed paste, hidden cursor, colours.
  function next() {
    const buffer = term.buffer.normal;
    let used = term.rows;
    while (used > 0 && !buffer.getLine(buffer.baseY + used - 1)?.translateToString(true)) {
      used--;
    }
    // Only when it is on: 1049 also moves the cursor to where it was saved, or to the top.
    const leave = term.buffer.active.type === "alternate" ? "\x1b[?1049l" : "";
    const reset = "\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1006l\x1b[?2004l\x1b[!p\x1b[?25h\x1b[0m";
    term.write("\x18" + leave + reset + "\x1b[" + term.rows + ";1H" + "\n".repeat(used) + "\x1b[H");
  }

  const commands = {
    options: message => apply(message),
    out: message => term.write(bytes(message.d), () => post("ack", { n: message.n })), // the answer is what bounds the queue
    next,
    paste: message => term.paste(message.d),
    focus: () => term.focus(),
    copy: copySelection,
    selectAll: () => term.selectAll(),
    clear: () => term.clear(),
  };

  host.addEventListener("message", event => {
    const command = commands[event.data.t];
    if (command && (term || event.data.t === "options")) {
      command(event.data);
    }
  });

  document.addEventListener("contextmenu", event => {
    event.preventDefault();
    if (term) {
      post("menu", { x: event.clientX, y: event.clientY, selection: term.hasSelection() });
    }
  });

  document.fonts.ready.then(() => post("hello"));
})();
