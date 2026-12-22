import Foundation

/**
 * The renderer spike's bridge (App/Spike): what BridgeScript gives WebKit's page, for the page in
 * AIOStreams' renderer. The same `window.aiostreamsApp`, protocol 2, with the same facts (the Apple TV
 * app's player, torrents and usenet, the clock, the device), so the page's own changes for tvOS and
 * AetherEngine and its messages to the app are the same; and `renderer: { active: true }`, which has
 * the page lay itself out for the renderer's keyboard and draw its own art (patches/web/0179).
 *
 * None of BridgeScript's WebKit workarounds, nor its copy of the page's storage, which the renderer
 * keeps itself. Page to app: the renderer's port, `window.aiostreamsRendererPort.postMessage(json)`. App
 * to page: the port's messages, each a message for the page, or `{"__aioEval": script}`, which the app
 * runs in the page as it would in WebKit's (`RendererPage.evaluate`).
 */
enum RendererBridge {
    /// The address the page believes it was loaded from: the renderer reads anything under it from the web build.
    static let address = "https://aiostreams.localhost/index.html"
    /// The name on `window` of the renderer's port to the app.
    static let port = "aiostreamsRendererPort"

    static func make(version: String, device: String, deviceId: String, hours24: Bool) -> String {
        template
            .replacingOccurrences(of: "__PORT__", with: literal(port))
            .replacingOccurrences(of: "__VERSION__", with: literal(version))
            .replacingOccurrences(of: "__DEVICE__", with: literal(device))
            .replacingOccurrences(of: "__DEVICE_ID__", with: literal(deviceId))
            .replacingOccurrences(of: "__HOURS24__", with: hours24 ? "true" : "false")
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
  function send(message) {
    try {
      port.postMessage(JSON.stringify(message));
    } catch (error) {
      console.error(error);
    }
  }

  // The app's messages for the page, as BridgeScript's `__aioReceive`.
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
    // A call into the page the app would have WebKit run (`RendererPage.evaluate`).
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
    // Shown by AIOStreams' renderer: the page draws its own art and opens the keyboard on OK (0179).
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

  // The page's errors, for the app menu's report, as BridgeScript sends them.
  window.addEventListener('error', function (event) {
    send({ type: 'web-error', message: String((event && (event.message || event.error)) || 'error') });
  });
  window.addEventListener('unhandledrejection', function (event) {
    send({ type: 'web-error', message: 'unhandled: ' + String(event && event.reason) });
  });

  // The page's language, for the app's own screens, as BridgeScript sends it.
  var sentLanguage = '';
  function sendLanguage() {
    var language = document.documentElement.lang || '';
    if (!language || language === sentLanguage) return;
    sentLanguage = language;
    send({ type: 'tvos-language', language: language });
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
})();
"""#
}
