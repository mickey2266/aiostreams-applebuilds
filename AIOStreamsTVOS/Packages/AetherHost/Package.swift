// swift-tools-version: 6.1

import PackageDescription

/*
 * AetherEngine, for the app to link, pinned to one commit: the engine ships
 * its FFmpeg build with it, and the app is tested against one.
 *
 * A new pin also goes to the iOS packages (Packages/AetherEngineFeatures, Packages/AetherEngineHeights) and to
 * both apps' licence links, which name the commit (AppSupport.swift here, AIOStreams/Sources/Support.swift).
 *
 * The commit is the app's fork's `main` (mickey2266/AetherEngine, 89cda4a4): upstream's main (b6c9c1bb, unreleased)
 * merged into the fork's commits. Since the last pin, an MKV without Cues resumes and seeks by its clusters' timestamps
 * rather than reading the file up to the target (AE#1320), and Fill or a zoom keeps the line-art scaler on an upscaled
 * title. `LoadOptions.upscaleYieldsToAtmos`, off, is new and the app doesn't use it. Before it, the fork's `main`
 * (53112c2d) was upstream's main (d387daa7, unreleased) merged into the fork's commits. In it, a Dolby Vision title that plays on the software player, as one
 * with bitstream passthrough does, keeps its Dolby Vision (#1386), and a passthrough title goes on decoded after
 * tvOS's audio service crashed, where it ended with an error (#1393, AE#1302). Before it, the fork's `main` (bc7eb7f7)
 * was upstream's main (14cde3c5, unreleased) merged into the fork's commits. In it, Remote IO's media clock property is only compiled with the
 * `BitstreamMediaClock` trait, which this package turns on (below), and stereo bitstreams can get the HDMI clock
 * from a short silent Atmos clip instead. With the property set, as the app sets it, stereo skips that clip. A
 * decoded title loaded right over a bitstream title also gets the old sample rate back (#1384, AE#1302). Before it,
 * the fork's `main` (e31114e1) was upstream's main (ffc58046, unreleased) merged into the fork's commits. In it,
 * Play/Pause on the Siri Remote resumes a paused bitstream title
 * (#1385), and a seek out of the buffer on open-GOP MP4 keeps the clock on the picture (#1379). Remote IO's media
 * clock stays opt-in, and the app still asks for it for passthrough. Before it, the fork's `main` (7ba8b911) was
 * upstream's main (6d693374, unreleased) merged into the fork's commits. That leaves Remote IO's undocumented media clock unset unless
 * `LoadOptions.audioBitstreamMediaClock` asks for it, which the app does for passthrough, adds
 * `audioBitstreamDecodesDTSX`, off (#1377, AE#1302), and has segments reused after a stop report their frame times
 * without shifting the clock (#1378, AE#1319). Before it, the fork's `main` (b9f45e43) was upstream's main after
 * 7.85.0 (d2696427, unreleased) merged into the fork's commits. That adds TrueHD passthrough bursts kept
 * back to back, which ends the soundbar's dropouts at the same spots of a film (#1371, AE#1302), DTS-HD over
 * eight channels falling back to stereo DTS-HD when the session refuses eight, eight channels held on a route
 * that falls back to stereo (#1374), raw live MPEG-TS that arrives in bursts joined deep enough not to stall,
 * the audio session let go when the host drops the engine right after stopping, and the fork's capture decode
 * and side reader kept off the cooperative pool (#1359, #1360). Before it, the fork's `main` (c5724a71) was
 * upstream's 7.85.0 prep (e8c8a134, untagged) merged into the fork's commits. That adds software 7.1's side and rear surround kept
 * in order (#1309), an item that dies before its first frame revived at the session's position (AE#1338), a seek
 * after the end leaving .ended (AE#1353), SDR frames on the software route in the colour space of their tags, and
 * line-art upscaling modes and frame capture (AE#1317, AE#1318), which the app doesn't use. Before it, the fork's
 * `main` (90b5ed47) followed a51c061a: upstream's main after 7.84.0
 * (9fd083d2, unreleased) merged into the fork's commits below. It adds live catch-up to the edge after a stall
 * or an outage (AE#1304, on by default for live through the loopback), unidentified audio tracks left out of
 * the list (AE#1301), the scrub's HDR tone mapper freed off the main actor (AE#1307), FFmpegBuild 4.2.2 and
 * the picture area survey (AE#1260, off unless asked). Before it, the fork's `main` (54b82725) was upstream's
 * 7.84.0 (da31ca6a) merged into the fork's commits below. 7.84.0 adds the experimental bitstream passthrough to the receiver
 * (`LoadOptions.audioBitstreamPassthrough`, the page's (Experimental) Bitstream passthrough switch; FFmpegBuild
 * 4.2.0 for its spdif muxer) and gapless audio-only preloading (AE#1288), which the app doesn't use.
 * Before it, the fork's `main` (efe29cc2) was:
 * upstream's main after 7.83.1 (700ee764, unreleased) with the fork's own commits
 * below merged in (their hashes on `aiostreams-7.83.0` in brackets). Since 7.83.1
 * upstream fixes a second seek while the first still loads on the software path,
 * reads the audio route off the main thread (AE#1287), decodes seek-bar stills
 * faster and fixes RealVideo timestamps (FFmpegBuild 4.1.4). 7.83.1 lets Play/Pause
 * resume during the Atmos stream's pause grace (AE#1284) and restarts the reader at
 * the gap after a seek onto cached video (PR #1282). 7.82.0 lets the
 * fill area fit the view, adds EWA Lanczos upscaling and keeps Atmos heights
 * under night mode and dialogue lift; 7.83.0 adds opt-in per-load VOD start and
 * seek options, a declared picture area, projection, recording from behind the
 * live edge, starts and seeks sooner on slow links (an adaptive forward limit
 * among them), finishes SD upscaling with Lanczos-3 instead of MetalFX, and
 * moves to FFmpegBuild 4.1.3. No public symbol the app uses changed.
 * - 034f8cd6 (a9db7db1): the engine's software player (interlaced H.264 and the like)
 *   labelled 7.1 MPEG_7_1_C, which put the side and rear surrounds in each
 *   other's speakers; it now labels it WAVE_7_1 (Dolby's TrueHD 7.1 channel
 *   check on a Samsung HW-Q990F). The AVPlayer route's FLAC bridge was right
 *   as upstream has it.
 * - d68844d9 (c219a4b8): for remuxes, a 64 MB read-ahead window and 128 MB ranges (were
 *   16 MB and 32 MB); a connection the reader waits on for 8 s below the
 *   video's mean rate is replaced (3 in a row, then the check rests 2
 *   minutes); `confirmsAtmosOnHeldSourceConnection`, so the Atmos
 *   confirmation runs on the held connection the app uses by default.
 * - 75a4d668 (7fd1e222): the silent Atmos stream the engine plays beside a rendered
 *   TrueHD Atmos or DTS:X bed stops while the picture-in-picture window
 *   shows, as the bed played nothing in the window beside it.
 * - 0b2de1c8 (12973216): a forward seek past the read-ahead is read through the live
 *   connection up to what the link delivers in a new request's first-byte time
 *   (8 to 32 MB, was a fixed 8 MB), where upstream's adaptive limit doesn't pick a
 *   shorter one; `prefetchLandings(atSeconds:)`, which holds
 *   the bytes a skip lands on ahead of the skip, from the page's skip segments.
 * - 0596e81a (5494e53a): a VOD `.m3u8` / `.m3u` whose loopback open fails, for any
 *   reason but the origin's refusal, takes the AE#154 reroute onto AVPlayer. Apple's trailer CDN
 *   (play-edge.itunes.apple.com) answers its playlist differently each time, so the reader caught it
 *   "answering byte ranges with other bytes" (or FFmpeg read invalid data) before it saw `#EXTM3U`.
 * Back to an upstream version once those are released there.
 *
 * TrueHD Atmos and DTS:X object rendering (`TrueHDObjectAudio`,
 * `DTSXObjectAudio`) are built in, for the page's Object audio switch (off by
 * default, `AetherPlayer.options`); TrueHD brings LibTrueHD with it. Without
 * the switch the app plays TrueHD and DTS-HD as 7.1 PCM, as Infuse does.
 * `DolbyVisionFelCurves` is built in too, for the page's Dolby Vision profile 7
 * FEL switch (off by default, `AetherPlayer.options`): the engine's fold of a
 * FEL enhancement layer into the profile 8.1 curves is on by default with that
 * trait, so the app turns it off unless the switch is on. `BitstreamMediaClock`
 * is built in too: it compiles Remote IO's undocumented clock property, which
 * `audioBitstreamMediaClock` sets for passthrough. Without the trait TrueHD
 * decodes and DTS-HD goes in stereo. It is not a public API, which is fine for
 * a sideloaded app but not for an App Store build. The other optional
 * components (Dolby Vision dual layer, still reshaping) stay off. XcodeGen can't set a package's traits, which is why this package exists.
 */
let package = Package(
    name: "AetherHost",
    platforms: [.tvOS("17.4")],
    products: [
        .library(name: "AetherHost", targets: ["AetherHost"]),
    ],
    dependencies: [
        .package(url: "https://github.com/mickey2266/AetherEngine", revision: "89cda4a4600edb7651880106ff609b643931f63e",
                 traits: ["TrueHDObjectAudio", "DTSXObjectAudio", "DolbyVisionFelCurves", "BitstreamMediaClock"]),
    ],
    targets: [
        .target(
            name: "AetherHost",
            dependencies: [.product(name: "AetherEngine", package: "AetherEngine")]
        ),
    ]
)
