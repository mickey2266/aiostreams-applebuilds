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
  Object.defineProperty(window, '__aioTV', {
    value: Object.freeze({
      /** Whether the player's picture-in-picture button shows. */
      pip: function (offered) {
        pipOffered = !!offered;
        watchPip(pipOffered);
        queuePip();
      },
    }),
  });

  // The page's errors, for the app menu's report.
  window.addEventListener('error', function (event) {
    post({ type: 'web-error', message: String((event && (event.message || event.error)) || 'error') });
  });
  window.addEventListener('unhandledrejection', function (event) {
    post({ type: 'web-error', message: 'unhandled: ' + String(event && event.reason) });
  });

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
