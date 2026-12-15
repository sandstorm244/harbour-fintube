import QtQuick 2.0
import io.thp.pyotherside 1.5
import "logic.js" as Logic

// Non-visual wrapper around the Python module. All calls are async and run off
// the UI thread (PyOtherSide worker), which is what we want for yt-dlp subprocess
// calls that take a few seconds.
Item {
    id: backend

    // True once we've confirmed a working yt-dlp is present.
    property bool ready: false
    property bool pyReady: false         // Python module imported and callable
    property bool fastLaneReady: false   // pyFast (the playback lane) imported and callable
    property bool bgLaneReady: false     // pyBg (the background-chores lane) imported and callable
    property string ytdlpVersion: ""
    // The device's /etc/hw-release (NAME, ID, MER_HA_DEVICE, ...); {} until read.
    property var hwRelease: ({})
    property bool updating: false
    property bool installing: false      // downloading yt-dlp into the app data dir
    property real installPct: -1
    // Fast resolve: run yt-dlp IN-PROCESS (imported zipapp) for the token-free hot path instead
    // of respawning the frozen binary each resolve. Not a setting — automatic wherever the
    // device python can run it (see fastResolvePythonOk); the binary stays the fallback.
    property bool fastResolveInstalled: false// the importable yt-dlp zipapp is present
    property string fastResolveVersion: ""   // installed zipapp version
    property bool fastResolveInstalling: false
    property real fastResolvePct: -1
    property string fastResolveStatusMsg: ""
    property bool fastResolvePythonOk: true  // device python new enough for the zipapp (>=3.10)
    property string fastResolvePythonVersion: ""  // the device python, for the why-not text
    property bool ffmpegReady: false     // ffmpeg present (bundled/system) → HD merged downloads
    property string ffmpegVersion: ""
    property bool ffmpegInstalling: false
    property real ffmpegPct: -1
    property string ffmpegStatusMsg: ""
    property bool ffmpegNeedsConfirm: false   // last install was refused for an unverified (unpinned) build (M12)
    property bool denoInstalling: false  // downloading Deno (the PO provider's runtime) into bin/
    property real denoPct: -1
    property string denoStatusMsg: ""
    property var subscriptions: []
    // YouTube login (cookies imported from the Sailfish Browser; enables premium / age-gated /
    // members content + subscription import). Presence of the import IS the signed-in state.
    property bool youtubeLoggedIn: false
    property int  youtubeCookieCount: 0
    property bool hideShorts: true       // filter Shorts out of results (persisted by Python)
    property bool hideWatched: false     // hide watched videos from the feed + channel lists
    // Account/channel selector (InnerTube): the signed-in logins + channels, and the one in use.
    property var ytAccounts: []           // [{name,handle,thumb,authuser,page_id,datasync_id,selected}]
    property string ytSelectedName: ""    // display name of the active identity ("" = default)
    property bool sponsorBlock: true     // master SponsorBlock switch (fetch + act on segments)
    // Per-category action: {category: "skip"|"manual"|"off"}. A missing category = "off". Read by
    // VideoPage to decide auto-skip vs. show-a-skip-button vs. ignore for each segment.
    property var sbActions: ({"sponsor": "skip", "selfpromo": "skip", "interaction": "skip"})
    property string playerClient: ""     // yt-dlp youtube player_client ("" = auto)
    property string ytdlpChannel: "stable" // yt-dlp update channel: "stable" | "nightly"
    property string defaultQuality: "720" // baseline video height cap ("1080"/"720"/…/"0"=best)
    property bool hwDecode: false        // hardware video decode (droidvdec); experimental
    property bool backgroundAudio: true  // keep audio playing when you leave the video page
    property bool portraitFullscreen: false  // fullscreen without rotating to landscape
    property bool eqEnabled: false       // 10-band equalizer on/off
    property var  eqBands: [0,0,0,0,0,0,0,0,0,0]  // per-band gain (dB), applied by the C++ player
    property real boostGain: 1.0         // volume boost (linear, 1.0 = none) above system max
    property var downloads: []           // completed downloads [{id,title,kind,path}]
    // Running downloads [{id,kind,title,pct}], app-wide: the video page, the Downloads page, the
    // cover and the finish alerts all read this one list (Logic.dlStart/dlProgress/dlDone).
    property var activeDownloads: []
    property var playlists: []           // library: [{id,title,kind,yt_id,count,thumbnail}]
    // Watch history: {videoId: {p,d,f,w,t}} — drives the thumbnail progress bar + WATCHED tag.
    // Loaded once at startup, reassigned (whole map) after each save so delegate bindings refresh.
    property var watchMap: ({})

    // PO-token provider (bgutil) — opt-in, user-installed Deno sidecar (see SettingsPage).
    property bool potInstalled: false
    property bool potEnabled: false      // installed AND switched on → used by yt-dlp
    property bool potDeno: false         // a Deno runtime is present (required to install/run)
    property bool potRunning: false      // the token server is currently listening
    property bool potInstalling: false   // clone + deno install in progress
    property string potStatusMsg: ""     // latest setup progress / result line
    property string potTag: ""           // pinned provider version
    property bool potResponding: false   // server actually ANSWERS HTTP → "working" (vs just port-open)
    property string potServerVersion: "" // version the running provider reports (from its /ping)
    property string potLastError: ""     // why the provider last failed to start / respond (diagnostics)
    property string potDenoPath: ""      // where Deno was found ("" = not found)
    property bool potDenoManaged: false  // the found Deno is the app-managed copy (we update it)
    property bool arm32: false           // 32-bit ARM userland: no Deno/PO-token provider, stable yt-dlp only

    // Download folder — where completed downloads are written. downloadDir is the configured value
    // ("" = the app's own folder); downloadDirEffective is the absolute path actually in use.
    property string downloadDir: ""
    property string downloadDirEffective: ""

    signal resolved(string forId, var info)
    signal resolveError(string forId, string message)
    signal updateFinished(bool ok, string message)
    signal downloadFinished(string videoId, string kind, bool ok, string message, string title)
    // A download was asked for: started, or already running (then nothing new starts).
    signal downloadStarted(string videoId, string kind, string title, bool already)

    // One page of search results → the caller's callback (page-scoped, and drives the
    // scroll-to-load-more paging in SearchPage, mirroring channelVideos). `start` is the
    // 1-based first index. Callback gets the raw result {ok, items, has_more, ...}.
    function searchPage(query, kind, start, filters, callback) {
        if (!query) { callback({}); return }
        py.call("youfish.search", [query, 15, kind || "video", start || 1, filters || {}], function(res) {
            callback(res || {})
        })
    }

    // Recommendations for a video (InnerTube watch-next, else its autoplay Mix) — see RelatedPage.
    function relatedVideos(videoId, callback) {
        if (!videoId) { callback({}); return }
        py.call("youfish.related", [videoId, 20], function(res) {
            callback(res || {})
        })
    }

    // Search autocomplete → caller's callback (page-scoped; called on every keystroke).
    function suggest(query, callback) {
        // Fast lane: a keystroke's suggestions are stale the moment they queue behind anything.
        var lane = backend.fastLaneReady ? pyFast : py
        lane.call("youfish.search_suggestions", [query], function(res) {
            callback(res && res.suggestions ? res.suggestions : [])
        })
    }

    // Classify an incoming youtube.com/youtu.be link → {kind, id, url} for the URL handler.
    function parseUrl(url, callback) {
        var lane = backend.fastLaneReady ? pyFast : py   // pure parsing feeding a video open — don't queue it
        lane.call("youfish.parse_youtube_url", [url], function(res) { callback(res || {}) })
    }

    function resolve(videoId) {
        // Ride the fast lane: the main worker's queue can be held for minutes by feed
        // housekeeping (the duration/Shorts backfill spawns 2 yt-dlp listings per unclassified
        // channel) or a comments walk — field log 2026-09-07 showed a tap-to-play queued ~3.5
        // minutes for ~6 s of actual resolve work. Starting playback never waits in that line.
        var lane = backend.fastLaneReady ? pyFast : py
        lane.call("youfish.resolve", [videoId], function(res) {
            // Tag the broadcast with the id it's FOR, so a VideoPage only consumes the result that
            // matches its own video — a slow/abandoned resolve for another video (or an info-only
            // page still mid-fetch) must never grab the shared pipeline or poison the reattach cache. (M8)
            if (res && res.ok) backend.resolved(videoId, res.info)
            else backend.resolveError(videoId, res ? res.error : qsTr("resolve failed"))
        })
    }

    // Speculative resolve: warm the resolve-result cache on a background Python thread so a later
    // resolve(videoId) returns instantly (or joins the in-flight prefetch). Fire-and-forget — never
    // blocks, safe to spam (Python dedupes + caps concurrency). resolve() itself is unchanged.
    function prefetchResolve(videoId) {
        if (!videoId) return
        // Python-side it returns instantly (work moves to a python thread), but the CALL still
        // queues — behind a dammed main worker the warm-up would fire minutes late. Fast lane.
        var lane = backend.fastLaneReady ? pyFast : py
        lane.call("youfish.prefetch_resolve", [videoId], function() {})
    }

    // Tell the engine a video's playback is being torn down (or a track swapped) so it can kill the
    // backing yt-dlp download(s) and delete the temp file(s). keepItags stay alive (the still-playing
    // tracks after a quality/audio switch, or the audio itag when backgrounding).
    function releasePlayback(videoId, keepItags) {
        if (!videoId) return
        py.call("youfish.release_playback", [videoId, keepItags || []], function() {})
    }

    // Lightweight metadata for the info-only view (no playback) — title, channel, description,
    // chapters, stats. Result {ok, info|error} straight to the caller's callback. Works even when
    // the video isn't playable here (geo-blocked / bot-walled), unlike resolve().
    function videoInfo(videoId, callback) {
        py.call("youfish.video_info", [videoId], function(res) { callback(res || {}) })
    }

    // Re-run the yt-dlp presence/version check (called on launch and on demand).
    function recheck() {
        py.call("youfish.ytdlp_version", [], function(v) {
            backend.ytdlpVersion = v || ""
            backend.ready = (v && v.length > 0)
        })
    }

    // --- Settings (persisted by Python) ---
    property real playbackRate: 1.0      // remembered playback speed, carried to each new video
    property int historyLimit: 500       // max watch-history entries kept (Settings → Content)
    property string captionLang: ""      // preferred caption language, carried to each new video ("" = off)
    property string audioLang: ""        // preferred audio (dub) language, carried to each new video ("" = original)
    function loadSettings() {
        py.call("youfish.get_settings", [], function(s) {
            if (!s) return
            backend.hideShorts = !!s.hide_shorts
            backend.hideWatched = !!s.hide_watched
            backend.portraitFullscreen = !!s.portrait_fullscreen
            backend.sponsorBlock = !!s.sponsorblock
            if (s.sponsorblock_actions && typeof s.sponsorblock_actions === "object")
                backend.sbActions = s.sponsorblock_actions
            backend.playbackRate = s.playback_rate || 1.0
            backend.playerClient = s.player_client || ""
            backend.ytdlpChannel = s.ytdlp_channel || "stable"
            backend.defaultQuality = s.default_quality || "720"
            backend.hwDecode = !!s.hw_decode
            backend.backgroundAudio = (s.background_audio === undefined) ? true : !!s.background_audio
            backend.eqEnabled = !!s.eq_enabled
            if (s.eq_bands && s.eq_bands.length === 10)
                backend.eqBands = s.eq_bands
            backend.boostGain = s.boost_gain || 1.0
            backend.historyLimit = s.history_limit || 500
            backend.captionLang = s.caption_lang || ""
            backend.audioLang = s.audio_lang || ""
        })
    }

    // --- Audio effects (equalizer + volume boost), applied by the C++ VideoPlayer ---
    function setEqEnabled(on) {
        py.call("youfish.set_setting", ["eq_enabled", !!on], function(s) {
            if (s) backend.eqEnabled = !!s.eq_enabled
        })
    }
    function setEqBands(bands) {
        py.call("youfish.set_setting", ["eq_bands", bands], function(s) {
            if (s && s.eq_bands && s.eq_bands.length === 10)
                backend.eqBands = s.eq_bands
        })
    }
    function setBoostGain(gain) {
        py.call("youfish.set_setting", ["boost_gain", gain], function(s) {
            if (s) backend.boostGain = s.boost_gain || 1.0
        })
    }

    // Baseline video-quality cap (applied by resolve() as a ceiling that degrades down).
    function setDefaultQuality(q) {
        py.call("youfish.set_setting", ["default_quality", q], function(s) {
            if (s) backend.defaultQuality = s.default_quality || "720"
        })
    }

    // Hardware video decode (droidvdec→droideglsink). Experimental; takes effect on the next
    // video, and resolve() switches the format ladder to VP9-first while it's on.
    function setHwDecode(on) {
        py.call("youfish.set_setting", ["hw_decode", !!on], function(s) {
            if (s) backend.hwDecode = !!s.hw_decode
        })
    }

    function setBackgroundAudio(on) {
        py.call("youfish.set_setting", ["background_audio", !!on], function(s) {
            if (s) backend.backgroundAudio = !!s.background_audio
        })
    }

    function setHideShorts(on) {
        py.call("youfish.set_setting", ["hide_shorts", !!on], function(s) {
            if (s) backend.hideShorts = !!s.hide_shorts
        })
    }

    function setHistoryLimit(n) {
        py.call("youfish.set_setting", ["history_limit", n], function(s) {
            if (s) backend.historyLimit = s.history_limit || 500
        })
    }

    function setHideWatched(on) {
        py.call("youfish.set_setting", ["hide_watched", !!on], function(s) {
            if (s) backend.hideWatched = !!s.hide_watched
        })
    }

    function setPortraitFullscreen(on) {
        py.call("youfish.set_setting", ["portrait_fullscreen", !!on], function(s) {
            if (s) backend.portraitFullscreen = !!s.portrait_fullscreen
        })
    }

    // Persist the speed chosen in the player so the next video keeps it.
    function setPlaybackRate(r) {
        py.call("youfish.set_setting", ["playback_rate", r], function(s) {
            if (s) backend.playbackRate = s.playback_rate || 1.0
        })
    }

    function setSponsorBlock(on) {
        py.call("youfish.set_setting", ["sponsorblock", !!on], function(s) {
            if (s) backend.sponsorBlock = !!s.sponsorblock
        })
    }

    // Set one category's action ("skip"|"manual"|"off") and persist the whole map. Writing the full
    // dict (set_setting replaces a key wholesale) keeps it in one atomic write.
    function setSponsorAction(category, action) {
        if (!category) return
        var m = {}
        var cur = backend.sbActions || {}
        for (var k in cur) m[k] = cur[k]     // shallow copy so the property change is observed
        if (action === "skip" || action === "manual") m[category] = action
        else delete m[category]              // "off" = simply absent
        backend.sbActions = m                // optimistic; mirrored back below
        py.call("youfish.set_setting", ["sponsorblock_actions", m], function(s) {
            if (s && s.sponsorblock_actions && typeof s.sponsorblock_actions === "object")
                backend.sbActions = s.sponsorblock_actions
        })
    }

    // Generic string setting (player_client). Mirrors the saved value back onto the property.
    function setSetting(key, value) {
        py.call("youfish.set_setting", [key, value], function(s) {
            if (!s) return
            backend.playerClient = s.player_client || ""
            backend.ytdlpChannel = s.ytdlp_channel || "stable"
        })
    }

    // --- Resume points + SponsorBlock (per-video, from Python) ---
    function resumePosition(videoId, callback) {
        // Fast lane: this is the FIRST hop of tap-to-play (VideoPage fetches the saved position,
        // then resolves in the callback) — on the main worker it would still queue the whole
        // start behind feed chores. It's a local watch-state read, so it can't dam the lane.
        var lane = backend.fastLaneReady ? pyFast : py
        lane.call("youfish.get_position", [videoId], function(sec) { callback(sec || 0) })
    }
    function savePosition(videoId, seconds) {
        py.call("youfish.set_position", [videoId, seconds], function() {})
    }
    // Record playback progress: updates the resume point AND the watch history (progress bar +
    // WATCHED tag + History list), then refreshes watchMap so visible thumbnails update on return.
    function saveWatch(videoId, position, duration, title, channel) {
        if (!videoId) return
        py.call("youfish.record_watch",
                [videoId, position || 0, duration || 0, title || "", channel || ""],
                function() { backend.loadWatchState() })
    }
    // Mark a video watched / unwatched from a long-press menu (no playback). Writes the same
    // store, then refreshes watchMap so the thumbnail's WATCHED tag + hide-watched update at once.
    function setWatched(videoId, watched, title, channel) {
        if (!videoId) return
        py.call("youfish.set_watched",
                [videoId, !!watched, title || "", channel || ""],
                function() { backend.loadWatchState() })
    }
    function loadWatchState() {
        py.call("youfish.watch_state", [], function(m) { backend.watchMap = m || ({}) })
    }
    // Recently-watched videos (newest first) for the History page.
    function watchHistory(start, callback) {
        py.call("youfish.watch_history", [start || 1, 40], function(list) { callback(list || []) })
    }
    function clearWatchHistory(callback) {
        py.call("youfish.clear_watch_history", [], function(res) {
            backend.loadWatchState()
            if (callback) callback(res || {})
        })
    }
    function sponsorSegments(videoId, callback) {
        // Fast lane: a short HTTP call whose answer decides the first skip — on py it could land
        // after the segment it was meant to skip.
        var lane = backend.fastLaneReady ? pyFast : py
        lane.call("youfish.sponsor_segments", [videoId], function(res) {
            callback(res && res.ok ? (res.segments || []) : [])
        })
    }

    // Fetch + parse one caption track (json3 URL from resolve()'s tracks/translations) into
    // [{start,dur,text}] seconds. The player caches per (video,lang), so this runs once per pick.
    function captionCues(url, callback) {
        var lane = backend.fastLaneReady ? pyFast : py   // the user just picked a track: show it now
        lane.call("youfish.caption_cues", [url], function(res) {
            callback(res && res.ok ? (res.cues || []) : [])
        })
    }

    // Remember the caption language across videos ("" = off). The player auto-selects a matching
    // track on the next video if one exists — most people pick one language and stick with it.
    function setCaptionLang(lang) {
        py.call("youfish.set_setting", ["caption_lang", lang || ""], function(s) {
            if (s) backend.captionLang = s.caption_lang || ""
        })
    }

    // Remember the audio (dub) language across videos ("" = the video's original source audio).
    // resolve() starts a matching dub on the next video when one exists; the player's Audio picker
    // also swaps live. Most people who want a dub want it everywhere.
    // The Audio picker chose track `a`; the engine decides what to remember (a dub's language, or
    // "" for a video's original track).
    function setAudioTrack(a) {
        py.call("youfish.set_audio_track", [a.lang || "", !!a.is_original], function(s) {
            if (s) backend.audioLang = s.audio_lang || ""
        })
    }

    // Home feed: subscribed channels' recent uploads merged newest-first (from Python, per-channel
    // yt-dlp /videos + RSS fallback). `force` refreshes DUE channels (adaptive per-channel TTL);
    // `refreshAll` (pull-to-refresh) re-fetches every channel. Served stale-while-revalidate.
    function subscriptionFeed(force, refreshAll, callback) {
        // Background lane: a refresh walks every due channel, and must never hold up a channel
        // open / settings / search queued on the main worker meanwhile.
        var lane = backend.bgLaneReady ? pyBg : py
        lane.call("youfish.subscription_feed", [100, !!force, !!refreshAll], function(res) {
            callback(res || {})
        })
    }

    // { durations: {video_id: seconds}, shorts: [video_id] } for the feed (from yt-dlp; RSS lacks
    // both). Called after the feed shows so length badges fill in — and Shorts drop out — without
    // slowing the initial load.
    function feedDurations(force, callback) {
        var lane = backend.bgLaneReady ? pyBg : py   // same lane as the feed → runs after its refresh
        lane.call("youfish.feed_durations", [30, !!force], function(res) {
            callback((res && res.durations) ? res.durations : {},
                     (res && res.shorts) ? res.shorts : [])
        })
    }

    // --- Subscriptions (persisted by Python) + channel browsing ---
    function loadSubscriptions() {
        py.call("youfish.list_subscriptions", [], function(list) {
            backend.subscriptions = list || []
        })
    }

    function isSubscribed(channelId) {
        if (!channelId) return false
        for (var i = 0; i < backend.subscriptions.length; i++)
            if (backend.subscriptions[i].id === channelId) return true
        return false
    }

    function toggleSubscription(channelId, name, url, thumbnail) {
        py.call("youfish.toggle_subscription",
                [channelId, name || "", url || "", thumbnail || ""], function(res) {
            if (res && res.subscriptions)
                backend.subscriptions = res.subscriptions
        })
    }

    // --- YouTube login (browser cookies) + live subscription import ---
    function loadLoginStatus() {
        py.call("youfish.youtube_login_status", [], function(s) {
            backend.youtubeLoggedIn = !!(s && s.logged_in)
            backend.youtubeCookieCount = (s && s.count) || 0
            if (backend.youtubeLoggedIn) backend.loadSelectedAccount()
            else { backend.ytAccounts = []; backend.ytSelectedName = "" }
        })
    }
    // Import the signed-in session from the Sailfish Browser's cookie jar. res = {ok, count, error?}.
    function importBrowserLogin(callback) {
        py.call("youfish.youtube_import_login", [], function(res) {
            backend.ytAccounts = []           // fresh session → re-enumerate on demand
            backend.ytSelectedName = ""       // and back to the default identity
            backend.loadLoginStatus()
            if (callback) callback(res || {})
        })
    }
    function youtubeLogout(callback) {
        py.call("youfish.youtube_logout", [], function(res) {
            backend.youtubeLoggedIn = false
            backend.youtubeCookieCount = 0
            backend.ytAccounts = []
            backend.ytSelectedName = ""
            if (callback) callback(res || {})
        })
    }
    // Import BOTH subscriptions and playlists from the signed-in account (needs an imported login).
    // Refreshes whichever stores gained entries; res = {ok, subs_added, playlists_added, summary,
    // error?} → caller callback.
    function importYoutubeAccount(callback) {
        py.call("youfish.import_youtube_account", [], function(res) {
            if (res && res.subs_added > 0) backend.loadSubscriptions()
            if (res && res.playlists_added > 0) backend.loadPlaylists()
            if (callback) callback(res || {})
        })
    }

    // --- Account / channel selector (multiple Google logins + brand accounts, via InnerTube) ---
    function ytmListAccounts(callback) {
        py.call("youfish.youtube_list_accounts", [], function(res) {
            backend.ytAccounts = (res && res.ok && res.accounts) ? res.accounts : []
            if (callback) callback(res || {})
        })
    }
    function ytmSelectAccount(a, callback) {
        if (!a) { if (callback) callback({}); return }
        py.call("youfish.youtube_select_account",
                [a.authuser || "0", a.page_id || "", a.datasync_id || "", a.name || ""],
                function(res) {
            if (res && res.ok) backend.ytSelectedName = res.name || ""
            if (callback) callback(res || {})
        })
    }
    function loadSelectedAccount(callback) {
        py.call("youfish.youtube_selected_account", [], function(res) {
            if (res) backend.ytSelectedName = res.name || ""
            if (callback) callback(res || {})
        })
    }

    // Import channel subscriptions from a NewPipe / PipePipe backup (.zip or raw newpipe.db).
    // Refreshes the list on success; result {ok, added, skipped, total, error?} → caller callback.
    function importNewpipe(path, callback) {
        py.call("youfish.import_newpipe", [path || ""], function(res) {
            if (res && res.added > 0) backend.loadSubscriptions()
            if (res && (res.playlists > 0 || res.remote > 0)) backend.loadPlaylists()
            if (res && res.history > 0) backend.loadWatchState()
            if (callback) callback(res || {})
        })
    }

    // Fast first paint for the channel view: the latest ~15 uploads from the channel's RSS feed
    // (spawn-free). Returns ok:false for a handle/user ref so ChannelPage falls back to
    // channelVideos, which fills the header, durations and the rest in the background.
    function channelFeedRss(channel, callback) {
        py.call("youfish.channel_feed_rss", [channel], function(res) {
            callback(res || {})
        })
    }

    // A page of a channel's uploads → the caller's callback (page-scoped, and drives the
    // scroll-to-load-more paging in ChannelPage). `start` is the 1-based first index.
    function channelVideos(channel, start, callback) {
        py.call("youfish.channel_videos", [channel, start || 1, 30], function(res) {
            callback(res || {})
        })
    }

    // Async avatar lookup; result goes straight to the caller's callback so it lands on
    // the page that asked (no cross-page signal confusion).
    function fetchChannelAvatar(channel, callback) {
        py.call("youfish.channel_avatar", [channel], function(res) {
            callback(res && res.ok ? res : {})
        })
    }

    // Comments (walks YouTube continuations — a few seconds even after the 2026-09 lean profile
    // + in-process walk cut it from ~7-10s). ONE call fetches the top comments WITH their replies
    // (the old parents-then-reply-top-up walked YouTube TWICE). Prefetched during playback and
    // cached by id; a page load that arrives while the prefetch is still in flight JOINS it
    // rather than firing a duplicate walk (the race is still the norm, not the edge).
    property var _commentsCache: ({})     // videoId -> result (completed)
    property var _commentsPending: ({})   // videoId -> [callbacks] awaiting an in-flight fetch

    // Shared fetch: prefetch (callback null → just warms) and the page both funnel through here, so
    // there is never more than ONE walk per video in flight. Cheap cache bound for long sessions.
    function _commentsFetch(videoId, callback) {
        if (!videoId) { if (callback) callback({}); return }
        if (_commentsCache[videoId]) { if (callback) callback(_commentsCache[videoId]); return }
        if (_commentsPending[videoId]) {                       // already fetching → attach + wait
            if (callback) _commentsPending[videoId].push(callback)
            return
        }
        _commentsPending[videoId] = callback ? [callback] : []
        // 50 top-level comments per video. This is a NETWORK cap: yt-dlp's max_parents stops the
        // continuation walk once it has this many (it does not fetch the rest), so it also bounds the
        // walk's latency. The UI still reveals them a few at a time (VideoPage reveal window).
        var lane = backend.bgLaneReady ? pyBg : py   // a multi-second walk: keep it off the main lane
        lane.call("youfish.comments", [videoId, 50, true], function(res) {
            var cbs = _commentsPending[videoId] || []
            delete _commentsPending[videoId]
            if (res && res.ok) {
                if (Object.keys(_commentsCache).length > 12) _commentsCache = ({})
                _commentsCache[videoId] = res
            }
            for (var i = 0; i < cbs.length; i++) cbs[i](res || {})
        })
    }
    // Fire-and-forget prefetch while a video plays (no callback → just warms the cache).
    function prefetchComments(videoId) { _commentsFetch(videoId, null) }
    // Comments for the page: instant on a cache hit, joins an in-flight prefetch, else fetches once.
    function fetchComments(videoId, callback) { _commentsFetch(videoId, callback) }

    // --- Downloads (background, progress via pyotherside events) ---
    function download(videoId, title, kind) {
        // Guard + log: a silent no-op download (e.g. a context-menu item passing an empty id) is
        // otherwise invisible — this makes it obvious in the log, for us and for user bug reports.
        if (!videoId) {
            console.log("FinTube: download() IGNORED — empty videoId (kind=" + kind + ", title=" + (title || "") + ")")
            return
        }
        var list = Logic.dlStart(backend.activeDownloads, videoId, kind, title)
        if (list === backend.activeDownloads) {
            // Already running: a second yt-dlp would write the same file at the same time.
            console.log("FinTube: download already running id=" + videoId + " kind=" + kind)
            backend.downloadStarted(videoId, kind, title || "", true)
            return
        }
        console.log("FinTube: download start id=" + videoId + " kind=" + kind)
        backend.activeDownloads = list
        backend.downloadStarted(videoId, kind, title || "", false)
        py.call("youfish.download", [videoId, title || "", kind], function() {})
    }
    function loadDownloads() {
        py.call("youfish.list_downloads", [], function(list) { backend.downloads = list || [] })
    }
    // Fill in an older download's thumbnail, channel, chapters and description ({ok, entry}).
    // A network fetch that can fall back to yt-dlp, so it goes on the background lane.
    function downloadMeta(videoId, kind, callback) {
        var lane = backend.bgLaneReady ? pyBg : py
        lane.call("youfish.download_meta", [videoId, kind], function(res) { callback(res || {}) })
    }
    function deleteDownload(videoId, kind) {
        py.call("youfish.delete_download", [videoId, kind], function(res) {
            if (res && res.downloads) backend.downloads = res.downloads
        })
    }
    // Where downloads are written: load the current folder, or set/reset it (folder picker in
    // Settings). setDownloadDir validates writability in Python and reports {ok, error?}.
    function loadDownloadLocation() {
        py.call("youfish.download_location", [], function(r) {
            if (!r) return
            backend.downloadDir = r.configured || ""
            backend.downloadDirEffective = r.effective || ""
        })
    }
    function setDownloadDir(path, callback) {
        py.call("youfish.set_download_dir", [path || ""], function(r) {
            if (r) {
                backend.downloadDir = r.configured || ""
                backend.downloadDirEffective = r.effective || ""
            }
            if (callback) callback(r || {})
        })
    }

    // --- Playlists (local library + saved YouTube playlists) ---
    function loadPlaylists() {
        py.call("youfish.list_playlists", [], function(list) { backend.playlists = list || [] })
    }
    function getPlaylist(plId, callback) {
        py.call("youfish.get_playlist", [plId], function(res) {
            callback(res && res.ok ? res.playlist : null)
        })
    }
    function createPlaylist(title, callback) {
        py.call("youfish.create_playlist", [title || ""], function(res) {
            if (res && res.playlists) backend.playlists = res.playlists
            if (callback) callback(res || {})
        })
    }
    function renamePlaylist(plId, title) {
        py.call("youfish.rename_playlist", [plId, title || ""], function(res) {
            if (res && res.playlists) backend.playlists = res.playlists
        })
    }
    function deletePlaylist(plId) {
        py.call("youfish.delete_playlist", [plId], function(res) {
            if (res && res.playlists) backend.playlists = res.playlists
        })
    }
    // video = {id, title, uploader, duration, thumbnail}
    function addToPlaylist(plId, video) {
        py.call("youfish.add_to_playlist",
                [plId, video.id, video.title || "", video.uploader || "",
                 video.duration || 0, video.thumbnail || ""],
                function() { backend.loadPlaylists() })
    }
    function removeFromPlaylist(plId, videoId, callback) {
        py.call("youfish.remove_from_playlist", [plId, videoId], function(res) {
            backend.loadPlaylists()
            if (callback) callback(res && res.ok ? res.playlist : null)
        })
    }
    // Fetch a YouTube playlist without saving (view on the fly).
    function youtubePlaylist(ref, callback) {
        py.call("youfish.youtube_playlist", [ref, 200], function(res) { callback(res || {}) })
    }
    // Save a YouTube playlist into the library (deduped by list id).
    function saveYoutubePlaylist(ref, callback) {
        py.call("youfish.save_youtube_playlist", [ref], function(res) {
            if (res && res.playlists) backend.playlists = res.playlists
            if (callback) callback(res || {})
        })
    }
    function refreshPlaylist(plId, callback) {
        py.call("youfish.refresh_playlist", [plId], function(res) {
            backend.loadPlaylists()
            if (callback) callback(res && res.ok ? res.playlist : null)
        })
    }
    // A channel's playlists (its Playlists tab; falls back to Releases for music channels).
    function channelPlaylists(channel, callback) {
        py.call("youfish.channel_playlists", [channel], function(res) { callback(res || {}) })
    }

    // Download yt-dlp into the app data dir (the sandbox-reachable location). Progress +
    // completion arrive as pyotherside events (see onReceived), reusing updateFinished.
    // The fast-resolve zipapp rides along on a capable device — it's a standard companion,
    // not an option — so a fresh install comes up with the in-process path ready.
    function installYtdlp() {
        if (backend.installing) return
        backend.installing = true
        backend.installPct = 0
        py.call("youfish.install_ytdlp", [], function() {})
        if (backend.fastResolvePythonOk && !backend.fastResolveInstalled)
            installFastResolve()
    }

    // Self-update yt-dlp via its own `-U`. Can take a while (downloads the binary).
    function updateYtdlp() {
        if (backend.updating) return
        backend.updating = true
        py.call("youfish.ytdlp_update", [], function(res) {
            backend.updating = false
            if (res && res.version) {
                backend.ytdlpVersion = res.version
                backend.ready = res.version.length > 0
            }
            backend.updateFinished(!!(res && res.ok),
                res ? (res.output || res.error || "") : qsTr("update failed"))
        })
    }

    // ffmpeg — optional, enables HD merged downloads. Managed like yt-dlp (bundled binary).
    function recheckFfmpeg() {
        py.call("youfish.ffmpeg_version", [], function(v) {
            backend.ffmpegVersion = v || ""
            backend.ffmpegReady = (v && v.length > 0)
        })
    }
    function installFfmpeg(allowUnpinned) {
        if (backend.ffmpegInstalling) return
        backend.ffmpegInstalling = true
        backend.ffmpegPct = 0
        backend.ffmpegStatusMsg = ""
        backend.ffmpegNeedsConfirm = false
        py.call("youfish.install_ffmpeg", [allowUnpinned === true], function() {})
    }
    // Download Deno (the PO provider's runtime) into our own bin/ — so the provider needs no
    // manual runtime install. ~40 MB one-time fetch; progress/result arrive as pyotherside events.
    function installDeno() {
        if (backend.denoInstalling) return
        backend.denoInstalling = true
        backend.denoPct = 0
        backend.denoStatusMsg = ""
        py.call("youfish.install_deno", [], function() {})
    }

    // --- Fast resolve: in-process yt-dlp. Status + install (no on/off — it's automatic) ---
    function loadFastResolveStatus() {
        py.call("youfish.fast_resolve_status", [], function(s) {
            if (!s) return
            backend.fastResolveInstalled = !!s.installed
            backend.fastResolveVersion = s.version || ""
            backend.fastResolvePythonOk = (s.python_ok === undefined) ? true : !!s.python_ok
            backend.fastResolvePythonVersion = s.python_version || ""
        })
    }
    // Fetch the small importable yt-dlp zipapp into our bin/. Progress/result arrive as
    // pyotherside events (see onReceived), mirroring installYtdlp.
    function installFastResolve() {
        if (backend.fastResolveInstalling) return
        backend.fastResolveInstalling = true
        backend.fastResolvePct = 0
        backend.fastResolveStatusMsg = qsTr("Downloading the importable yt-dlp…")
        py.call("youfish.install_ytdlp_zipapp", [], function() {})
    }

    // --- PO-token provider (bgutil): opt-in setup + on/off, all driven from Python ---
    function loadPotStatus() {
        py.call("youfish.pot_status", [], function(s) {
            if (!s) return
            backend.potInstalled = !!s.installed
            backend.potEnabled = !!s.enabled
            backend.potDeno = !!s.deno
            backend.potDenoPath = s.deno_path || ""
            backend.potDenoManaged = !!s.deno_managed
            backend.arm32 = !!s.arm32
            backend.potRunning = !!s.running
            backend.potResponding = !!s.responding
            backend.potServerVersion = s.server_version || ""
            backend.potLastError = s.last_error || ""
            backend.potTag = s.tag || ""
        })
    }
    function startPotProvider() {
        // Nudge the PO-token sidecar up if it isn't already listening. prewarm() is idempotent
        // (a no-op when the server is up) and starts it on a persistent background thread.
        py.call("youfish.prewarm", [], function() {})
    }
    // Full copy-pasteable health report for the provider + its deps → caller callback. The report
    // action actively (re)starts the server, so refresh the status props afterward — otherwise the
    // top status line stays stale ("server not started") while the report already says "working".
    function potDiagnostics(callback) {
        py.call("youfish.pot_diagnostics", [], function(res) {
            backend.loadPotStatus()
            if (callback) callback(res || {})
        })
    }
    function installPotProvider() {
        if (backend.potInstalling) return
        backend.potInstalling = true
        backend.potStatusMsg = qsTr("Starting…")
        py.call("youfish.install_pot_provider", [], function() {})
    }
    // Resolve the latest provider release from GitHub + (re)install it. User-initiated, so the
    // sidecar only moves in step with the yt-dlp plugin on an explicit tap — never silently.
    function updatePotProvider() {
        if (backend.potInstalling) return
        backend.potInstalling = true
        backend.potStatusMsg = qsTr("Checking for the latest provider…")
        py.call("youfish.update_pot_provider", [], function() {})
    }
    function setPotEnabled(on) {
        py.call("youfish.set_pot_enabled", [!!on], function(s) {
            if (!s) return
            backend.potInstalled = !!s.installed
            backend.potEnabled = !!s.enabled
            backend.potRunning = !!s.running
            backend.potResponding = !!s.responding
            backend.potLastError = s.last_error || ""
        })
    }
    // Best-effort clean shutdown of the sidecar on app exit (a kernel PDEATHSIG backstops it).
    function stopPotServer() {
        py.call("youfish.stop_pot_server", [], function() {})
    }

    Python {
        id: py
        Component.onCompleted: {
            addImportPath(Qt.resolvedUrl("../python").toString().replace("file://", ""))
            importModule("youfish", function() {
                backend.pyReady = true
                // First: prewarm only spawns threads (visitor id, yt-dlp import, PO sidecar) and
                // returns, so it shouldn't wait behind the version checks' process spawns.
                py.call("youfish.prewarm", [], function() {})
                backend.recheck()
                backend.recheckFfmpeg()
                backend.loadSubscriptions()
                backend.loadLoginStatus()
                backend.loadSettings()
                backend.loadDownloads()
                backend.loadDownloadLocation()
                backend.loadPlaylists()
                backend.loadWatchState()
                backend.loadPotStatus()
                backend.loadFastResolveStatus()
                py.call("youfish.hw_release", [], function(r) { backend.hwRelease = r || {} })
            })
        }
        // Background-download progress/completion events from the Python thread.
        onReceived: {
            if (data[0] === "download_progress") {
                backend.activeDownloads = Logic.dlProgress(backend.activeDownloads,
                                                           data[1], data[2], data[3])
            }
            else if (data[0] === "download_done") {
                var dl = Logic.dlDone(backend.activeDownloads, data[1], data[2])
                backend.activeDownloads = dl.list
                backend.downloadFinished(data[1], data[2], data[3], data[4], dl.title)
                backend.loadDownloads()
            }
            else if (data[0] === "ytdlp_install_progress")
                backend.installPct = data[1]
            else if (data[0] === "ytdlp_install_done") {
                backend.installing = false
                backend.installPct = -1
                if (data[3] && data[3].length > 0) {
                    backend.ytdlpVersion = data[3]
                    backend.ready = true
                }
                backend.updateFinished(!!data[1], data[2])
            }
            else if (data[0] === "ytdlp_zipapp_progress")
                backend.fastResolvePct = data[1]
            else if (data[0] === "ytdlp_zipapp_done") {
                backend.fastResolveInstalling = false
                backend.fastResolvePct = -1
                backend.fastResolveStatusMsg = data[2]
                if (data[3] && data[3].length > 0)
                    backend.fastResolveVersion = data[3]
                backend.loadFastResolveStatus()   // refresh installed/version from disk truth
            }
            else if (data[0] === "ffmpeg_install_progress")
                backend.ffmpegPct = data[1]
            else if (data[0] === "ffmpeg_install_done") {
                backend.ffmpegInstalling = false
                backend.ffmpegPct = -1
                backend.ffmpegStatusMsg = data[2]
                backend.ffmpegNeedsConfirm = (data[4] === true)   // pin mismatch → offer override (M12)
                if (data[3] && data[3].length > 0) {
                    backend.ffmpegVersion = data[3]
                    backend.ffmpegReady = true
                }
            }
            else if (data[0] === "deno_install_progress")
                backend.denoPct = data[1]
            else if (data[0] === "deno_install_done") {
                backend.denoInstalling = false
                backend.denoPct = -1
                backend.denoStatusMsg = data[2]
                backend.loadPotStatus()   // refresh potDeno — the provider setup unlocks once found
            }
            else if (data[0] === "pot_install_progress")
                backend.potStatusMsg = data[1]
            else if (data[0] === "pot_install_done") {
                backend.potInstalling = false
                backend.potStatusMsg = data[2]
                backend.loadPotStatus()
            }
        }
        onError: console.log("python error: " + traceback)
    }

    // The playback fast lane: a second PyOtherSide element = its OWN worker thread (the
    // interpreter underneath is shared, so module state and caches are the same objects).
    // Every py.call above shares py's single queue, where one slow background job dams
    // everything behind it — resolve()/prefetchResolve()/parseUrl() ride here instead.
    // youfish is built for cross-thread use (per-thread YoutubeDL; the prefetch threads
    // already exercise it). Declared AFTER py so pyotherside.send events keep arriving at
    // py's onReceived whichever instance pyotherside routes them to.
    Python {
        id: pyFast
        Component.onCompleted: {
            addImportPath(Qt.resolvedUrl("../python").toString().replace("file://", ""))
            // Same module as py — python's import lock guarantees exactly one full module
            // initialization no matter which element's import wins the race.
            importModule("youfish", function() { backend.fastLaneReady = true })
        }
        onError: console.log("python error (fast lane): " + traceback)
    }

    // The background lane: the feed refresh, its duration/Shorts classification and comment walks —
    // the slow chores that used to share py's queue, so opening a channel while the feed refreshed
    // waited for the whole refresh. Same shared interpreter as py/pyFast; declared after py for the
    // same pyotherside.send reason as pyFast.
    Python {
        id: pyBg
        Component.onCompleted: {
            addImportPath(Qt.resolvedUrl("../python").toString().replace("file://", ""))
            importModule("youfish", function() { backend.bgLaneReady = true })
        }
        onError: console.log("python error (background lane): " + traceback)
    }
}
