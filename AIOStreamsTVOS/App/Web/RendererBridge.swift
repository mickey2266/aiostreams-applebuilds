import Foundation

/**
 * The bridge between the page in AIOStreams' renderer and the app: `window.aiostreamsApp`, protocol 2,
 * with the Apple TV app's facts (its player, torrents and usenet, the clock, the device), and
 * `renderer: { active: true }`, which has the page lay itself out for the renderer's keyboard.
 *
 * Page to app: the renderer's port, `window.aiostreamsRendererPort.postMessage(json)`. App to page: the
 * port's messages, each a message for the page, or `{"__aioEval": script}`, which the app runs in the
 * page (`RendererPage.evaluate`).
 *
 * Beside the facts it keeps the app's copy of the page's storage (WebStorage), the update notice
 * setting, the player's picture-in-picture button and `hello`, as the WebKit builds' bridge did.
 */
enum RendererBridge {
    /// The address the page believes it was loaded from: the renderer reads anything under it from the web build.
    static let address = "https://aiostreams.localhost/index.html"
    /// The same with custom CSS off for the visit: the web app reads `?safe` as it starts (CustomCSS).
    static let addressWithoutCSS = address + "?safe"
    /// The name on `window` of the renderer's port to the app.
    static let port = "aiostreamsRendererPort"
    /// The page's origin, which the app's copy of its storage (WebStorage) is kept under.
    static let origin = "https://aiostreams.localhost"

    /// `storage` is the app's copy of localStorage by origin, as JSON; `load` the page load whose
    /// storage writes it takes (WebStorage's `begin`), sent with each. With `replace`, the copy's values go
    /// over the page's own, as on the launch that takes in the WebKit builds' copy (`WebStorage.adopt`).
    static func make(version: String, device: String, deviceId: String, hours24: Bool, storage: String,
                     load: String, replace: Bool) -> String {
        template
            .replacingOccurrences(of: "__PORT__", with: literal(port))
            .replacingOccurrences(of: "__VERSION__", with: literal(version))
            .replacingOccurrences(of: "__DEVICE__", with: literal(device))
            .replacingOccurrences(of: "__DEVICE_ID__", with: literal(deviceId))
            .replacingOccurrences(of: "__HOURS24__", with: hours24 ? "true" : "false")
            .replacingOccurrences(of: "__STORAGE_REPLACE__", with: replace ? "true" : "false")
            .replacingOccurrences(of: "__STORAGE_LOAD__", with: literal(load))
            .replacingOccurrences(of: "__ORIGIN__", with: literal(origin))
            // Last, as the copy can hold any of the names above.
            .replacingOccurrences(of: "__STORAGE__", with: storage)
    }

    private static func literal(_ text: String) -> String {
        JSON.string([text]).map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    private static let template = #"""
(function () {
  if (window.aiostreamsApp) return;
  var port = window[__PORT__];
  if (!port) return;
  var listeners = new Set();
  function post(message) {
    try {
      port.postMessage(JSON.stringify(message));
    } catch (error) {
      console.error(error);
    }
  }

  /*
   * A `player-frame` is in the page's pixels: the page's width in the same measure goes with it, and the
   * app maps the frame by its page view's width over this (VideoStage). A load is held to the end of its
   * turn, with whatever follows it in that turn, in order, and goes out marked `framed` when the page has
   * a frame set by then: the app keeps the TV's mode for it rather than blanking to match a muted preview.
   */
  var framed = false;
  var heldMessages = null;
  function flush() {
    var messages = heldMessages;
    heldMessages = null;
    if (framed) messages[0] = Object.assign({}, messages[0], { framed: true });
    messages.forEach(post);
  }
  function send(message) {
    if (message && message.type === 'player-frame') {
      framed = !!message.frame;
      if (message.frame) message = Object.assign({}, message, { pageWidth: window.innerWidth });
    }
    if (heldMessages) return void heldMessages.push(message);
    if (message && message.type === 'player-load') {
      heldMessages = [message];
      Promise.resolve().then(flush);
      return;
    }
    post(message);
  }

  // The app's messages for the page.
  Object.defineProperty(window, '__aioReceive', {
    value: function (message) {
      listeners.forEach(function (listener) {
        try {
          listener(message);
        } catch (error) {
          console.error(error);
        }
      });
    },
  });

  port.addEventListener('message', function (event) {
    var message;
    try {
      message = JSON.parse(event.data);
    } catch (error) {
      return;
    }
    // A call into the page from the app (`RendererPage.evaluate`).
    if (message && typeof message.__aioEval === 'string') {
      try {
        (0, eval)(message.__aioEval);
      } catch (error) {
        console.error(error);
      }
      return;
    }
    window.__aioReceive(message);
  });

  /*
   * tvOS can empty the app's Caches, where the renderer keeps the page's storage, and with it the page's
   * sign-in. The app keeps a copy of localStorage, puts back what is missing as the page starts, and hears
   * of every change.
   */
  // The app's own name for the page's origin, whatever the renderer reports.
  var origin = __ORIGIN__;
  try {
    var saved = (__STORAGE__ || {})[origin];
    var replace = __STORAGE_REPLACE__;
    var restored = 0;
    if (saved && typeof saved === 'object') {
      Object.keys(saved).forEach(function (key) {
        var value = saved[key];
        if (typeof value !== 'string') return;
        if (!replace && localStorage.getItem(key) !== null) return;
        localStorage.setItem(key, value);
        restored++;
      });
    }
    post({ type: 'tvos-storage-restored', count: restored, replace: replace });
  } catch (error) {
    post({ type: 'tvos-storage-restored', error: String(error) });
  }

  var UPDATE_NOTICE = 'aiostreams-web-app-update-notice';
  var toldNotice = null;
  // Settings > About > Update notices, which the app's notice of a newer release follows. The page keeps
  // it as JSON, absent while on.
  function tellNotice() {
    var on = true;
    try {
      on = JSON.parse(localStorage.getItem(UPDATE_NOTICE) || 'true') !== false;
    } catch (error) {}
    if (on === toldNotice) return;
    toldNotice = on;
    post({ type: 'tvos-update-notice', on: on });
  }

  try {
    var proto = Storage.prototype;
    var setItem = proto.setItem;
    var removeItem = proto.removeItem;
    var clear = proto.clear;
    /*
     * The renderer's localStorage is a Proxy whose methods are bound to the Storage inside it, so `this` in
     * them is that Storage, never `window.localStorage`. A method of our own, called through the Proxy, hands
     * back the Storage inside, to tell localStorage's writes from sessionStorage's.
     */
    var inner = null;
    try {
      proto.__aioSelf = function () {
        return this;
      };
      inner = window.localStorage.__aioSelf();
    } catch (error) {
    } finally {
      try {
        delete proto.__aioSelf;
      } catch (error) {}
    }
    var local = function (store) {
      try {
        return store === window.localStorage || (inner !== null && store === inner);
      } catch (error) {
        return false;
      }
    };
    // This load's id, without which the app takes none of these: through a reset of the app's data, the
    // page still writes.
    var load = __STORAGE_LOAD__;
    proto.setItem = function (key, value) {
      setItem.call(this, key, value);
      if (!local(this)) return;
      post({ type: 'tvos-storage', origin: origin, load: load, key: String(key), value: String(value) });
      if (String(key) === UPDATE_NOTICE) tellNotice();
    };
    proto.removeItem = function (key) {
      removeItem.call(this, key);
      if (!local(this)) return;
      post({ type: 'tvos-storage', origin: origin, load: load, key: String(key), value: null });
      if (String(key) === UPDATE_NOTICE) tellNotice();
    };
    proto.clear = function () {
      clear.call(this);
      if (!local(this)) return;
      post({ type: 'tvos-storage', origin: origin, load: load, clear: true });
      tellNotice();
    };
    // Once the page has started, all it holds, which brings the app's copy up to it (WebStorage's `snapshot`).
    setTimeout(function () {
      try {
        var all = {};
        for (var i = 0; i < localStorage.length; i++) {
          var key = localStorage.key(i);
          if (key === null) continue;
          var value = localStorage.getItem(key);
          if (value !== null) all[key] = value;
        }
        post({ type: 'tvos-storage', origin: origin, load: load, snapshot: all });
      } catch (error) {}
    }, 5000);
  } catch (error) {}
  try {
    tellNotice();
  } catch (error) {}

  window.aiostreamsApp = Object.freeze({
    protocol: 2,
    version: __VERSION__,
    platform: 'android',
    tv: true,
    voice: false,
    gamepadButtons: true,
    pip: true,
    miniPlayer: true,
    appleTv: true,
    // Shown by AIOStreams' renderer: the page opens the renderer's keyboard on OK.
    renderer: { active: true, choice: false },
    player: {
      features: [
        'audio',
        'chapters',
        'stats',
        'headers',
        'upscaling',
        'anyFormat',
        'pictureInPicture',
        'miniPlayer',
        'skips',
        'controlsShown',
      ],
      options: [
        'hardware-decoding',
        'dolby-vision',
        'audio-channels',
        'dialogue-boost',
        'night-mode',
        'audio-delay',
        'hdr-subtitle-brightness',
      ],
    },
    torrents: true,
    usenet: true,
    hours24: __HOURS24__,
    device: __DEVICE__,
    deviceId: __DEVICE_ID__,
    send: send,
    subscribe: function (listener) {
      listeners.add(listener);
      return function () {
        listeners.delete(listener);
      };
    },
  });

  /*
   * A picture-in-picture button in the player's bottom bar, after the page's own buttons. The page has
   * none for the apps (Android enters it on leaving the app, which tvOS doesn't allow), so the app adds
   * one while a video plays and the page's Picture-in-picture setting is on (`__aioTV.pip`). It takes
   * the look of the page's buttons, and the page's focus reaches it as any button. React leaves a node
   * it didn't make alone; when it builds the bar again, the button goes back in.
   */
  var PIP_ICON =
    '<svg xmlns="http://www.w3.org/2000/svg" width="1em" height="1em" viewBox="0 0 24 24" fill="none" ' +
    'stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">' +
    '<path d="M21 9V6a2 2 0 0 0-2-2H4a2 2 0 0 0-2 2v10c0 1.1.9 2 2 2h4"/>' +
    '<rect width="10" height="7" x="12" y="13" rx="2"/></svg>';
  // The button's name in the page's language, as the web app's own catalogs word it.
  var PIP_NAMES = {
    'en-GB': 'Picture in picture', ar: 'صورة داخل صورة', ca: "Imatge dins d'imatge", de: 'Bild-in-Bild',
    el: 'Εικόνα μέσα σε εικόνα', es: 'Imagen en imagen', fi: 'Kuva kuvassa', fr: "Image dans l'image",
    he: 'תמונה בתוך תמונה', id: 'Picture-in-picture', it: 'Picture-in-picture', ms: 'Gambar dalam gambar', nb: 'Bilde-i-bilde',
    nl: 'Beeld-in-beeld', pl: 'Obraz w obrazie', pt: 'Imagem na imagem', 'pt-BR': 'Picture-in-picture',
    ro: 'Imagine în imagine', ru: 'Картинка в картинке', sl: 'Slika v sliki', sv: 'Bild-i-bild',
    tr: 'Resim içinde resim', 'zh-Hans': '画中画',
  };
  function pipName() {
    var lang = document.documentElement.lang || 'en-GB';
    if (PIP_NAMES[lang]) return PIP_NAMES[lang];
    var base = lang.split('-')[0].toLowerCase();
    var same = Object.keys(PIP_NAMES).find(function (key) {
      return key.split('-')[0].toLowerCase() === base;
    });
    return PIP_NAMES[same || 'en-GB'];
  }
  var pipOffered = false;
  var pipButton = null;
  var pipQueued = false;
  var pipObserver = null;
  function placePip() {
    pipQueued = false;
    if (!pipOffered) {
      if (pipButton) pipButton.remove();
      return;
    }
    // The bar's last row holds play, the skips and the option buttons.
    var bar = document.querySelector('[data-ui=player-bottom-bar]');
    var row = bar && bar.lastElementChild;
    var like = row && row.querySelector('[data-ui=player-button]');
    if (!row || !like || (pipButton && pipButton.parentElement === row)) return;
    // A fresh button for each bar: one taken off the page went with its bar.
    if (pipButton && !pipButton.isConnected) pipButton = null;
    if (!pipButton) {
      pipButton = document.createElement('button');
      pipButton.type = 'button';
      pipButton.dataset.ui = 'player-button';
      pipButton.dataset.name = 'tvos-pip';
      pipButton.innerHTML = PIP_ICON;
      pipButton.addEventListener('click', function () {
        post({ type: 'tvos-pip' });
      });
    }
    pipButton.className = like.className;
    pipButton.setAttribute('aria-label', pipName());
    pipButton.title = pipName();
    row.appendChild(pipButton);
  }
  function queuePip() {
    if (pipQueued) return;
    pipQueued = true;
    requestAnimationFrame(placePip);
  }
  // Watched only while the button is offered (a video playing), not for every row the catalog mounts.
  function watchPip(on) {
    try {
      if (on && !pipObserver) {
        pipObserver = new MutationObserver(function () {
          if (pipOffered && !(pipButton && pipButton.isConnected)) queuePip();
        });
        pipObserver.observe(document.documentElement, { childList: true, subtree: true });
      } else if (!on && pipObserver) {
        pipObserver.disconnect();
        pipObserver = null;
      }
    } catch (error) {}
  }
  /*
   * The remote's extras over upstream's own TV navigation, from the WebKit app's bridge:
   * - A catalog or collection is a grid (`data-nav-wrap`), where toward the navigation from the first poster of a
   *   line wraps to the end of the line above, as text does. From a line's first poster it goes into the navigation
   *   instead, and Right (Left right to left) from there comes back to that poster.
   * - A swipe's arrows are told from a click's (`swiping`), which the app says with each (`arrow`).
   */
  var NAV_SIDE = '[data-ui="tv-rail"], [data-ui="sidebar"], [data-ui="corner-menu"]';
  var OWN_KEYS =
    '[role=dialog], [role=alertdialog], [role=menu], [role=listbox], [role=slider], [role=combobox], ' +
    'input, textarea, select, [contenteditable=""], [contenteditable=true], [data-ui="player-controls"]';
  function rtl() {
    return document.documentElement.dir === 'rtl';
  }
  function towardNav() {
    return rtl() ? 'ArrowRight' : 'ArrowLeft';
  }
  function fromNav() {
    return rtl() ? 'ArrowLeft' : 'ArrowRight';
  }
  function focusNav(to) {
    to.focus({ preventScroll: true, focusVisible: true });
  }
  function shownEl(el) {
    return !!el && el.isConnected && el.getClientRects().length > 0;
  }
  /** Where the navigation is entered: its own entry for the page, the page a link came from, or its first. */
  function navEntry() {
    var nav = Array.prototype.find.call(document.querySelectorAll(NAV_SIDE), shownEl);
    if (!nav) return null;
    var named = nav.dataset.navEnter && nav.querySelector(nav.dataset.navEnter);
    if (shownEl(named)) return named;
    var current = nav.querySelector('[aria-current="page"]');
    if (shownEl(current)) return current;
    var origin = document.documentElement.dataset.navOrigin;
    var from =
      origin &&
      Array.prototype.find.call(nav.querySelectorAll('[data-ui="nav-item"]'), function (el) {
        return el.dataset.name === origin;
      });
    if (shownEl(from)) return from;
    return Array.prototype.find.call(nav.querySelectorAll('button, a[href], [tabindex]:not([tabindex="-1"])'), shownEl) || null;
  }
  function inRow(el) {
    return (
      !!el &&
      el !== document.body &&
      !!el.closest('[data-nav-row], [data-nav-group]') &&
      !el.closest(NAV_SIDE) &&
      !el.closest(OWN_KEYS) &&
      !document.querySelector('[role=dialog][data-state=open], [role=alertdialog][data-state=open]')
    );
  }
  /** `el` is the first poster of its grid line: the poster before it sits at or past its start edge, a line up. */
  function startsGridLine(el) {
    var grid = el.closest('[data-nav-wrap]');
    if (!grid) return false;
    var backwards = getComputedStyle(grid).direction === 'rtl';
    var cell = el;
    while (cell && cell.parentElement !== grid) cell = cell.parentElement;
    if (!cell) return false;
    var at = cell.getBoundingClientRect();
    for (var prev = cell.previousElementSibling; prev; prev = prev.previousElementSibling) {
      var r = prev.getBoundingClientRect();
      if (!r.width && !r.height) continue;
      return backwards ? r.right <= at.right + 1 : r.left >= at.left - 1;
    }
    return true;
  }
  /** The poster focus left for the navigation, which the way back returns to. */
  var leftFrom = null;
  document.addEventListener('focusin', function () {
    var active = document.activeElement;
    if (leftFrom && !(active && active.closest && active.closest(NAV_SIDE))) leftFrom = null;
  });
  addEventListener(
    'keydown',
    function (event) {
      if (event.repeat) return;
      var el = document.activeElement;
      if (!el || !el.closest) return;
      if (event.key === fromNav() && leftFrom && el.closest(NAV_SIDE) && shownEl(leftFrom)) {
        var card = leftFrom;
        leftFrom = null;
        event.preventDefault();
        event.stopImmediatePropagation();
        focusNav(card);
        return;
      }
      if (event.key === towardNav() && inRow(el) && startsGridLine(el)) {
        var to = navEntry();
        if (!to) return;
        event.preventDefault();
        event.stopImmediatePropagation();
        leftFrom = el;
        focusNav(to);
      }
    },
    true
  );
  var swiping = false;

  /*
   * A searchable list, such as the pickers with the up and down carets (the page's Combobox, on cmdk): its search
   * field keeps focus while Up and Down move a highlight through the list, and cmdk takes OK there to pick the
   * highlighted entry, so the renderer, which opens its keyboard on an OK the page leaves alone, never does. As the
   * WebKit app's bridge had it: OK picks the highlighted entry, and with nothing highlighted (a search that matched
   * nothing) opens the app's keyboard; Up from the top entry opens it too, but not a held Up or presses as quick as
   * its repeats, so running up through the list stops at the top. The app's keyboard types into the field as it goes
   * (`input`, `done`).
   */
  function listField(el) {
    return (
      !!el &&
      (el.hasAttribute('aria-activedescendant') || el.hasAttribute('cmdk-input') || el.getAttribute('role') === 'combobox')
    );
  }
  function isHighlighted(item) {
    return !!item && (item.getAttribute('data-selected') === 'true' || item.getAttribute('aria-selected') === 'true');
  }
  /** The list's entries a highlight can land on, first to last. */
  function entries(el) {
    var root = el.closest('[cmdk-root]');
    if (root) {
      return Array.prototype.filter.call(root.querySelectorAll('[cmdk-item]'), function (item) {
        return item.getAttribute('aria-disabled') !== 'true' && item.getAttribute('data-disabled') !== 'true';
      });
    }
    var id = el.getAttribute('aria-controls') || el.getAttribute('aria-owns');
    var list = id && document.getElementById(id);
    return list
      ? Array.prototype.filter.call(list.querySelectorAll('[role=option]'), function (item) {
          return item.getAttribute('aria-disabled') !== 'true';
        })
      : [];
  }
  function highlightedEntry(el) {
    var id = el.getAttribute('aria-activedescendant');
    var active = id && document.getElementById(id);
    if (active) return active;
    return Array.prototype.find.call(entries(el), isHighlighted) || null;
  }
  /** Up from here leaves the list for its field: the top entry is highlighted, or the open list has nothing in it. */
  function atTop(el) {
    var all = entries(el);
    if (!all.length) return el.getAttribute('aria-expanded') === 'true';
    var current = highlightedEntry(el);
    return !current || current === all[0];
  }
  /** The field the app's keyboard types into, while it's open. */
  var editing = null;
  /** When it closed: an OK that closed it isn't one for the list, whose first result it would pick. */
  var editedAt = -1000;
  var lastListKey = 0;
  addEventListener(
    'keydown',
    function (event) {
      var el = document.activeElement;
      if (!isTextField(el) || !listField(el)) return;
      if (event.key === 'Enter' && (editing || performance.now() - editedAt < 300)) {
        event.preventDefault();
        event.stopImmediatePropagation();
        return;
      }
      var now = Date.now();
      var quick = event.repeat || now - lastListKey < 150;
      lastListKey = now;
      var opens =
        (event.key === 'Enter' && !highlightedEntry(el)) || (event.key === 'ArrowUp' && !quick && atTop(el));
      if (!opens) return;
      event.preventDefault();
      event.stopImmediatePropagation();
      if (event.repeat) return;
      editing = el;
      post({
        type: 'tvos-keyboard',
        value: el.value || '',
        label: el.getAttribute('aria-label') || el.placeholder || '',
      });
    },
    true
  );

  /*
   * The Search page's keyboard in the page (`SearchScreen`, the app's): tvOS's linear search keyboard embedded over
   * the page while the Search page shows, beside the sidebar, which keeps the screen's whole height. The keys type into
   * the page's field (`input`). The app says where the keys end (`searchKeys`), and the page's content goes below
   * them, its title and own field hidden, as the keys and their field stand for them, in a style that comes after a
   * theme's. The page's content is masked out above the keys' bottom (a gradient mask, which the renderer draws; it
   * has no clip-path), so nothing scrolled up shows under them, and the page's own background, artwork included,
   * shows behind the keys.
   * With the top tabs, and with tvOS's grid keyboard, the page keeps its own field, which opens the renderer's keyboard.
   */
  var NOT_TEXT = ['button', 'checkbox', 'radio', 'range', 'submit', 'reset', 'color', 'file', 'image', 'hidden'];
  function isTextField(el) {
    return (
      !!el &&
      (el.tagName === 'TEXTAREA' ||
        (el.tagName === 'INPUT' && NOT_TEXT.indexOf((el.type || 'text').toLowerCase()) < 0))
    );
  }
  // React tracks the value it last set, so set it as a browser would.
  function setValue(el, value) {
    var proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, value);
    el.dispatchEvent(new Event('input', { bubbles: true }));
  }

  var searchScreen = null;
  /** The app gave the keys up for this visit (tvOS drew its grid keyboard): the page's own field until Search is left. */
  var keysOff = false;
  var SEARCH_FIELD_TRIES = 40;
  var SEARCH_FIELD_WAIT = 50;
  var KEYS_PAGE_BODY = '[data-page="search"]:not([inert]) [data-ui="page-body"]';
  var KEYS_PAGE = 'html[data-tvos-keys] ' + KEYS_PAGE_BODY;
  /*
   * Where the keys ended last time, in the page's pixels, or 'grid' if tvOS drew its grid keyboard instead: the page
   * makes room for the keys as soon as it asks for them, not once the app has measured them, which took a couple of
   * seconds with the page's own field showing meanwhile.
   */
  var KEYS_SAVED = 'aiostreams-tvos-keys-bottom';
  /** How long the room is kept without the app's keys coming: then the page's own field shows again. */
  var KEYS_WAIT = 3000;
  var keysWait = null;
  function savedKeys() {
    try {
      return localStorage.getItem(KEYS_SAVED);
    } catch (error) {
      return null;
    }
  }
  function saveKeys(value) {
    try {
      localStorage.setItem(KEYS_SAVED, String(value));
    } catch (error) {}
  }
  function onSearchPage() {
    return location.hash.slice(1).split('?')[0] === '/search';
  }
  function findSearchField() {
    var box =
      document.querySelector('[data-page="search"]:not([inert]) [data-ui="search-input"]') ||
      document.querySelector('[data-ui="search-input"]');
    return box && (isTextField(box) ? box : box.querySelector('input'));
  }
  /**
   * Where the Search page's content starts, beside the sidebar, in the page's pixels: the keys start there. Read from
   * where it is on screen, and never left of the sidebar's right edge: the renderer gives offsetLeft from the page's own
   * box, not the screen, which put the keys over the sidebar. Coming back from a title page the page slides in, so the
   * reads repeat until two agree (`openSearchScreen`).
   */
  function searchLeft() {
    var body = document.querySelector(KEYS_PAGE_BODY);
    if (!body) return 0;
    var left = body.getBoundingClientRect().left;
    try {
      left += parseFloat(getComputedStyle(body).paddingLeft) || 0;
    } catch (error) {}
    var rail = document.querySelector('[data-ui="tv-rail"]');
    if (rail) {
      var edge = rail.getBoundingClientRect();
      if (edge.width > 0) left = Math.max(left, edge.right);
    }
    return Math.round(Math.max(0, left));
  }
  // The keys have the remote, so the page's focus leaves its sidebar, which stays open while it holds focus.
  function leaveSidebar() {
    var active = document.activeElement;
    if (active && active.closest && active.closest(NAV_SIDE)) active.blur();
  }
  /*
   * Where the remote is on the Search page while the keys show: 'keys', 'results' (Down from the keys: the keys
   * stay) or 'sidebar' (Left from their first key, or Left from the results: the keys fade). Up from the results'
   * top row, Right from the sidebar, or Back from either gives it back to the keys.
   */
  var pageFocus = 'keys';
  function setPageFocus(where) {
    if (pageFocus === where) return;
    pageFocus = where;
    post({ type: 'tvos-search-owner', owner: where });
  }
  function searchToKeys() {
    leaveSidebar();
    // No focus ring left on a result behind the keys.
    var active = document.activeElement;
    if (active && active !== document.body && active.closest && active.closest('[data-page="search"]')) active.blur();
    pageFocus = 'keys';
    post({ type: 'tvos-search-owner', owner: 'keys' });
  }
  document.addEventListener('focusin', function () {
    if (!searchScreen) return;
    var active = document.activeElement;
    if (!active || !active.closest) return;
    // Into the sidebar, from the results (Left from them) or by the app (Left from the keys' first key).
    if (active.closest(NAV_SIDE)) return setPageFocus('sidebar');
    // Out of the sidebar into the page's results.
    if (pageFocus === 'sidebar' && active.closest('[data-page="search"]')) setPageFocus('results');
  });
  /** What the remote can reach on the Search page below the keys, in the page's order: chips, then results. */
  function searchTargets() {
    var body = document.querySelector(KEYS_PAGE_BODY);
    if (!body) return [];
    return Array.prototype.filter.call(
      body.querySelectorAll('a[href], button, [tabindex]:not([tabindex="-1"]), input, select, textarea'),
      function (el) {
        var hidden = keysInert.some(function (inert) {
          return inert.contains(el);
        });
        return !hidden && !el.disabled && !el.closest('[inert]') && el.getClientRects().length > 0;
      }
    );
  }
  /*
   * Up from the results: after the page's own move, if focus stayed (the top row: the page's own field and title
   * above it are inert while the keys stand for them) or left the results, back to the keys.
   */
  function searchUpCheck(from) {
    setTimeout(function () {
      if (!searchScreen || pageFocus !== 'results') return;
      var now = document.activeElement;
      var inResults = now && now !== document.body && searchTargets().indexOf(now) >= 0;
      if (now === from || !inResults) searchToKeys();
    }, 120);
  }
  /*
   * The keys' part of the remote, from the page's own key events (the renderer's arrows come to the page as keys):
   * Right from the sidebar back to the keys, taken before the page sees it; Up in the results checked after.
   */
  addEventListener(
    'keydown',
    function (event) {
      if (!searchScreen) return;
      var active = document.activeElement;
      if (pageFocus === 'sidebar' && event.key === fromNav() && !event.repeat && active && active.closest && active.closest(NAV_SIDE)) {
        event.preventDefault();
        event.stopImmediatePropagation();
        searchToKeys();
        return;
      }
      if (pageFocus === 'results' && event.key === 'ArrowUp') searchUpCheck(active);
    },
    true
  );
  /*
   * The keys open once the Search page shows and where its content starts has settled: tvOS lays the keyboard out
   * once, not following its container as it moves. Read each 100 ms, up to 1.5 s, until two reads agree.
   */
  var SETTLE_EVERY = 100;
  var SETTLE_TRIES = 15;
  function openSearchScreen(el) {
    searchScreen = el;
    pageFocus = 'keys';
    leaveSidebar();
    keysComing();
    var last = -1;
    function settle(tries) {
      if (searchScreen !== el) return;
      var shown = document.querySelector('[data-page="search"]:not([inert])');
      var left = shown ? searchLeft() : -1;
      if (tries < SETTLE_TRIES && (left <= 0 || left !== last)) {
        last = left;
        setTimeout(function () {
          settle(tries + 1);
        }, SETTLE_EVERY);
        return;
      }
      if (pageFocus === 'keys') leaveSidebar();
      post({
        type: 'tvos-search-screen',
        open: true,
        value: el.value || '',
        label: el.getAttribute('aria-label') || el.placeholder || '',
        left: Math.max(0, left),
        pageWidth: window.innerWidth,
      });
      // Once more later, for the app to build the keys again should the content have moved after all.
      setTimeout(function () {
        if (searchScreen !== el) return;
        post({ type: 'tvos-search-screen', open: true, resend: true, left: searchLeft(), pageWidth: window.innerWidth });
      }, 1000);
    }
    settle(0);
  }
  function closeSearchScreen() {
    if (!searchScreen) return;
    searchScreen = null;
    searchKeys(null);
    post({ type: 'tvos-search-screen', open: false });
  }
  function openSearchKeyboard(tries) {
    tries = tries || 0;
    if (!onSearchPage()) {
      keysOff = false;
      return closeSearchScreen();
    }
    if (keysOff) return;
    var el = findSearchField();
    if (!el || !el.isConnected) {
      // The page draws its field a moment after the address changes.
      if (tries < SEARCH_FIELD_TRIES) {
        setTimeout(function () {
          openSearchKeyboard(tries + 1);
        }, SEARCH_FIELD_WAIT);
      }
      return;
    }
    // With the top tabs, the page's own field.
    if (document.querySelector('[data-ui="top-tabs"]')) return;
    if (el === searchScreen) return;
    // The page drew its field again: the keys type into the new one.
    if (searchScreen && !searchScreen.isConnected) {
      searchScreen = el;
      return;
    }
    openSearchScreen(el);
  }
  /** The page's title and field row, hidden while the keys show, and out of the remote's reach (inert). */
  var keysInert = [];
  function setKeysInert(on) {
    keysInert.forEach(function (el) {
      el.inert = false;
    });
    keysInert = [];
    if (!on) return;
    var body = document.querySelector(KEYS_PAGE_BODY);
    if (!body) return;
    Array.prototype.forEach.call(body.children, function (el) {
      if (el.matches('[data-ui="page-title"]') || el.querySelector('[data-ui="search-input"]')) {
        el.inert = true;
        keysInert.push(el);
      }
    });
  }
  var KEYS_HIDDEN =
    '{position:absolute!important;width:1px!important;height:1px!important;margin:0!important;' +
    'padding:0!important;overflow:hidden!important;opacity:0!important;pointer-events:none!important}';
  var keysStyle = null;
  /** The keys are asked for: room for them where they ended last time, until the app's measure comes. */
  function keysComing() {
    var saved = savedKeys();
    if (saved === 'grid') return;
    keysRoom('coming', parseInt(saved, 10) || 0);
    clearTimeout(keysWait);
    keysWait = setTimeout(function () {
      if (document.documentElement.dataset.tvosKeys === 'coming') searchKeys(null);
    }, KEYS_WAIT);
  }
  function searchKeys(geometry) {
    var root = document.documentElement;
    clearTimeout(keysWait);
    if (!geometry || !geometry.width) {
      delete root.dataset.tvosKeys;
      root.style.removeProperty('--tvos-keys-bottom');
      root.style.removeProperty('--tvos-keys-clip');
      setKeysInert(false);
      return;
    }
    // The app measures in the screen's points; the page lays out in its own pixels.
    var bottom = Math.round(geometry.bottom * (window.innerWidth / geometry.width));
    saveKeys(bottom);
    keysRoom(geometry.layout, bottom);
  }
  /** The page's title and field hidden, and its content below `bottom` (in its pixels; none known yet: 0). */
  function keysRoom(layout, bottom) {
    var root = document.documentElement;
    setKeysInert(true);
    if (!keysStyle) {
      keysStyle = document.createElement('style');
      keysStyle.textContent =
        KEYS_PAGE + '{padding-top:calc(var(--tvos-keys-bottom,0px) + 2rem)!important}' +
        KEYS_PAGE + '>[data-ui="page-title"],' + KEYS_PAGE + '>div:has([data-ui="search-input"])' + KEYS_HIDDEN +
        // Nothing of the page drawn above the keys' bottom: its content scrolls up under a mask.
        'html[data-tvos-keys] [data-page="search"]:not([inert]){' +
        '-webkit-mask-image:linear-gradient(to bottom,transparent var(--tvos-keys-clip,0px),#000 var(--tvos-keys-clip,0px));' +
        'mask-image:linear-gradient(to bottom,transparent var(--tvos-keys-clip,0px),#000 var(--tvos-keys-clip,0px))}';
    }
    // Last in the document, after any theme's style, each time the keys come.
    (document.body || root).appendChild(keysStyle);
    keysBottom = bottom;
    root.style.setProperty('--tvos-keys-bottom', bottom + 'px');
    root.dataset.tvosKeys = layout;
    maskBelowKeys();
  }
  /*
   * Where the mask starts, in the Search page's own box: the keys' bottom on the screen, less where the page's top is
   * on it, as the document scrolls the page up beneath the keys.
   */
  var keysBottom = 0;
  var maskQueued = false;
  function maskBelowKeys() {
    var page = document.querySelector('[data-page="search"]:not([inert])');
    if (!page || !document.documentElement.dataset.tvosKeys) return;
    var clip = Math.max(0, Math.round(keysBottom - page.getBoundingClientRect().top));
    document.documentElement.style.setProperty('--tvos-keys-clip', clip + 'px');
  }
  addEventListener(
    'scroll',
    function () {
      if (!searchScreen || maskQueued) return;
      maskQueued = true;
      requestAnimationFrame(function () {
        maskQueued = false;
        maskBelowKeys();
      });
    },
    { passive: true, capture: true }
  );
  /*
   * The page's router (TanStack's hash history) moves between pages with history.pushState and replaceState, which
   * fire no hashchange, so both are wrapped here, before the page's scripts run; Back and Forward come as popstate.
   */
  ['pushState', 'replaceState'].forEach(function (name) {
    var original = history[name];
    if (typeof original !== 'function') return;
    history[name] = function () {
      var result = original.apply(this, arguments);
      setTimeout(function () {
        openSearchKeyboard();
      });
      return result;
    };
  });
  addEventListener('popstate', function () {
    openSearchKeyboard();
  });
  addEventListener('hashchange', function () {
    openSearchKeyboard();
  });
  addEventListener('load', function () {
    openSearchKeyboard();
  });

  Object.defineProperty(window, '__aioTV', {
    value: Object.freeze({
      /** An arrow from the app (RemoteInput): a click on the clickpad's edge, held or not, or a swipe's. */
      arrow: function (name, isDown, repeat, swipe) {
        swiping = !!swipe;
        var code = { ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40 }[name];
        // The player seeks by a held Left or Right: told it's held, it shows the row of pictures to stop on.
        var seeks = repeat && (code === 37 || code === 39) && !!document.querySelector('[data-ui="player-controls"]');
        function send(type) {
          (document.activeElement || document.body).dispatchEvent(
            new KeyboardEvent(type, { key: name, code: name, keyCode: code, which: code, repeat: seeks, bubbles: true, cancelable: true })
          );
        }
        try {
          // A held key's repeats are presses of their own, as the renderer's steps are: the page drops about half of
          // those marked as repeats, and a swipe goes two rows at most, so a hold is the quick way down a long grid.
          if (repeat && !seeks) send('keyup');
          send(isDown ? 'keydown' : 'keyup');
        } finally {
          // The app sends a held key's next repeat only now.
          if (repeat) post({ type: 'tvos-repeated' });
        }
      },
      /** Read by the page as it handles an arrow (patches/web/0135, 0164): whether a swipe sent it. */
      swiping: function () {
        return swiping;
      },
      /** Whether the player's picture-in-picture button shows. */
      pip: function (offered) {
        pipOffered = !!offered;
        watchPip(pipOffered);
        queuePip();
      },
      /** Each change on the app's keyboard: into a searchable list's field, or the Search page's. */
      input: function (value) {
        if (editing && editing.isConnected) return setValue(editing, value);
        var el = searchScreen;
        // The Search page drew its field again since the keys came: into the new one.
        if (el && !el.isConnected) {
          var now = findSearchField();
          if (now) searchScreen = el = now;
        }
        if (el && el.isConnected) setValue(el, value);
      },
      /** The app's keyboard for a searchable list closed: focus back on the list's field. */
      done: function () {
        var el = editing;
        editing = null;
        editedAt = performance.now();
        if (el && el.isConnected) el.focus({ preventScroll: true, focusVisible: true });
      },
      /** Left from the keys' first key: the sidebar opens on the current page's entry. */
      searchSidebar: function () {
        var side = document.querySelector('[data-ui="tv-rail"]') || document.querySelector(NAV_SIDE);
        if (!side) return;
        var to = side.querySelector('[aria-current="page"]') || side.querySelector('a[href], button');
        if (!to) return;
        pageFocus = 'sidebar';
        focusNav(to);
      },
      /** Back in the Search page's results or sidebar: back to the keys. */
      searchToKeys: function () {
        if (searchScreen && pageFocus !== 'keys') searchToKeys();
      },
      /** Down from the keys: the first chip or result, in the page's order, if it has one. */
      searchResults: function () {
        if (!searchScreen || pageFocus !== 'keys') return;
        var first = searchTargets()[0];
        if (!first) return;
        pageFocus = 'results';
        post({ type: 'tvos-search-owner', owner: 'results' });
        first.focus({ focusVisible: true });
      },
      /** Where the keys end (`SearchScreen`), or null as they go. */
      searchKeys: function (geometry) {
        searchKeys(geometry);
      },
      /** The app gave the keys up (tvOS drew its grid keyboard): the page's own field, until Search is left. */
      searchKeysGone: function () {
        saveKeys('grid');
        keysOff = true;
        searchScreen = null;
        pageFocus = 'keys';
        searchKeys(null);
      },
      /** The keys' Search key, where tvOS gives one: the page searches for what's typed, as Enter in its field. */
      submitSearch: function () {
        var el = searchScreen && searchScreen.isConnected ? searchScreen : findSearchField();
        if (!el) return;
        el.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', bubbles: true, cancelable: true }));
      },
    }),
  });

  /*
   * Without the artwork background, the art behind a title page and Home's hero fades out over its last 2 px (a
   * gradient mask), for GPUs that draw the art's last row past the shade over it. The renderer doesn't do that, but its
   * mask leaves the 3 rows above those 2 px unshaded, a bright line along the art's bottom; without the mask there's
   * none. With the artwork background (`data-art-wash`), that mask is the art's whole fade into the wash, and stays.
   */
  try {
    var artEdge = document.createElement('style');
    artEdge.textContent =
      "html:not([data-art-wash]) [data-ui='item-backdrop'],html:not([data-art-wash]) [data-ui='hero-art']" +
      '{-webkit-mask-image:none!important;mask-image:none!important}';
    (document.head || document.documentElement).appendChild(artEdge);
  } catch (error) {}

  /*
   * A dialog's artwork background (the versions dialog's) as tall as the screen from the dialog's top, which the dialog
   * (overflow hidden) trims: stretched to the dialog's edges (inset 0), it stopped about 50 px above the dialog's bottom
   * on the TV, though not in the renderer run headless, cause not found. As tall as the screen, it reaches the bottom
   * however the dialog is laid out.
   */
  try {
    var dialogWash = document.createElement('style');
    dialogWash.textContent =
      "[data-ui='dialog'] [data-ui='art-wash']{top:0!important;bottom:auto!important;height:100vh!important}";
    (document.head || document.documentElement).appendChild(dialogWash);
  } catch (error) {}

  /*
   * A trailer behind the page (a card's, the hero's, a title page's) plays under a hole the page leaves in its
   * background (`data-video-hole`; patches/web/0185 draws the background around it, as upstream's own hole, an SVG
   * picture as a mask, left the trailer covered on the TV). While there is one the app draws the page's colour
   * behind the video (`tvos-page-color`), rather than black, for what the video leaves bare.
   */
  try {
    var holeTold = null;
    var tellHole = function () {
      var hole = document.documentElement.hasAttribute('data-video-hole');
      var color = '';
      if (hole) {
        var background = document.querySelector("[data-ui='page-background']");
        try {
          color = background ? getComputedStyle(background).backgroundColor || '' : '';
        } catch (error) {}
      }
      var now = hole ? color : null;
      if (now === holeTold) return;
      holeTold = now;
      post({ type: 'tvos-page-color', color: now });
    };
    new MutationObserver(tellHole).observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['data-video-hole'],
    });
  } catch (error) {}

  /*
   * The page's Casual and Cursive subtitle fonts are CSS stacks of faces tvOS doesn't have ("Comic Sans MS" and "Segoe
   * Script" first), so its previews drew both in the sans serif. The app draws those subtitles with its own (App/Fonts,
   * SIL Open Font License), which the web build carries in app-fonts/ (scripts/fetch-web.sh), under the names the page
   * asks for.
   */
  try {
    var face = function (family, file, weight, style) {
      return (
        '@font-face{font-family:"' + family + '";src:url("/app-fonts/' + file + '") format("truetype");' +
        'font-weight:' + weight + ';font-style:' + style + '}'
      );
    };
    var fonts = document.createElement('style');
    fonts.textContent =
      face('Comic Sans MS', 'ComicNeue-Regular.ttf', '100 600', 'normal') +
      face('Comic Sans MS', 'ComicNeue-Bold.ttf', '700 900', 'normal') +
      face('Comic Sans MS', 'ComicNeue-Italic.ttf', '100 600', 'italic') +
      face('Comic Sans MS', 'ComicNeue-BoldItalic.ttf', '700 900', 'italic') +
      face('Segoe Script', 'DancingScript.ttf', '400 700', 'normal');
    (document.head || document.documentElement).appendChild(fonts);
  } catch (error) {}

  // A hook for custom CSS written for this app alone, as the page poses as the Android TV app (`data-host`).
  try {
    document.documentElement.setAttribute('data-tvos', '');
  } catch (error) {}

  // The page's errors, for the app menu's report. JavaScriptCore's stacks don't start with the error's own words.
  function told(a) {
    return a instanceof Error ? String(a) + (a.stack ? '\n' + a.stack : '') : typeof a === 'string' ? a : JSON.stringify(a);
  }
  window.addEventListener('error', function (event) {
    post({ type: 'web-error', message: String((event && (event.message || event.error)) || 'error') });
  });
  window.addEventListener('unhandledrejection', function (event) {
    post({ type: 'web-error', message: 'unhandled: ' + told(event && event.reason) });
  });
  // Those the page catches itself and only logs, such as one React throws while drawing. The first few, and none
  // while one is being sent, as a failed send is logged too.
  var consoleError = console.error;
  var toldErrors = 0;
  var telling = false;
  console.error = function () {
    if (toldErrors < 20 && !telling) {
      toldErrors++;
      telling = true;
      try {
        var text = Array.prototype.map.call(arguments, told).join(' ');
        post({ type: 'web-error', message: 'console.error: ' + text.slice(0, 560) });
      } catch (error) {
      } finally {
        telling = false;
      }
    }
    return consoleError.apply(console, arguments);
  };

  // The page's language, for the app's own screens.
  var sentLanguage = '';
  function sendLanguage() {
    var language = document.documentElement.lang || '';
    if (!language || language === sentLanguage) return;
    sentLanguage = language;
    post({ type: 'tvos-language', language: language });
  }
  try {
    new MutationObserver(sendLanguage).observe(document.documentElement, {
      attributes: true,
      attributeFilter: ['lang'],
    });
  } catch (error) {
    // Without MutationObserver in the renderer's DOM, the app's screens keep tvOS's language.
  }
  sendLanguage();

  // The page has the bridge: from now on it takes Back.
  post({ type: 'hello' });
})();
"""#
}
