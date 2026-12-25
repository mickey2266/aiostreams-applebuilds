Disclaimer: This project is vibecoded with Claude. The web app itself is the official web app from the aiostreams repo, but all the stuff on top to make it work for tvOS is courtesy of Claude.

# AIOStreams for Apple TV

The [AIOStreams](https://github.com/Viren070/AIOStreams) web app's standalone build (the one that
signs in to any Jellyfin server) on tvOS, playing through
[AetherEngine](https://github.com/superuser404notfound/AetherEngine). The page draws every screen
and the player's controls, unchanged; this app shows it in a web view over the player, as the
desktop and Android apps do, and turns the Siri Remote into the keys the page already handles.

It is unofficial and experimental. It uses private tvOS APIs, so it can't go on the App Store; the
IPA is sideloaded.

## Installing

Needs an Apple TV on tvOS 17.4 or later. The IPA is unsigned, so a sideloading tool that handles
Apple TV signs it with your own Apple ID before installing it; with a free Apple ID the signature
lasts 7 days, with a paid developer account a year.

> [!IMPORTANT]
> Updates may hang or fail if the app is in the Top Shelf on your Apple TV. This is because the Top Shelf extension always runs, even when the app is closed. If an update hangs or fails, move the app out of the Top Shelf, try the update again, then move it back.

- **From a sideloading source**: add
  `https://raw.githubusercontent.com/mickey2266/AIOStreamsTVOS/main/altstore/source.json` to an
  Apple TV sideloader that reads AltStore-format sources (FlareStore, for one). It lists every
  release and offers each new one as an update. AltStore and SideStore can add it too, but neither
  installs to an Apple TV.
- **By hand**: download the `.ipa` (named for its version, such as `aiostreams-v1.3.8.ipa`) from the latest
  [release](https://github.com/mickey2266/AIOStreamsTVOS/releases/latest), and open it in your
  sideloading tool. Builds of `main` and of branches are attached to their workflow run as an
  artifact instead (Actions, the run, Artifacts; downloading one needs a GitHub account).

Then sign in to your Jellyfin server in the app, as in AIOStreams' web app. For Dolby Atmos, set
the Apple TV's **Settings → Video and Audio → Audio Format** to **Auto**, and keep **Continuous
Audio Connection** off (see Dolby Atmos below).

### AirPods and the bundle ID

Two AirPods features only work when the app's bundle ID is the App ID of the profile it's signed
with:

- Spatial Audio's **Fixed** and **Off**, picked in Control Center during playback.
- Pausing when an AirPod comes out of an ear.

Some sideloading tools sign with a profile for an App ID of their own (such as `app.<word>.<word>`)
and leave the bundle ID as `io.github.aiostreams.tvos`. tvOS then keeps the Control Center choice
under the profile's App ID but plays the sound under the bundle ID. It finds no choice there and
uses the system default, Head Tracked, whatever Control Center shows. The in-ear pause goes through
the same Now Playing app, so it doesn't happen either. Nothing in the app can fix this; the two IDs
have to match.

- **To check**: play a video with AirPods connected and open Control Center. If it shows no app
  icon for AIOStreams, the IDs don't match.
- **To fix**, either:
  - set the app's bundle ID to the profile's App ID in the sideloading tool (FlareStore has an
    option to change the bundle ID), or
  - sign it with a profile for `io.github.aiostreams.tvos` itself, or a wildcard (`*`) profile,
    which keeps the bundle ID as it is.
- **Delete the installed copy first.** A new bundle ID installs as a separate app, and a profile
  for a different App ID won't install over the old copy. Settings and sign-ins don't carry over,
  so sign in to your server again.
- **Check the Top Shelf afterwards.** It needs the App Group `group.io.github.aiostreams.tvos` (or
  the tool's own groups) on both the app and its extension after the re-sign (see Top Shelf below).

## How it fits together

```
┌──────────────────────────── screen ────────────────────────────┐
│  RendererView, see-through: the web app and its player controls │
│        ▲  window.aiostreamsApp: JSON messages both ways         │
│  SubtitleOverlay: the engine's subtitles, in the page's style   │
│  AetherPlayerView: AVPlayer's picture, or the engine's own      │
└────────────────────────────────────────────────────────────────┘
```

This branch shows the page in [AIOStreams' renderer](https://github.com/AIOStreams/renderer), which
upstream's TV apps use instead of a browser. There is no WebKit in the app.

- **The page** is `packages/web`'s standalone build, bundled in the app as `WebBuild`. The renderer
  reads it from that folder under `https://aiostreams.localhost/` (`RendererBridge.address`).
- **The view** is the renderer's `RendererView` (`App/Web/RendererPage.swift`), see-through where the
  page draws nothing, so the video shows beneath. It runs in the app's own process, with JavaScriptCore
  (no JIT) and its own drawing on the GPU.
- **The remote:** the arrows go through tvOS's focus to the renderer's focus grid. The app hands the other
  presses to the renderer (`take`), sends Menu to the page as Back, and opens the app menu on a held
  Play/Pause (`MainViewController`'s `presses…`). A field opens the renderer's own full-screen keyboard.
- **The bridge** is the page's `window.aiostreamsApp` (`App/Web/RendererBridge.swift`), run by the renderer
  before the page's scripts. Page to app goes through the renderer's port; app to page goes as port
  messages, which the bridge hands to the page or runs (`RendererPage.evaluate`).
- **The player** is [AetherEngine](https://github.com/superuser404notfound/AetherEngine) (LGPL),
  added through Swift Package Manager by the local package `Packages/AetherHost`. FFmpeg reads the
  file and repackages it for AVPlayer, so VideoToolbox decodes and tvOS presents the video and sound
  as it does for its own apps. What AVPlayer can't decode (VP9, MPEG-2, VC-1) the engine decodes
  itself, and so is AV1, with dav1d, even on an Apple TV that decodes AV1 in hardware, where AVPlayer
  showed a black picture (AE#1144). `AetherPlayer` and `PlayerChannel` follow AIOStreams' Android
  `PlayerChannel`: the same messages, so the page is unchanged.
- **`Packages/AetherHost`** pins the engine's version and re-exports it. The engine's optional
  components are package traits, which XcodeGen can't set, so they're turned on there: TrueHD
  Atmos and DTS:X object rendering are on, for the page's Object audio switch; the Dolby Vision
  ones are off.

### Dolby Atmos

The point of the switch from mpv, which decodes every sound itself and so sends a receiver plain
PCM and never Atmos.

- **E-AC-3 with Atmos (Dolby Digital Plus JOC)**, the Atmos of streaming services and most web
  releases, is copied into the stream AVPlayer plays untouched, and tvOS sends it to the receiver
  as Dolby MAT. The receiver shows Dolby Atmos.
- **TrueHD, DTS and DTS-HD** can't leave an Apple TV as a bitstream, so they're decoded to
  lossless multichannel PCM (up to 7.1), as Infuse plays them, whatever the passthrough setting.
  TrueHD Atmos and DTS:X play as their 7.1, without the objects and heights. A receiver takes PCM
  over HDMI or eARC; a soundbar behind a TV's plain ARC gets stereo.
- **Object audio** (Settings → Audio → Output on the page, tvOS only, off by default, from the
  next video; `patches/web/0012-tvos-object-audio-switch.patch`): the engine renders TrueHD Atmos
  objects and DTS:X heights into the Speakers layout under the switch, 7.1.4 (the default) or
  9.1.6. Since AetherEngine 7.57 it builds that bed from the track's own lossless 7.1 (DTS:X's 7.1
  with its heights folded in), with the objects and heights steering it onto the speakers above
  and around, rather than mixing a decode of the objects themselves. tvOS sends it to the receiver as 12 or 16
  channels of PCM inside Dolby MAT, so it shows Atmos; the receiver fits it to the speakers it has,
  so 7.1.4 is the one for every smaller system. 9.1.6 places objects on wides and middle heights
  instead of leaving the receiver to spread them there. The switch and Speakers are greyed out
  unless Audio channels is on Automatic: 7.1 is a limit too and plays the 7.1, and Stereo or 5.1 mix it
  down. Needs tvOS 26 and a 48 kHz track; anything else plays its 7.1 as above. Dialogue boost and
  night mode keep it: since AetherEngine 7.82 they shape the rendered bed itself, heights included,
  where before they folded it to 7.1 first. With it on, the automatic audio pick prefers a
  TrueHD Atmos or DTS:X track over another format in the same language. The statistics' Object
  audio line shows the bed and the objects playing. On the engine's software player (below) the
  same engine setting also hands an E-AC-3 Atmos track to tvOS's renderer compressed, which
  played nothing when tried (de850fa), so that case may be silent with the switch on. In the
  picture-in-picture window the silent Dolby Atmos stream the engine plays beside a rendered bed,
  so a receiver shows Atmos (`AtmosOutputActivator`), stops: with it, the bed played nothing in the
  window, with or without a display mode switch. Some receivers may show multichannel PCM rather
  than Atmos for the window. Not yet tried on a receiver.
- **(Experimental) Bitstream passthrough** (Settings → Audio → Output on the page, tvOS only, off by
  default, from the next video; `patches/web/0165-tvos-bitstream-passthrough.patch`): AetherEngine's
  `LoadOptions.audioBitstreamPassthrough` sends AC-3, E-AC-3 (Atmos included) and DTS to the receiver
  undecoded, wrapped into IEC 61937 bursts inside PCM, so the receiver decodes them and shows their
  format. DTS-HD goes as its DTS core, and TrueHD decodes as before. The engine's lossless option
  (`audioBitstreamPassthroughLossless`: TrueHD as Dolby MAT over eight channels at 192 kHz, DTS-HD whole) stays
  off: on a Samsung soundbar on the Apple TV's own HDMI the eight channels arrived as "Multichannel PCM" with
  no sound, as on a Denon receiver (AetherEngine#1302), and DTS-HD came as its core anyway. tvOS's audio server
  runs the sample-buffer renderer's queue through its mixer and a time-stretcher even at rate 1, which another
  player writing the same eight channels through Remote IO avoids; the experiments that showed it (HDMI-order
  channel labels, DTS-HD as HBR, varispeed) are on the `exp/8ch-hdmi-order` branches. It plays on the engine's FFmpeg host, also under a picture. Only on HDMI, at speed 1, on VOD,
  with Continuous Audio Connection off in tvOS's Audio Format settings (the switch's help also asks for
  tvOS's Enhance Dialogue and Reduce Loud Sounds off, which process the sound) and without dialogue boost or
  night mode; otherwise the engine decodes as before. It sits right under Audio channels. It and Object audio are never on together: each is
  greyed out while the other is on, Speakers is greyed out unless Object audio is on, and all three are
  greyed out unless Audio channels is on Automatic (a channel limit decodes anyway). Their help says
  why. Stored values stay as they are, and where both are stored on, Object audio wins, in the app too. With it on, the
  Sound card's Dialogue boost and Night mode say, in place of AIOStreams' own last sentence, that either one sets it
  aside. Trailers decode as
  before. While a video is set to go as passthrough, the app leaves the audio session's channel count to the
  engine (`AudioOutput.leavesChannelsToEngine`): the engine keeps no preference for two-channel bursts, and
  the engine's notes measured a preference of 2 turning them into plain PCM at the receiver, where the app
  otherwise asks for every channel on each route change and 1, 3 and 6 s in. The app menu's Dolby primer
  and its pause and play are skipped for it too, as the engine plays its own silent Atmos first. Once the
  engine reports the track decoded after all, the app widens the route again as for any decoded sound.
  The page's passthrough indicator counts DTS bursts as well as Dolby Digital (Plus). Needs AetherEngine 7.84.0 (`Packages/AetherHost`).
- **Binaural for headphones** (patches/web/0172, the Sound card): 5.1, 7.1 and Atmos rendered around you
  on Bluetooth headphones instead of folded to stereo, as the iOS app has. It applies only while such
  headphones are the output, not headphones with Spatial Audio on (AirPods and Beats that have it keep
  Apple's head tracking; ones without it get binaural) and not HDMI, so a receiver keeps passthrough. It follows route changes
  during playback (`BinauralOutput`), and the log and the player's diagnostics say why it's off.
- **What turns Atmos off**: the page's Audio channels set to Stereo or 5.1 (the engine decodes the
  sound to fit), and any output but HDMI, which alone carries Dolby MAT: Bluetooth gets a stereo
  mix, AirPods a spatial render. So does video the engine decodes itself (AV1, which it decodes itself
  on every Apple TV, VP9, or anything with Hardware decoding off): it plays an E-AC-3 Atmos
  track's 5.1 or 7.1 bed as PCM.
- **The audio session** is only activated when a video starts. Activating it at launch, as the mpv
  build did, fixes the HDMI route at what the link reported then, which with Continuous Audio
  Connection off is 2 channels (AetherEngine#24). With it off, the link is still at 2 channels
  as a video starts too, and asking for those 2 holds it there, so the app never asks for 2 or
  fewer: it asks for the full width only once the link offers more than stereo, when the route
  changes and as the picture starts, then one, three and six seconds later. That doesn't always
  get the full width (see Continuous Audio Connection below). The statistics' PCM output is the
  channels sent, not the link's width (32 with the setting on). The app menu's Audio output line
  gives the channels in use, the most the route takes and the number asked for.

For Atmos at all, set **Settings → Video and Audio → Audio Format** to **Auto** (or Change Format →
**Dolby Atmos**) on the Apple TV.

**Settings → Video and Audio → Audio Format → Continuous Audio Connection** decides how decoded
sound reaches the receiver. **Keep it off.** Turn it on only if surround the Apple TV decodes
(TrueHD, DTS-HD, or any track the page reshapes) keeps playing as stereo, and neither the TV's
Passthrough output nor the app menu's Dolby primer (both below) fixes it. With it on, decoded sound reaches the receiver as
multichannel, but it may use the wrong channel mapping, with surround channels playing from the
wrong speakers.

With it off, some setups take decoded sound only as stereo. On a TV and soundbar on eARC that do:

- Sound the Apple TV decodes plays as stereo: TrueHD and DTS-HD, and any track the page's Audio
  channels, dialogue boost or night mode reshapes. The session asks for 8 channels and gets them
  (`preferred=8`), but tvOS keeps the HDMI output at 2 (`HDMIOutput[ch=2]`, `output=2`), so the
  decoded PCM is downmixed. Infuse and Plex users report the same with Samsung TVs and soundbars
  on eARC. E-AC-3 and AC-3 played as a stream copy are unaffected: they reach the soundbar still
  encoded, E-AC-3 Atmos inside Dolby MAT on a 2-channel carrier, and the soundbar decodes every
  channel itself (Dolby's 7.1.4 demo plays in full with the setting off).

  Try the TV first, where the soundbar is connected through it: setting the TV's digital audio
  output format from Auto to Passthrough (the name differs by maker; on a Samsung TV it's under
  Sound → Expert Settings → Digital Output Audio Format) might fix it, without the Dolby primer
  below. On one Samsung TV and soundbar on eARC, with Continuous Audio Connection off, decoded
  7.1 then played as multichannel PCM from the start. Setups differ, so it may not help on yours.
  Connecting the Apple TV to the soundbar's HDMI input, so the sound skips the TV, might fix it too,
  if the soundbar passes the picture on in full: 4K with HDR10 and Dolby Vision, and the frame-rate
  and HDR switching of Match Content. Not every soundbar's HDMI input does.

  A Dolby bitstream widens the link, and it stays wide for the PCM that follows: Infuse played
  TrueHD as stereo PCM, then as multichannel PCM after a switch to the E-AC-3 track and back,
  and this app's TrueHD did too from then on. A second of silent Dolby played before the video
  loaded didn't do it: the load's silence let the link fall back to stereo. So, with the app
  menu's **Turn the Dolby primer on** (off by default, kept across launches, from the next video),
  silent Dolby Digital Plus Atmos (AetherEngine's `silent-atmos.mp4`) plays through every load, a return from
  the background and an audio track switch, and stops a few seconds after the video's own sound
  has started, so the two overlap as in Infuse. That widens the link (the soundbar shows Dolby),
  but the video's player has set its sound output up at stereo by then and keeps it: the soundbar
  showed stereo PCM until a pause and play by hand, then multichannel PCM. When the pause comes
  matters. Paused just as the Dolby stopped, the link was silent for half a second, fell back to
  stereo, and no later pause and play brought it back. Paused while the Dolby still played, it
  stayed at stereo once the Dolby stopped. Paused by hand some seconds after the Dolby had
  stopped, with the TrueHD playing on, it went to multichannel, twice. So the Dolby stops three
  seconds after the first frame while the video plays, and five seconds later a video whose sound
  the Apple TV decodes over more than 2 channels pauses for a second and plays again. The page
  isn't told about the pause. The video also loads paused and waits 3 seconds under the Dolby,
  the page still showing buffering, so the soundbar has switched to it before the video plays.
  The hold alone left the soundbar at stereo PCM; the hold with a pause and play after it gave
  multichannel PCM. A 0.3-second pause two seconds after the Dolby wasn't enough on a Samsung
  soundbar, which needed a second pause and play by hand. Measured from a cold link, with the pause five seconds after the
  Dolby and a second long: TrueHD showed Dolby during the load, then stereo PCM, then
  multichannel PCM after the pause, about eight seconds in, with about three seconds of silence
  as the soundbar switched. DTS and DTS-HD did the same, and so did a return from the background
  and an audio track switch. Not yet
  measured: whether every 7.1 channel reaches its own speaker. The app menu's Dolby primer line says whether the
  Dolby played and whether the video was paused and played, or that the primer is off. Its route reads 2 channels either
  way, so only the soundbar shows whether it worked.
- Picture in picture closes on an HDR or frame-rate video: the window opens, the video goes back
  full screen, then the TV goes to the Home screen.

With it on, both work: multichannel PCM and the window over the Home screen. It may use the wrong
channel mapping, though, which is why it's best off, with the Dolby primer on where decoded
surround plays as stereo. With it on,
tvOS sends all sound inside Dolby MAT, decoded PCM included, which the TV passes over eARC intact;
with it off, decoded sound goes out as plain PCM, which this TV's eARC takes only as stereo. The
picture-in-picture failure is likely, but unconfirmed, tvOS setting the HDMI audio link up again
at the change of sound format as the window opens. `max=32` shows
in the route with the setting off too, so the route doesn't tell the two settings apart. The player's statistics show the track, its decoder and the
output: `E-AC-3 Atmos passthrough` is Atmos on its way to the receiver. The app
menu (hold Play/Pause) and the diagnostics add the audio route and the engine's recent audio log.

When a video freezes or falls behind its sound, the same report has the playback health: the
buffer held ahead (and its lowest in the last 30 s), stalls, dropped frames, the rate the video
plays at against what the source delivered, and producer restarts. A buffer that runs dry with
the source below the video's rate is the network; a full buffer with frames dropping is the
picture falling behind. Those figures cover the last 30 s, so the report also lists the video's last 5
stalls with the figures as they stood when each began, where in the video it was, and a verdict from
them: ran out of data (the source delivered less than the video plays at, or the buffer ran empty),
the picture fell behind with the buffer full, the engine's reader restarted, or the software player,
which keeps only 96 MB ahead. When the engine has said this video that its segment producer ran below
real time at its lower priority (its `pump qos: … staying userInitiated for this session` line, AE#850;
not the everyday `pump qos -> utility` changes, which mean it's far ahead), the verdict names the producer instead of the
source, which it reads only as fast as it produces, and the report says so; on an Apple TV 4K (A15) a
4K Dolby Vision remux with its TrueHD Atmos rendered (**Object audio** on) measured only 1.15 to 1.25
times real time even at the higher
priority, so turning Object audio off is the first thing to try. That line stays in the engine's log
in the app menu. The last 10 stalls across videos are also listed apart from the engine's
log, with the time and the video, so its audio and loading lines can't push them out. Once a video
stops, ends or fails, the report keeps it as **Last video**: its name, how it ended and where, its
tracks, route, playback health and stalls as they stood then. It shows while nothing plays, and stays
until another video stops or the app quits. The engine's log itself keeps only its last 20 audio and loading lines. The source is read over one held connection by default (AetherEngine's
`heldSourceConnection`, HTTP/1.1 only), rather than ranged requests that start again at least
every 128 MB, every dozen seconds of a remux. Either way, a connection that runs below the video's
average rate for 8 seconds while the player waits on it is replaced by a new one (three in a row,
then it rests two minutes), as debrid CDNs often slow one connection and serve a new one at full
speed. The menu's **Use ranged source requests** switches back,
from the next video, and **Hold one source connection** returns to the default.

The menu's **Open the log on a phone…** puts the same report on the local network as a text file,
as tvOS has no AirDrop or share sheet for an app. It shows a QR code and an address such as
`http://192.168.1.20:8080/1a2b3c4d/aiostreams-log.txt`; a phone on the same network opens it, to keep
or send. The address has a random part, works only while that screen shows, and serves nothing else.
Every address in the log is cut to its host and file name first (`https://host/…/file?…`), as debrid
links and server addresses carry tokens in their paths and queries. tvOS may ask the first time for
the app to use the local network.

The menu's **Play a test video…** plays an http(s) link you type (a file or an HLS playlist; the
last one is remembered) in the page's own player, with its controls, track menus, statistics and
picture-in-picture button, and its player settings. The app opens it with an
`aiostreams://test-video?url=…` link, which a web patch adds along with the page that plays it
(`patches/web/0006-test-video-page.patch`); nothing is reported to the server. A video already open
closes first, Back stops the test video, and the menu reports on it as on any video.

### HDR

- **HDR10, HDR10+ and HLG** reach the TV in their own mode. The engine asks tvOS for
  the matching TV mode at the video's frame rate before it plays, and for the TV's own mode when
  playback stops. tvOS only switches with **Settings → Video and Audio → Match Content** (Dynamic
  Range, and Frame Rate if you want that too) turned on.
- **Dolby Vision** reaches a Dolby Vision TV in its own mode; profile 7 plays as single-layer
  profile 8.1. The page's **Dolby Vision** switch (playback settings, Video) turned off plays the
  base layer there instead, from the next video. On a TV without Dolby Vision it always plays as its base layer (AetherEngine's
  `dolbyVisionHandling = .baseLayerOnly`): profiles 7, 8.1 and 8.4 as HDR10 (with any HDR10+
  metadata) or HLG, with no profile 7 to 8.1 conversion and no Dolby Vision work for AVPlayer per
  frame. Profile 5 has no base layer and keeps playing as Dolby Vision, tone-mapped by AVPlayer.
  The **Dolby Vision profile 7 FEL** switch under it (off by default, shown only while Dolby Vision
  is on, from the next video; `patches/web/0039-tvos-dolby-vision-fel-switch.patch`) folds a
  profile 7 video's full enhancement layer into the single-layer 8.1 conversion's luma curve per
  scene, so the TV's Dolby Vision decoder applies most of its effect (AetherEngine's
  `foldsDolbyVisionFEL`, built in through the `DolbyVisionFelCurves` package trait, where it is on
  by default and the app turns it off unless the switch is on). The video stays on the native
  route, so Atmos objects keep playing. The fold holds a group of pictures back, so a start or a
  seek is 0.5 to 4 s slower on an Apple TV 4K (AE#1018), and the engine pauses it by itself on a
  TV without Dolby Vision; profile 7 MEL and other profiles play as before.
- **HDR10 tone mapping** (Settings › Player › Video, Off by default, or 200, 300, 400, 600, 800,
  1000, 1500 or 2000 nits, from the next video; `patches/web/0072-tvos-hdr10-tone-map-picker.patch`): an
  HDR10 video whose declared peak is above the chosen one plays on the engine's software player,
  each frame tone mapped (BT.2390) to that peak, with HDR10 metadata that says it, so the TV doesn't
  tone map a second time (AetherEngine's `LoadOptions.videoProcessing`, #957). Such a video has no
  AVPlayer picture-in-picture and plays E-AC-3 Atmos as its channel bed. Dolby Vision, HDR10+, HLG,
  SDR, trailers, and titles within the peak or without metadata keep their route; the engine logs
  one `[VideoProcessing]` line why, and turns the tone map off for a video the Apple TV falls behind on.

### The renderer

What changed from the WebKit builds, on this branch:

- **Gone with WebKit:** `AIOWebView`, `BridgeScript`, the art the app drew beneath the page (backdrop, wash,
  theme background, trailer shades), the app's artwork cache and picture fitting, its remote and keyboard
  screens, and the 41 web patches that only worked around WebKit's memory limit or tuned that art. The page
  draws all its own art. See `patches/web` for the 52 that remain.
- **Kept, in the renderer's bridge:** the update notice setting, the player's picture-in-picture button, the
  `player-load` framing and `hello`.
- **Back after going with those patches** (`patches/web/0187-tvos-small-things-the-webkit-patches-also-did.patch`):
  a row's cards are numbered (`data-index`) for themes, and a catalog nothing shows keeps only its first two pages.
  The docked preview is measured only for scrolls that move it, upstream's own since `6630935`. In the bridge: `data-tvos` on the page for custom CSS,
  and the Casual and Cursive subtitle fonts in the page's previews (`app-fonts/`, `scripts/fetch-web.sh`).
- **The artwork background:** a wash finished after focus has moved to another card is kept for later, not
  shown (`patches/web/0186-tvos-the-wash-keeps-up-with-the-remote.patch`). In a dialog (the versions dialog), its box
  is as tall as the screen from the dialog's top, trimmed by the dialog: stretched to the dialog's edges it
  stopped about 50 px short of the bottom on the TV, though not headless. Its backdrop came up to 20 s
  late behind the posters still loading, which the renderer's v0.7.0 fixes, loading the newest pictures first.
  It also keeps up with the remote (`patches/web/0186-tvos-the-wash-keeps-up-with-the-remote.patch`): the page
  makes a wash as focus lands on a card, not half a second later, with the next card's the same way, and the ones
  beside it once its own shows. It shows after 350 ms on a card (500 upstream) and fades in 350 ms (600), and the
  page keeps the last 40 it made rather than all of them.
- **The Live TV guide's rows jump** a row at a time, as in WebKit (`patches/web/0112`). A slide was tried again
  here, and its text shook on the TV beside a channel playing in the preview, just as it had there.
- **Up a long grid** stops at every card (`patches/web/0190-tvos-a-long-grid-stops-at-every-card.patch`). The web
  app marks a grid's cards off the screen for the arrows to skip, and once more titles had loaded, the older cards
  kept the mark for good: on the way back up focus slipped sideways, then jumped to the page's top.
  A held Up could also outrun the marks and the drawing of the next row, with the same end; it now waits for the
  row (`patches/web/0190-tvos-a-long-grid-stops-at-every-card.patch`).
- **The arrows are the app's own**, as in the WebKit app (`RemoteInput`): a swipe up or down moves one row, or two when
  it's long, across it moves as many posters as its length, and a held edge repeats. The renderer's come from tvOS's
  focus moving through an invisible grid, which goes by a swipe's speed, and quick swipes put that in tvOS's fast
  scrolling. While the page has the remote, `AppWindow` keeps the arrows and swipes from tvOS and gives them to the
  page through the bridge (`arrow`). A held edge's repeats are presses of their own, as the page drops about half of
  those marked as repeats.
- **Scrolling by held or quick steps** goes at one even speed (`patches/web/0184-tvos-quick-steps-scroll-at-one-even-speed.patch`):
  the focus grid sends every step as a press of its own, never as a held key's repeat, so the page eased each
  row to rest and a long grid surged with every one. Steps under 320 ms apart now carry one motion on from its
  place and speed, held until the next is due, then coast to rest. It's worked out per step and played by the
  renderer, so it costs the page nothing per frame. Rows sideways take it too.
- **Title art and the hero's art**, without the artwork background, lose the 2 px fade at their bottom: the
  renderer's gradient mask left the 3 rows above it unshaded, a bright line along the art's bottom. The fade
  is upstream's guard against GPUs that draw the art's last row past the shade, which the renderer doesn't
  do. With the artwork background the shades are see-through and that mask is the art's whole fade into
  the wash, so it stays.
- **A trailer behind the page** (a card's, the hero's, a title page's): upstream masks a hole in the page's
  background for it with an SVG picture, and on the TV the background still covered the trailer. The renderer
  draws that hole right when tested headless, so the cause is somewhere else, not yet found. Here the page draws
  its background, artwork included, in pieces around the trailer, and two more over its bottom and start that
  fade out as upstream's hole does with the artwork background on
  (`patches/web/0185-tvos-trailers-behind-the-page.patch`). The app draws the page's colour behind the
  video (`tvos-page-color`) and clips the video to the trailer's spot, which upstream makes it larger than (2.39:1
  across the hero, to crop a trailer's own bars; `patches/web/0185-tvos-trailers-behind-the-page.patch`).
- **The hole** for a docked preview or a trailer is the renderer's own `cut`, not a mask on the view
  (`VideoStage.cut`). A moving box has its hole stepped every frame along the box's move.
- **The remote's extras, in the bridge:** Left from the first poster of a grid's line (Discover, Favourites)
  goes into the navigation rather than to the end of the line above, and Right comes back to that poster. A
  swipe's arrows are told from a click's for Live TV (`__aioTV.swiping`, patches/web/0135): the app
  says which with each arrow.
- **Searchable lists** (the pickers with up and down carets): cmdk takes OK in their search field to pick the
  highlighted entry, so the renderer never opens its keyboard there. As in the WebKit app, OK picks the
  highlighted entry, and with nothing highlighted opens tvOS's full-screen keyboard (`FieldKeyboard`); so does
  Up from the top entry, but not a held Up. The keyboard types into the field as it goes (`tvos-keyboard`).
  The keyboard's own presses come on to the app's screen as well, and OK on a key picked the first result: while
  anything is over the page, the page gets no presses (`MainViewController.isCovered`).
- **Custom CSS off** (`App/Web/CustomCSS.swift`): the renderer shows one page a launch, so in place of the WebKit
  app's Reload without custom CSS, the app menu has "Turn off custom CSS", from the next launch until it's turned
  back on there. A launch that ends before its page has run 20 s turns it off for the next, which says so; leaving
  the app in that time doesn't count.
- **Not there yet:** Font from a link (it needed WebKit's scheme handler).
- **The Search page's keyboard is in the page** (`App/Input/SearchScreen.swift`, first made for the WebKit app's
  `feat/native-keyboard`): tvOS's search keyboard, embedded over the page for as long as Search shows, with either of
  tvOS's keyboards (Settings → General → Keyboard) and either navigation. The page hides its own title and field and
  makes the room (the search part of `RendererBridge.swift`), with its own background, artwork included, behind the keys.
  - **Linear keyboard:** one row across the top, beside the sidebar 72 pt down, as Tubi's is, or under the top bar. The
    page's content goes below it. What fits on the first screen is shown with the keys over it, and further down they
    scroll off with the page: the page tells the app each frame how far up it's drawn (`tvos-search-scroll`).
  - **Grid keyboard:** a column next to the sidebar, or under the top bar at the page's left (on the right for a
    right-to-left page). The content goes beside it, in fewer columns, and scrolls while the keys stay. A gradient mask
    keeps rows that slide along from showing under the keys. (The renderer draws no `clip-path`.)
  - **Which keyboard:** tvOS doesn't say, so it's measured once drawn, and laid out again if it isn't the one drawn last
    time. That, and where tvOS put the grid, are remembered (`KeyboardMemory`), so it happens once.
  - **Recent searches and suggestions** are one row of pills that scrolls along, first under the linear keyboard or
    beside the grid, with Clear all at its end; holding OK on a recent one removes it
    (`patches/web/0192-tvos-search-terms-in-a-row-of-pills.patch`). A picked one goes into tvOS's field too.
  - **No field before the keys:** the page hides its title and field as soon as it asks for the keys, with
    its content clear of where they were last time (saved in the page's storage), rather than once the app has
    measured tvOS's keyboard, a couple of seconds later. With no keys within 3 s, its field shows again.
  - **The remote:** off the keys, Down (linear) or across from the last column (grid) goes to the first pill or result;
    Up from the results' top row (linear), or back across from their first column (grid), returns. A held key stops at
    the grid's edge rather than going past it. Toward the sidebar from the first key opens it, and the keys fade; away
    from it, or Back, returns. Up from the keys goes to the top bar, and Down returns. Back in the results goes to the
    keys, and from there to the navigation. Back from a title goes to the result that led to it. Play/Pause switches
    tvOS's keyboard, and held it opens the app menu.
  - **Back from a title**, the keys fade in once the result has the remote (`veilKeys`): tvOS gives it to them first as it
    draws them, at the screen's top, which showed as a flash. tvOS draws a frame as it shows its keyboard, whole
    whatever is set on its views, so a still of the page lies over them for that long, in a window above (`coverKeys`).
    Back to a lower row, they go up with the page only once tvOS has let go of them: moved as focus left them, tvOS
    moved them up as well, by their own height (178 pt in the simulator's log), and over the page's top they then lay on
    the top bar until they had focus again.
  - **As Search goes**, tvOS empties the field and fades its keyboard out over the page that comes next, for about a third
    of a second. Its views are hidden for a second, or until another field is typed in (`SearchScreen.hideForNow`).
  - **The keys' edges:** tvOS's keyboard is one item to tvOS's focus system. A move between keys is a focus update; a
    click off its edge makes none, and is told by that 0.35 s later (`awaitEdge`), and a swipe by tvOS finding nowhere
    to go (`keysBlocked`). A swipe can't open the sidebar. The window sees the presses first (`AppWindow`).
  - **The keys stay on screen** while the results have the remote. tvOS puts its search keyboard away as focus goes
    into a scroll view, which the renderer's focus grid is, so on Search a plain view (`FocusHold`) has it instead.
  - **The top bar** scrolls off with the page, as on the web app's other pages. What fits on the first screen is reached
    without the page moving, so it stays level with the keyboard's field until then (`keepAtTop`).
  - **Menus and dialogs:** tvOS draws its keyboard over the whole page, so the keys fade for one that lies where they
    are, and stay for one that's clear of them, as a result's menu mostly is.
    One that opens from another, as a playlist's Delete does from the Playlists panel, leaves them faded while either lies
    over them.
  - **Another Search page:** the Search tab, pressed on Search, opens a new one over it, and Back takes it off. The keys
    that are open go on in it (`moveKeys`).
  - **Another field's keyboard:** tvOS has one keyboard, so while a playlist's name is typed over Search the search's keys
    leave it alone (`stepAside`), and they're built again after, as tvOS doesn't draw them again itself.
  - **The field's hint** ("Hold to dictate") shows while the field is empty and makes way for what's typed (`fitField`).
  - **Focus the page moves itself:** it puts focus on its tab, or on a first result, each time what's typed goes into
    its address. While the keys have the remote the bridge undoes that.
- **Where it comes from:** `scripts/fetch-renderer.sh` downloads `renderer-apple.zip` from a release of
  [AIOStreams/renderer](https://github.com/AIOStreams/renderer) (`v0.9.0`; since v0.7.0 it has the fixes the app
  first took from the fork mickey2266/renderer). It checks it against the release's `SHA256SUMS`, and puts
  `Renderer.xcframework` and its `renderer-licenses.json` in `build/`, which `project.yml` embeds; CI runs it before generating the
  project. The renderer's own build takes a Mac with Xcode and Rust nightly. It's AGPL-3.0-only, like the
  torrent and usenet engine.

#### Renderer workarounds

Bugs found in AIOStreams' renderer up to v0.7.0 and not checked again since, worked around in the app:

| Bug | Workaround in the app | Where the fix belongs |
| --- | --- | --- |
| A 2 px gradient mask at a box's bottom leaves the 3 rows above it unshaded by its children | The bridge drops that mask from title art and the hero's art without the artwork background (with it, the mask is the art's fade) | `crates/paint` (the mask's fast path) |

Not found to be the renderer's: a trailer covered by the page's background (upstream's hole draws right in the
headless renderer; the page draws its background around a trailer instead, which stays). Not the renderer's: the artwork background trailing a card behind (the web app shows a wash made after focus
moved on; `patches/web/0186-tvos-the-wash-keeps-up-with-the-remote.patch`), a searchable picker's OK, which cmdk takes so the renderer's keyboard never opens (the web
app's; worked around in the bridge), and the iOS players, picked by a user agent the renderer reports as an
Apple TV (`patches/web/0019-tvos-external-players.patch`).

### Subtitles

The engine decodes them, text, ASS and PGS, DVB and DVD pictures, and the app draws them over the
video (`App/Player/SubtitleOverlay.swift`). Text takes the page's style: colour, outline,
shadow, box, size and position, in the units the page sends for mpv. Pictures (PGS, DVB, DVD)
keep the disc's look and place, drawn 20% under the disc's size at Normal and scaled by the
page's subtitle size, which the player's controls step too.

ASS and SSA go to libass (`App/Player/AssRenderer.swift`, from
[swift-libass](https://github.com/mihai8804858/swift-libass)), as mpv drew them: the file's
styles, positioning, animation, karaoke and drawings. Dialogue is drawn at the file's own
size at the page's Normal and scaled by the page's subtitle size from there, as the Android app and mpv do; signs keep theirs. Fonts
come from tvOS through CoreText, from a script's own `[Fonts]` section and from the fonts attached
to an MKV, which the engine hands over and libass is given as the track asks for them. When the page forces its style on ASS (Apply to styled subtitles too), libass
puts it on the dialogue, as mpv does, and signs keep their own look.

libass draws in the screen's own pixels, 3840x2160 on a 4K TV, whatever the video's size, so outlines
and small signs are sharp. Only the areas with something in them are blended, each into a picture of
its own (`AssBox.areas`), and dimmed for HDR as they are.

It draws up to 2.5 s ahead of the video, as the Android app does (its `AssSurface`), so a sign that takes long to draw
is ready as it's due and heavy typesetting keeps up with the text it covers. The Android app draws the moment of each
of the video's frames; here a picture is drawn as a line starts or ends, and for each frame only while one that moves
shows, as nothing changes between (`AssTimeline`). A seek, or a change of the subtitles' size or place, starts the run
ahead over (`AssMoments`), and what it holds is limited to 96 MB, less on a 3 GB Apple TV. When three frames in a row
take over 33 ms and still weren't ready as they were due, it draws at 1080p, which tvOS scales up, until
10 s have gone by with only quick ones (`AssPace`). Both changes are in the subtitle log, and
`[subtitles] slow` says how many slow frames showed late, and what size the slowest were drawn at.

The engine's clock is read about every 0.1 s, so on its own it would draw ASS animation, fades and
karaoke at 10 frames a second and show or remove each subtitle up to 100 ms late. While the video
plays and a subtitle is selected, a display link runs the time on from the last reading at the
video's speed, so libass is asked at the display's rate; each reading takes over, and the run-on
goes no further than 0.3 s past it (`SubtitleOverlay.setPlaying`).

The page's subtitle mode picks the file's own track as mpv's options would, with the page's reading
of what is forced (`subtitleType` in its `lib/subtitles/tracks.ts`): a track the file flags forced,
or whose title says forced or signs and songs, which anime releases often leave unflagged, and never
one titled commentary. That forced track is taken in the audio's language, else in a subtitle
language the page lists (an English Signs & Songs track over Japanese audio), else with no language
(`AetherPlayer.pickSubtitle`). The page's own correction after the app's pick only refines a track
that is already on, so it can't find one the app leaves off. A subtitle delay also goes to the
engine for the software player's picture-in-picture window (`setSoftwareSubtitleDelay`), except in
an Xtream catch-up; AVPlayer's own subtitle renditions in its window can't be moved.

The page's automatic subtitle sync lines an added subtitle (an addon's, the server's or your own)
up with one of the file's own tracks. The app answers its `player-subtitle-lines` asks: the engine
decodes that track on its second subtitle channel, without drawing it, and the app sends the page
each line's start and end as it comes. A file with no subtitles of its own has nothing to sync
against.

The page's Add subtitle file picker offers the files the app reads: srt, vtt, ass, ssa and sup. The
Android app also takes a `.sub`, which the app doesn't, so the page doesn't offer it
(`patches/web/0134-tvos-subtitle-files-the-player-reads.patch`).

### Trailers

YouTube trailers play in the player. The app asks YouTube's player API for the video's stream, as
AIOStreams' desktop and Android apps do (`App/Player/YouTube.swift`). Where YouTube gives none,
the page opens the trailer's link, which goes to the YouTube app if it's installed.

Trailers can also **play by themselves** in a card you rest on, the hero and title pages (Settings →
Interface → Trailers, **Play by themselves**). They are off by default on a new install; an install
that already had a server saved when it updated keeps them as they were
(`patches/web/0121-tvos-trailers-dont-play-by-themselves-on-a-new-install.patch`). The **mini player**
plays on in a page's preview. Both draw the app's
video in a box of the page: the page sends the box (`player-frame`), the app moves the video and its
subtitles there under the page, and cuts a rounded hole through the page where it should show
(`App/Player/VideoStage.swift`), as the Android app does. The bridge says it can (`miniPlayer`);
without that the page never starts a trailer by itself. A trailer that plays in a box keeps the
TV's display mode rather than switching it for Match Content (the bridge marks such a load
`framed`), so resting on a card never blanks the screen. A TV has no corner card to drag, so the
app sends the page no taps or drags on the video; the remote's presses reach the page as keys.
tvOS's **Reduce Motion** stops trailers from starting by themselves, as the page asks.

A trailer plays on **AVPlayer from its own address** wherever AVPlayer can open it (YouTube's HLS,
or an address naming HLS, MP4, M4V or MOV), as another player would; the page marks a trailer's
load (`patches/web/0102-tvos-player-load-says-more.patch`). Remuxed by the engine, a trailer
file's closed captions never reached AVPlayer, so the player listed no subtitle track for them. In
the trailer player the app picks a track by the page's subtitle mode, again once AVPlayer has listed
its tracks; a trailer playing by itself shows none, with AVPlayer's own pick by the system's caption
settings turned off too. Matroska, WebM and the like stay on the engine.

The app menu (hold Play/Pause) and the diagnostics have a **Trailer log**, for a trailer that doesn't
start by itself. Its lines come from three places:

| From | What it says |
| --- | --- |
| The page (`patches/web/0162-tvos-trailer-log.patch`) | For the hero, cards and title pages: what holds trailers back (the setting, Reduce Motion, data saver, a covered page, a video playing, a watch party). For each title: its trailers, which one it tries and from where (YouTube's ID or the host), and whether it played, played out, failed or was stopped. |
| The home hero | Lines start `home hero`, or `home hero (follows focus)` where the hero shows the card with focus. Why it waits: a trailer plays only for a title you went to (left, right, a dot, or coming up into the hero), not for the one it opens on, and only while it has focus. |
| Title pages | Lines start `title page`. Why one waits: the title lists no trailer, it already played this visit, or it starts after 4 s without a press at the top of the page. |
| Cards | Lines start `card`. Each card's wait and start. These go to a **Card trailer log** of their own, so scrolling a row doesn't push the hero's and title pages' lines out. |
| The app | Each YouTube lookup, client by client, with its time, and each load and failure in the player, with the host and where it plays (the page sends that with the load). |
| Stuck | A trailer that hasn't shown 8 s after it started loading: whether it opened, had a first frame, and was waiting for data. |

Trailers don't all come from YouTube: a server's own trailer files and other sites' links show by their host.
Addresses in these lines keep only their host, and keys and tokens (Jellyfin's `api_key`) are removed, as the report can be sent to a phone.

### Seek-bar thumbnails

Seeking shows a picture of the keyframe at or before the position, over the seek bar and in the
remote's scrub row, as in AIOStreams' desktop and Android apps. The app answers the page's
`player-thumbnail` asks the way those apps do: the newest ask wins, the picture on screen isn't
sent again, and each picture is a 384-pixel-wide JPEG sent to the page as a `data:` address (the
newest 256 are kept).

AetherEngine's `FrameExtractor` makes them (`App/Player/Thumbnails.swift`): a decoder of its own on
the file that seeks to keyframes, tone maps HDR and Dolby Vision to SDR, and holds back while the
playing video is short of data. Asks are rounded to the second, so the scrub row's repeats come
from what's already made. It closes after 45 seconds without an ask, and opens the file again on
the next one.

### Picture in picture

While a video plays, the **picture-in-picture button** at the end of the player's bottom row moves
it into a small window, and the app steps back to the Home screen; the video keeps playing over the
Home screen and other apps (`App/Player/PictureInPicture.swift`). This is the Android app's
picture-in-picture, always offered: the page's Android app section, with its switch for it, is
hidden here. The page hides its player while the window shows. tvOS only starts it from inside an app, so
the bridge script adds the button to the page's controls, in the look of the page's own.

- The window holds AetherEngine's AVPlayer layer (`nativePlayerLayer`), and its play/pause and
  skip buttons drive AVPlayer directly; the page catches up when the app is back.
- Only videos the engine plays through AVPlayer get the button. One it decodes itself (its
  software route) draws into a sample buffer display layer, which tvOS never puts in the window
  (Apple feedback FB9751461, which also kept mpv out).
- Text subtitles show in the window through the engine's native subtitle rendition
  (`prepareNativeSubtitles`), selected only while the window shows; picture subtitles (PGS, DVD)
  and ASS styling don't, as the app's overlay can't leave the app.
- An HDR video, or one at its own frame rate, has the TV in a mode of its own, and tvOS gives the
  Home screen its mode back when the window opens. Done there, in the background, that switch left
  the window's video paused for good, so the app switches first: it drops the engine's display
  criteria, waits for the TV to settle (the screen goes black for about 2 seconds, in the app),
  plays the video again if the switch paused it, waits until it plays (and half a second more),
  then opens the window. Opened a hundredth of a second after the play, the window began to start
  and tvOS never said it showed, so the app stayed in front instead of going to the Home screen;
  if tvOS stays silent 2 seconds on and the window shows, the app goes anyway. The criteria go back when
  the video returns to the app. Only a video that switched the TV when it started does this (the
  app watches tvOS's mode-switch notifications); the rest open the window straight away.
- Opening the app again, or the window's full-screen button, puts the video back in the app. tvOS
  ignored the app's ask to close the window made the moment it was back (the window stayed over
  the app), so it asks 0.6 s later, and again every 0.6 s while the window shows, four times at most.
  Closing the window pauses the video, as on Android. Only a return from the background counts
  as opening the app again: tvOS takes focus from the app and gives it back while the window
  settles, and when it ignores the first Home screen ask (often just after a mode switch), and
  taking that for a return put the video back full screen just as the app left for the Home
  screen.
- The app has the `audio` background mode, which tvOS needs to keep playing in the window, and the
  engine keeps its session through the background while the window shows.
- The audio session's long-form audio policy, which the app and the engine declare on tvOS for
  HDMI, doesn't block the window here; it blocks picture in picture only on iOS, where the engine
  declares the default policy instead. If tvOS doesn't allow the window within 4 seconds, the
  button says it isn't available.

### Torrents and usenet

Torrent and usenet versions stream from the Apple TV itself, through the engine AIOStreams' Android
and desktop apps run ([AIOStreams/engine](https://github.com/AIOStreams/engine)'s `host` crate,
built from `Engine/` by `scripts/build-engine.sh`). The bridge offers both to the page, so it asks the
server for those versions (**Settings → Player → Streaming** turns them on), and the page opens each
with `stream-open`, which the engine answers with a loopback address for the player.

- tvOS takes a suspended app's sockets, the engine's loopback server among them, so the engine stops
  as the app leaves the screen, unless picture in picture keeps it playing. Back in the app, the page
  opens the version again where it was (`patches/web/0110`); the player doesn't reload the old address.
- A WireGuard file (**Settings → Player → Streaming**, VPN) is pasted, as tvOS has no files to import.
  The Apple TV's keyboard takes it as one line, so the page puts its line breaks back before it saves it
  (`patches/web/0158`); otherwise its `# Device:` comment would hide the settings after it from the engine.
- The app ignores SIGPIPE, which a write to a closed socket would otherwise end it with, and the engine's
  C functions catch a panic rather than let it end the app.
- The engine is sized by the Apple TV's memory (`EngineStreams.profile`). With 4 GB (the Apple TV 4K
  from 2022) it runs the engine's largest profile, `server`: 512 MB of torrent pieces in memory,
  about 30 s of a remux ahead of the player, 120 peers while a stream starts and 50 once steady. With
  less (the earlier 4K's 3 GB, the Apple TV HD's 2 GB) it runs the desktop app's: 128 MB, 100 then 40
  peers. Usenet keeps 256 MB of articles with either. The TV profile the Android app gives a TV is
  sized for Android TV's sticks: its 48 MB let the engine fetch only about 29 MB ahead of the player,
  a few seconds of a remux, and torrents buffered where the desktop app played them through. Upload
  stays as the page sets it; the disk cache is the page's Keep on disk, 2 GB by default on the Apple TV,
  capped at a quarter of the free space.
- The engine is built from its v1.2.12 tag with `Engine/patches/` applied. Since v1.2.5 it polls with no timeout
  while no timer is set; v1.2.4 asked kqueue for one Darwin refuses (`EINVAL`), which stopped the
  usenet engine on its first idle turn and left streams on "Reading the release", and patch `0001`,
  which capped that wait at an hour, is gone with it.
  - `0002` reads the router's address from the routing table through `sysctl`, where the engine had
    none on Apple systems, so it can ask the router for a port by NAT-PMP or PCP. It matters only with
    **Incoming connections** on and no VPN; UPnP needs multicast, which a sideloaded app can't use.
- The app menu's report has a **Torrent and usenet engine log** section: the engine's own lines, the
  type of each message the page sends (not its contents, which hold the usenet servers' passwords),
  and each message the engine sends back, apart from its stats.

### Top Shelf

With the app in the top row of the home screen, the Top Shelf shows **Continue Watching** and
**Next Up** from your Jellyfin server, by default. The page already builds this list for Android TV's Watch Next
row (the home page's resume points and next episodes, 10 at most) and sends it as a `watch-next`
message whenever it changes, and an empty one on sign-out. The app saves it in an App Group
container it shares with its Top Shelf extension (`TopShelf/`), and tells tvOS to ask the extension
again.

- With the page's setting that merges Next Up into Continue Watching on, the Top Shelf shows the
  list as one **Continue Watching** row, in the home page's order, as the home page does. The page
  says so with the list (`merged` on `watch-next`, `patches/web/0181-tvos-top-shelf.patch`)
  and sends it again when the setting changes.
- **Top Shelf**, in a Home screen card of its own after the Home card in the settings, a setting
  of the Apple TV app's own for this Apple TV, picks how it shows them: as **Thumbnails**, each title's landscape picture (the
  default), as **Posters**, each movie's or show's poster (an episode shows its show's), as a **Carousel**,
  or Off, which leaves the Top Shelf image. The page sends the choice with the list (`shelf` on `watch-next`, and
  each title's `poster`, `patches/web/0181-tvos-top-shelf.patch`).
- **Carousel** shows the same titles full screen, as the TV app shows its own (`TVTopShelfCarouselContent`,
  `.details` style, which lays no button over the picture), in the list's order. The app draws each title's picture itself, as NuvioTVOS does
  (`App/Support/TopShelfCarousel.swift`): the movie's or show's backdrop without its title, darkened toward the
  left, with the title's logo at the same place on every one (120 points from the left, centred a quarter of
  the way down), or its name in large type without a logo; never an episode's still. It draws them at 3840 by
  2160 into a `Carousel` folder in each App Group container, named after what they're drawn from, and the
  extension shows them; until a picture is drawn, the landscape poster stands in.
  A picture that couldn't be fetched is tried again with the next list and when the app is next opened, and
  setting the Top Shelf to something else takes the pictures away. With "Blur episodes you haven't started" on,
  such an episode's name and overview stay out of the list. Focused in the shelf, the
  title shows the row it's from and the episode (`Continue watching · S1 E3`), its overview and running time.
  The page sends each title's `backdrop`, `logo`
  and landscape poster `art`, and its overview as `description` (`patches/web/0181-tvos-top-shelf.patch`).
- Selecting a title opens its page in the app (`aiostreams://item/…`); Play plays it, from where it
  stopped (`aiostreams://play/…`). The carousel has a button for each:
  Play, and More Info for the title's page.
- The list is as of the app's last run: the page asks the server again a couple of seconds after
  the app leaves the screen, and the app stays awake that long.
- With nothing to show, or no list from the app where the extension can read it (the app not yet
  opened, or no App Group in common), tvOS shows the Top Shelf image instead. Each time the extension
  reads a list it keeps a copy in its own container, which a re-sign that renames the App Groups
  leaves alone, and shows that copy until the app saves a new list (as after an update).
- The App Group is `group.io.github.aiostreams.tvos`. The CI build ad-hoc signs the app and the
  extension with it, so a sideloading tool can carry it over when it re-signs. Some tools swap it
  for generic groups (`group.<hash>.1` to `.5`) in no set order, so the app writes the list to every
  group it's signed with, and the extension reads the newest copy from any of them.
- The app menu (hold Play/Pause) and the diagnostics the page asks the app for have Top Shelf lines:

  | Line | What it says |
  | --- | --- |
  | Top Shelf | The app's App Groups and their containers. |
  | Top Shelf extension | Whether it's in the app (a sideloading tool can remove it), and how many of its profile's App Groups it shares with the app. |
  | Top Shelf IDs | Both bundle IDs, whether the extension's profile covers its ID, and when the profile ends. |
  | Top Shelf asked | When tvOS last asked the extension, how many titles it showed, and why: no list, off, the list it read, its style and rows, and how many had a picture. The extension can only say so through a group it shares with the app, so "never" with none shared points at the signing. |
  | Top Shelf list | The last list the page sent: titles, style, one row or two, whether it saved. |
  | Top Shelf pictures | Each kind's count by https or http, hosts, and how many carry a key in the address. tvOS fetches the pictures itself, so one it can't reach shows blank. Addresses aren't shown. |
  | Top Shelf picture check | After a new list saves, the app fetches the first picture the Top Shelf would draw and notes the answer (HTTP status, type, size, or the error). One that fails here fails for tvOS too; one that loads here can still be refused to tvOS, as over http. |
  | Top Shelf log | Dated, and kept across launches: each list the page sent (how many to resume and next up), or why it sent none (a row that didn't load, or a page that can't send one), where the app saved it, the picture check, and a change of row-title language. |

  If tvOS never asks, restart the Apple TV once after installing.
- The extension needs a profile of its own, for an App ID under the app's with the same App Group.
  A certificate with one explicit profile signs both with the app's App ID, and tvOS doesn't run
  the extension then.
- The extension links with `-e _NSExtensionMain` (`project.yml`). On Xcode's own entry point it
  exits as tvOS starts it on tvOS 27.2, and the Top Shelf shows only its image. With this one, an
  update sent while the app sat in the top row once failed with "Connection refused (os error 61)";
  builds then all had the same build number, and each now has its own. If an update fails that way,
  move the app out of the top row, update, and move it back.

### Memory

The renderer runs in the app's process, so the app's own footprint holds the page too. The app menu's
report shows it now, its largest since launch, and its size each minute for the last 30 minutes, with
whether a video was loaded (`MemoryLog`). `scripts/sysmon-watch.py` streams the same footprint from a
computer, about once a second. The renderer lets go of what it can at a memory warning by itself.

### Posing as the Android TV app

The web app picks its behaviour from the bridge's `platform`, and only knows `android`, `windows`,
`macos` and `linux`. To leave the AIOStreams repo untouched, this app reports itself as the Android
app on a TV (`platform: 'android'`, `tv: true`). That gets the TV layout, remote navigation, the
Back behaviour and the bundled-player path. It also means:

- Jellyfin lists the device as **AIOStreams Apple TV** (`patches/web/0007-tvos-says-it-is-the-apple-tv-app.patch`),
  where the Android TV app is **AIOStreams Android TV**. It's the client name the server sees too
  (`X-AIOStreams-Client`), so a config expression written for Android TV doesn't match it.
- The bridge also says `appleTv: true` (`patches/web/0007-tvos-says-it-is-the-apple-tv-app.patch`),
  and declares its player's features and settings (`player` in `RendererBridge.swift`), which the page
  shows the player settings by. Those that do nothing here aren't declared, and don't show:
  - The Android app's updates (none here), **Play in the background** (leaving the app pauses the
    video), the mpv.conf editor and its shader files, and **Picture-in-picture**, whose button the
    player always shows. The app's section in Settings, **tvOS app**, has **Update notices**, as the iOS
    app's does, and **App log**: Open shows the
    app menu's full log as a QR code for a phone (`patches/web/0171-tvos-app-tab-opens-the-log.patch`),
    and Send report, where the server takes reports, sends the same log. A report stays on the user's
    server: the app has no "Also send to the developer" switch and never sends one on, as upstream's
    developer doesn't make this app (`patches/web/0173-tvos-reports-never-forwarded.patch`). The iOS app
    does the same (`web/ios-host.patch`).
  - **TV layout**: always on (`patches/web/0170-tvos-always-laid-out-for-a-tv.patch`).
  - **Match the video's frame rate**: tvOS's own Match Content decides.
  - **Tunneled playback**.
  - **Engine**.
  - **Cache size**: the player always uses Automatic, and a size picked before is ignored (the app
    declares no `cache-size` setting in its bridge, `RendererBridge.swift`).
  - **Pass surround audio through** and its formats: an Apple TV copies Dolby Digital (Plus) and
    decodes the rest to PCM whatever is asked.
- Settings → Subtitles' **Brightness over HDR video** (AIOStreams' own setting, kept on this Apple TV
  only, 100% down to 40%, by default 80% on a TV) is how much of their light subtitles keep while the TV
  shows a video in HDR10, HDR10+, HLG or Dolby Vision, where white text drawn at the white tvOS maps the
  app's picture to can glare against a dark scene. SDR videos keep full brightness. Text subtitles,
  Blu-ray and DVD pictures and styled (ASS) subtitles all dim, keeping their transparency; the
  percent scales their colour values, as the web player's does, so a setting dims as much as it does
  there (`SubtitleOverlay.brightness`; before 1.4.3 it was the percent of the light, which dimmed
  less: 40% kept about two thirds of the colour values). The page sends it
  to the app's player (`patches/web/0126-tvos-subtitle-brightness-in-hdr.patch`); the app had its own
  HDR card with a slider before AIOStreams added the setting, under the same saved key, so a value
  set there carries over if it's one of AIOStreams' choices.
- Settings → Subtitles has no **Font file** row: tvOS has no files to pick a font from, and the app's
  player draws in its own fonts (`patches/web/0158-tvos-no-files-to-pick.patch`). A font
  file chosen on another device and synced as the font shows here as the default.
- Settings → About names the app's version **tvOS app**, and its Credits list AetherEngine as the
  player, with FFmpeg, dav1d, libdovi, LibTrueHD, libzvbi, libass and VideoToolbox, rather than mpv
  (`patches/web/0007-tvos-says-it-is-the-apple-tv-app.patch`). Its **Source code** link opens this
  repository, `mickey2266/AIOStreamsTVOS`, rather than AIOStreams'
  (`patches/web/0007-tvos-says-it-is-the-apple-tv-app.patch`).
- The settings the app adds or words its own way (the About lines above, Object audio and its
  Speakers, (Experimental) Bitstream passthrough and its notes, Apply to styled subtitles too's help,
  Anime upscaling's help, Upscale other video, Upscale 1080p video, Upscale live channels, Dolby Vision profile 7 FEL, HDR10
  tone mapping) are in the languages the web
  app has catalogs for, from the app's own catalog (`src/lib/hosts/shell/tvos-text.ts`,
  `patches/web/0002-tvos-own-settings-text.patch`, and each later patch adds its own lines) rather than Weblate's, so upstream's
  catalog changes never conflict with it. A language without a line there falls back to British
  English, as the web app does. The translations are machine-made, matched to the terms each
  language's catalog already uses, and unreviewed by native speakers. The app's own screen for a web
  link (its QR code, `LinkScreen`), the update notice (`UpdateNoticeText`), the Top Shelf's row
  titles (`TopShelfText`, saved for the extension with its list) and the player's
  picture-in-picture button are in the same languages, following the page's language, which the
  bridge script reports as the web app sets it (`tvos-language`, `AppLanguage`). The Top Shelf and
  the button use the web app's own catalogs' words where they have them.
- A web link the page opens, such as Settings → **Donate**'s GitHub Sponsors and Ko-fi buttons,
  About's links and credits, or Account's configuration page, shows on the app's own screen as a QR
  code for a phone's camera and as text (`LinkScreen`), as a TV has no browser to open it in. Done or
  Menu closes it.
- **Anime upscaling** (Settings → Playback → Video) uses AetherEngine's line-art scaler, Anime4K
  mode A (small), rather than the official app's anime shaders. The page turns it on only for what
  it takes for anime (an AniList, Kitsu, MyAnimeList or AniDB id on the title, its season or its
  show) and tells the app which titles those are (`upscalingAnime`,
  `patches/web/0107-tvos-upscaling.patch`), so only they get the line-art
  scaler; Anime4K is MIT. The engine then upscales SDR video up to 1080p to the display, 10-bit
  included, on its software player, from tvOS 26. It costs about 15.6 ms a frame for 1080p to
  2160p on an A15; over its frame budget it drops its restore pass, then a source below 1080p
  falls back to the automatic route below (super resolution then Lanczos-3 for an 8-bit SD source,
  Lanczos-3 for the rest) and a 1080p source goes off. HDR, Dolby Vision, a source as large as the display, AirPlay and live channels play as
  before; the engine's `[Upscale]` log line says why, and the statistics' Upscaling line says what
  it did. Turning it on or off during a video, or with its key, reloads the video where it is. The
  setting's help says so in place of the official app's description of its shaders
  (`patches/web/0107-tvos-upscaling.patch`). **Upscale other video**, a setting of the Apple
  TV app's own under it (off by default), does the same for everything that isn't anime; trailers
  are never upscaled (`patches/web/0107-tvos-upscaling.patch`). It takes AetherEngine's
  automatic route: SD (DVDs and the like) gets the Apple TV's super resolution, which cleans up
  compression, then Lanczos-3 to the display, and 720p and other sizes above SD get Lanczos-3 alone,
  which AetherEngine measured far better than super resolution there (AE#1229). An A12 Apple TV,
  which has no super resolution, gets Lanczos-3 alone for SD too, and a stage that keeps running over
  its frame budget drops super resolution and carries on with Lanczos-3. Since AetherEngine 7.82 there
  is no MetalFX stage. **Upscale 1080p video**,
  another of the app's own under that (off by default, `patches/web/0107-tvos-upscaling.patch`),
  takes SDR 1080p (anything above 720p up to 1920x1080, cropped rips included) to a 4K display with
  Lanczos-3, which AetherEngine measured at VMAF 94.0 against 85.5 for the Apple TV's own bilinear
  scaling (`upscalesFullHDVideo`). It moves those videos onto the engine's
  software player, like the stage below 1080p: E-AC-3 Atmos plays as its bed there and there's no
  picture in picture, which is why it's a setting of its own. HDR, Dolby Vision, a display no larger
  than the video, AirPlay, live channels and trailers play as before. With Anime upscaling on too, an
  anime title keeps line art up to 1080p. Switching it during a video reloads the video where it is.
  **Upscale live channels**, the last of the three (off by default, same patch), gives a live channel
  both stages, the automatic route below 1080p and Lanczos-3 at 1080p (1080i included, deinterlaced on
  that player first), whatever the other switches say. The channel then plays on the software player
  with its own DVR for rewinding, no picture in picture and E-AC-3 Atmos as its bed, and an SD
  channel's first seconds pass through while the super resolution model loads (about 4 s cold). A channel the app plays
  on AVPlayer itself, or one with its audio in a stream of its own, keeps its route. It's read as a
  channel loads, so a change takes effect from the next channel tuned to. A catch-up, a programme from
  a channel's archive, goes by this switch too, read as it opens, and not by Upscale other video,
  Upscale 1080p video or Anime upscaling. It loads as a finished file, not live, which had given it
  those. The page marks one in its load message (a guide programme played as an item,
  `patches/web/0102-tvos-player-load-says-more.patch`), and an Xtream archive's address counts
  as one too (`LoadRequest.isCatchUp`).
- A live channel can be rewound and fast forwarded as soon as it plays: the seek bar over its rewind
  window shows once there is a second of it, where it waited for 15 s before. How far back it reaches
  is Settings → Player → Live TV → **Rewind**, kept on this Apple TV only: Off, 15 minutes, 30 minutes
  (the default), 1 hour or 2 hours, from when the channel was tuned to. The history is kept on disk, bounded by
  the free space alone (a quarter of it at most, the engine's rule): the 2 GiB the engine would also cap
  it at is lifted, as an hour of an HD channel passes it (two hours, about 7 GB at 8 Mbit/s), so a channel with a high bitrate or a fuller
  Apple TV keeps less than it asks for, and the seek bar shows what it holds. Off keeps none and shows
  no seek bar, even for a channel whose playlist AVPlayer reads with a window of its own. A change takes
  effect from the next channel tuned to (`AetherPlayer.options`,
  `patches/web/0127-tvos-live-tv-rewind.patch`). Its text is in the app's own catalog.
- In the player's Chapters list, a picture that takes over 5 s, as while the video buffers, is asked for again once the others are in (`patches/web/0191-tvos-chapter-pictures-given-up-on-asked-again.patch`).
- With Autoplay next episode on, once the countdown to the next episode (or the playlist's next
  title) comes up, the page names its address, as it does for a player in its own window from the
  start, and the app fetches its first bytes then (AetherEngine's `prewarm`, about 8 MB, held until
  it opens). Dismissing the countdown drops the fetch. The page still loads the next one itself when
  this one ends; the fetch only spares it the first round trips
  (`patches/web/0035-tvos-warms-the-next-episode.patch`).
- Time format on Automatic (Settings → Interface) follows the Apple TV's 12- or 24-hour clock,
  which the app reads from the region as each page loads and hands the page as `hours24`.
- On a TV, the remote moves focus along a row of posters and the row scrolls only when the next
  poster would leave the screen, rather than the focus staying where the row's first poster starts
  while the row slides under it (`patches/web/0013-tvos-rows-move-focus.patch`). Keys and a
  gamepad elsewhere keep the page's own behaviour.
- Up and Down scroll a popover that holds only text, such as a biography's or an overview's **More**.
  Focus stays on **More** as it opens, outside the popover, so the step scrolled nothing before
  (`patches/web/0163-tvos-text-popover-scrolls-with-up-and-down.patch`).
- The home page's library rows start loading a screen before they come into view
  (`patches/web/0016-tvos-home-rows-start-a-screen-ahead.patch`).
- A library row on Home, and each part of a collection, shows its first 10 titles and a **See all**
  button at the right of its header, which opens the whole list where its name leads: the catalog in
  Discover, or the collection's part. The button has the look of the rows' own actions (Upcoming's
  Calendar, Live TV's All channels), and its text is in the app's own catalog. The row's name is
  skipped by the remote, as upstream has it, and shows no chevron on a TV
  (`patches/web/0116-tvos-home-rows-show-ten-and-see-all.patch`).
- Moving between Home's rows keeps focus at the same place across the screen: Up or Down lands on the
  poster in the next row that lies in line with the one left, rather than on the row's first poster
  or the one that last had focus there. Down from a row skips the next row's **See all**, which is
  reached by Up from that row's posters. Up straight after a Down that passed rows still loading
  stops at them once they have drawn, rather than going back to where it came from, as it did for
  Continue watching, Next up and Upcoming
  (`patches/web/0116-tvos-home-rows-show-ten-and-see-all.patch`).
- Back from a page a link opened, such as a row's See all, goes to the page it was opened from, with
  its scroll and focus as they were, from anywhere on it. On a page opened from the navigation, Back
  goes to the page's header first, where it has one, and then into the navigation, as upstream has it
  (`patches/web/0117-tvos-back-from-a-page-a-link-opened-skips-the-navigation.patch`).
- On such a page, which has no entry of its own in the sidebar, moving into the sidebar lands on the
  entry for the page the link was in, as Home for a Home row's See all, through any further links
  from there. It used to land on the entry nearest where focus was, or the first one from a row's
  first card. A page that has its own entry is entered there as before
  (upstream's own since `410b7f1`: `data-nav-origin` on that entry, which the bridge's Left from a
  row's first card reads too).
- When the focused control goes, as a details page's Play button turning into Trailers, focus moves
  to what is nearest where it was, rather than to nothing until the next key took it to the page's
  top. A dialog or menu that closes gives focus back the same way (upstream's own since `48b55b2`,
  `lib/input/regain.ts`).
- A page opens with focus on its first item, where nothing else has it: Home on the hero's Play
  button, and Discover, Favourites, Live TV and Activity on their grid's or list's first item. A
  page still loading waits for it (15 s at most) while anything on its first screen is still a
  placeholder or a spinner, rather than taking the first picker or pill in its header; a page with
  no start of its own opens on its first thing on screen once nothing there is loading. With the
  navigation across the top, the app opens on it, and a page opened from it keeps the focus on its
  entry there; only a page opened by a link, as a title or a row's See all, moves the focus into
  the page. Who's watching opens on the first profile, Choose a server on the first server, Can't
  reach the server on Try again, and Quick Connect on its first button (New code once a code has
  expired, else Back); those screens, and the remote counting as in use from the app's start, are
  upstream's own (`c8d0906`, `e564eec`)
  (`patches/web/0125-tvos-focus-starts-on-the-first-item-once-the-page-has-loaded.patch`).
- While a channel plays in Live TV's preview, its video shows through a hole the app cuts in the page
  for it, and goes back under the page while something opens over the preview
  (`patches/web/0193-tvos-live-tv-preview-video.patch`). Upstream draws it
  beneath the page through a hole of the page's own, an SVG picture as a mask, which left video covered
  on the TV, as it did trailers (`patches/web/0185-tvos-trailers-behind-the-page.patch`).
- In the player, when the controls come back, focus goes to the button or seek bar that had it when they hid, such
  as Subtitles, rather than to Play. Only the controls' own buttons and the seek bar count: after
  picking something in the Subtitles or Audio menu, or in what it opens, focus comes back to that
  menu's button. Play is the start for each new video, or when what had focus is gone or disabled
  (upstream's own since `31767c3`).
- A live programme played **From the start** (Live TV) goes on to its channel's live edge when its
  catch-up ends, rather than stopping there: the archive plays behind the channel, so where it ends
  is what the channel is showing. An earlier programme, over before it was opened, stops at its end
  as before (upstream's own since `f7a8f39`).
- Pausing a video brings the controls up if they were hidden, with the Play button highlighted (the
  remote's focus is wherever it was already if it was on a control or in a menu), and after 5 seconds
  without a press the pause screen takes their place. Before, the video stood bare for those 5 seconds when the controls
  had gone before the pause. A held Left or Right's scrub, which pauses the video, leaves Play
  unfocused, so the hold goes on scrubbing rather than moving along the controls
  (`patches/web/0122-tvos-controls-show-on-pause-then-give-way-to-the-pause-screen.patch`).
- With **Infuse** as the player (Settings → Playback → Player), the link names the video by its title,
  with the episode for an episode, rather than the file's name:
  `infuse://x-callback-url/play?x-success={returnUrl}&url={encodedUrl}&filename={title}&sub={subtitles}&position={position}`
  (`patches/web/0019-tvos-external-players.patch`). Infuse opens the `aiostreams://` link
  in `x-success` when it's done, and the page saves where it stopped.
- **SenPlayer** and **VidHub** are players to pick there too, with links of the same kind
  (`patches/web/0019-tvos-external-players.patch`):
  `SenPlayer://x-callback-url/play?x-success={returnUrl}&url={encodedUrl}&sub={subtitles}&name={title}&position={position}`
  and
  `open-vidhub://x-callback-url/play?x-success={returnUrl}&url={encodedUrl}&filename={title}&sub={subtitles}&position={position}`.

  **Hardware decoding** always shows, where the page hid it while a stored engine setting said
  ExoPlayer.
- AetherEngine always plays. The app answers the page that it plays with ExoPlayer, which like
  AetherEngine plays on the system's decoders, so the page shows ExoPlayer's statistics, filled in
  from the engine. Their Engine line names AetherEngine and its version, which the app sends with
  the numbers (`patches/web/0007-tvos-says-it-is-the-apple-tv-app.patch`). The **Play with mpv** retry the page offers after a failed load, when a stored
  engine setting isn't Automatic, does nothing.
- The engine's buffer is always sized as Automatic: it buffers 10 minutes ahead (about 6 GB of an
  80 Mbit/s remux), or as much as a quarter of the free space holds if that's less, so a remux
  rides out a slow stretch of the source. This applies only to video AVPlayer plays: the engine's
  software player keeps a fixed 96 MB ahead and 128 MB behind in memory. Live TV keeps the
  engine's own live window.

## The remote

| Siri Remote                         | Does                                              |
| ----------------------------------- | ------------------------------------------------- |
| Clickpad edges / swipe              | Arrow keys (held edges repeat; a swipe up or down moves one row, or two when it's long; across, it moves as many posters as its length; an edge the swipe starts or ends on adds no arrow of its own; Left from a row's or a grid line's first poster opens the navigation) |
| Click                               | Enter; on a text field, the renderer's full-screen keyboard |
| Back / Menu                         | The page's Back; before the page has loaded, leaves the app |
| Play/Pause                          | Play/Pause                                        |
| **Hold Play/Pause (1 s)**           | App menu: the app's diagnostics (move left onto them, then swipe or click up and down to scroll), open them on a phone as a text file, play a test video from a link, switch the source connection, turn the Dolby primer on or off, or reset the app's data |
| Siri: "go to 30 minutes", "skip ahead 2 minutes" | Seeks or skips the video, by as much as was asked for (10 seconds when tvOS gives no length), and plays it from where it lands, whether it played or was paused before. The app no longer pauses the video when tvOS draws over it (Siri, Control Center), only when the app goes to the Home screen or another app |

## Saved data

The renderer keeps the page's storage in the app's Caches folder, which tvOS can empty when it runs
short of space, and with it the page's sign-in. So it keeps a copy in the app's own settings too, and starts from
that when the folder is empty. The copy is 400 KB at most: past that, the longest values are left out of it.

Earlier versions of the app kept a copy of their own. The first launch after one hands it to the page, over what an
older renderer page held if a WebKit build wrote it, so you stay signed in, and then deletes it (`StorageHandover`).
The app menu's report shows how many keys were handed over at this launch.

**Reset the app's data** in the app menu clears the page's storage, and the renderer's copy with it. Close the
app and open it again afterwards: the renderer shows one page a launch.

## External players

Settings → Playback → Player lists Infuse, VLC and Outplayer (the page offers the iOS presets on an
Apple TV, `patches/web/0019-tvos-external-players.patch`, as the renderer's user agent
says Apple TV), or a custom link. Play opens the link with `UIApplication.open`.
Infuse's `x-success` callback, `aiostreams://return/item/…`, comes back to this app, which hands it
to the page; the page saves where you stopped.

## Building

The GitHub Actions workflow builds an unsigned `.ipa` for Apple TV hardware, named for the app's
version (`aiostreams-v1.3.8.ipa`, from `project.yml`'s `MARKETING_VERSION`; a `v*` tag that doesn't
match it fails the build). Every run
attaches it as an artifact, whether from a push to `main`, a pull request or a run started by hand (Actions → Build →
Run workflow, on any branch), and a `v*` tag also publishes a release of its own. Sign it with your own Apple ID using a sideloading tool that
handles Apple TV; with a free Apple ID the signature lasts 7 days, with a paid account a year.

Its first step compiles the bridge's JavaScript (`node scripts/check-bridge.mjs`), so a syntax
error there fails the build rather than the app: the renderer runs that script before the page, and
one error stops all of it, which leaves the page signed out and deaf to Back. Run it locally after
editing `App/Web/RendererBridge.swift`.

### Sideloading source

Tagged releases are listed in the AltStore-format source in `altstore/source.json` (see
Installing). The build workflow adds
every `v*` release to the source (`scripts/update-source.py`: the version from `project.yml`'s
`MARKETING_VERSION`, the build the workflow's run number), so a release is tagged after
`MARKETING_VERSION` is bumped to match.

Each CI build's `CFBundleVersion` is the workflow's run number, for the app and its Top Shelf
extension alike, so every build installs as a newer one than the last; the pack step fails if the two
differ. The engine's prebuilt FFmpeg frameworks come with `MinimumOSVersion` 26.0 in their
Info.plists, though their binaries are built for tvOS 16, and tvOS checks every bundle's as the app
installs, so the pack step gives them the app's minimum (17.4) and fails if any bundle asks for a newer tvOS
than the app. 1.1.0's frameworks still said 26.0, so it didn't install below tvOS 26.

On a Mac with Xcode 27 (AetherEngine supports no older one), [XcodeGen](https://github.com/yonaskolb/XcodeGen),
Node 22+ and [rustup](https://rustup.rs), for tvOS 17.4 or later:

```sh
bash scripts/fetch-web.sh       # clones AIOStreams into .build/ and builds the web app into WebBuild
bash scripts/build-engine.sh    # builds the torrent and usenet engine into Packages/AIOEngine
xcodegen generate               # writes AIOStreamsTV.xcodeproj from project.yml
open AIOStreamsTV.xcodeproj     # Xcode fetches AetherEngine and its FFmpeg build through SwiftPM
```

The engine is pinned to one commit in `Packages/AetherHost/Package.swift`: upstream AetherEngine 7.84.0
plus the app's fork's own commits ([mickey2266/AetherEngine](https://github.com/mickey2266/AetherEngine),
its `main`, each described there):
- the engine's software player, which plays interlaced H.264 among others, labels its 7.1 as
  CoreAudio's WAVE_7_1, so the side and rear surrounds play from their own speakers instead of each
  other's;
- remuxes read 64 MB ahead in 128 MB ranges, a connection running below the video's rate is
  replaced, and the Atmos confirmation runs on the held source connection;
- the silent Atmos stream beside a rendered TrueHD Atmos or DTS:X bed stops while the
  picture-in-picture window shows;
- a forward seek past the read-ahead reads as far as the link delivers in a new request's
  first-byte time, and the bytes a skip lands on are fetched ahead of the skip;
- a finished `.m3u8` that fails to open as a file goes to AVPlayer instead, as the engine sends any
  finished HLS once it sees a playlist: Apple's trailers answer each request for their playlist
  differently, which the engine's reader caught as "byte ranges with other bytes" first. Lossless surround (TrueHD, DTS-HD) reaches AVPlayer as FLAC. Its FFmpeg comes as
dynamic frameworks that Xcode embeds in the app; nothing else in the app may bring an FFmpeg of its
own, or it takes the engine's symbols.

`AIOSTREAMS_DIR=/path/to/AIOStreams bash scripts/fetch-web.sh` builds from a checkout you already have
instead, and `AIOSTREAMS_REF=<branch, tag or commit>` picks what to fetch (by default `7cde9051`, AIOStreams' `main` on 2026-12-23 (2.39.2), with the apps' torrent and usenet engine at v1.2.12, the commit the patches are made against; the build workflow takes the same unless run by hand with another). The script applies the patches in
`patches/web/` for the build and takes them out again after it, so that repo is left as it was;
`AIOSTREAMS_PATCHES=0` builds without them. They are described above: the TV's names,
hidden settings, focus, scrolling and home rows (Posing as the Android TV app). A patch that no longer applies
to AIOStreams stops the build and is named, to be redone against the new code. The app menu shows the
web app's commit and how many patches it was built with. Safari's Develop menu on a Mac can inspect
the page.

## Layout

| Folder         | What it holds                                                          |
| -------------- | ---------------------------------------------------------------------- |
| `App/Web`      | The renderer's view, the bridge, the copy of the page's storage        |
| `App/Bridge`   | JSON helpers                                                           |
| `App/Player`   | AetherEngine, the audio session, the player messages, subtitles, seek-bar thumbnails, Now Playing and remote commands, YouTube trailers |
| `App/Input`    | The keyboard for the app menu's test video link                        |
| `App/Fonts`    | Comic Neue and Dancing Script (SIL Open Font License), for the page's Casual and Cursive subtitle fonts, which tvOS doesn't have |
| `App/Support`  | Identity, folders, the mpv.conf note, the app menu, the app's own answers, the Top Shelf list |
| `TopShelf`     | The Top Shelf extension: Continue Watching and Next Up                 |
| `Shared`       | What the app and the extension both read: the saved list               |
| `Engine`       | AIOStreams' torrent and usenet engine (its `host` crate at v1.2.12, with `Engine/patches/` applied) behind C functions, in Rust |
| `Packages`     | `AetherHost`: AetherEngine at a pinned commit, for the app to link; `AIOEngine`: the engine's build and its Swift side |
| `scripts`      | Building the web app into `WebBuild` and the engine into `Packages/AIOEngine` (both git-ignored); the engine's crates for the Licences list; adding a release to the sideloading source |
| `altstore`     | The AltStore-format sideloading source and its icon |
| `patches/web`  | Changes to the AIOStreams web app, applied only for this app's build |

## Licences

This repository's own code and patches are under the GNU Affero General Public License, version 3
([`LICENSE`](LICENSE)).

AetherEngine is LGPL-3.0 with an app store exception, and its FFmpeg build is LGPL-2.1, linked
dynamically. LibTrueHD, linked for TrueHD Atmos object rendering, is MIT, with truehdd's `truehd`
and `oamd` crates under Apache-2.0 (its `NOTICE` is in the app's Licences list). `App/Player/silent-atmos.mp4` is AetherEngine's, written by its
`Scripts/make-silent-atmos.swift` (from SpatialAudioBridge, Apache-2.0). AIOStreams' engine, linked
statically from `Engine/`, is AGPL-3.0-only, apart from its `yenc` and `gf16` crates (MIT). The
crates.io crates it builds with are each listed in the app's Licences list with their own licence,
from `App/Support/EngineLicences.swift`, which `scripts/engine-licences.py` writes from
`Engine/Cargo.lock` (`cargo metadata`, or `--crates-io` without cargo); run it again after the lock
changes. AIOStreams' renderer, embedded as `Renderer.xcframework`, is AGPL-3.0-only; it and what it's
built with are listed in the app's Licences list from the release's `renderer-licenses.json`. The web
app is AIOStreams', under its licence.
