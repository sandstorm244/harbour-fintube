#ifndef VIDEOPLAYER_H
#define VIDEOPLAYER_H

#include <QQuickPaintedItem>
#include <QImage>
#include <QMutex>
#include <QString>
#include <QTimer>
#include <QElapsedTimer>
#include <atomic>
#include <gst/gst.h>

class HwVideoSink;

// A GStreamer video player rendered into the QML scene via QQuickPaintedItem.
// Plays YouTube's separate video-only + audio-only DASH tracks through one
// pipeline (two uridecodebins, shared clock), sets the HTTP User-Agent on the
// source so googlevideo doesn't 403, and forces software decode for v1 so the
// frames are CPU-mappable for the appsink.
class VideoPlayer : public QQuickPaintedItem
{
    Q_OBJECT
    Q_PROPERTY(QString videoUrl READ videoUrl WRITE setVideoUrl NOTIFY videoUrlChanged)
    Q_PROPERTY(QString audioUrl READ audioUrl WRITE setAudioUrl NOTIFY audioUrlChanged)
    Q_PROPERTY(QString userAgent READ userAgent WRITE setUserAgent NOTIFY userAgentChanged)
    // Per-branch container ext ("mp4"/"m4a"/"webm"/…) of the stream behind each URL, from the
    // resolve picks. Drives seekability: qtdemux (mp4/m4a) can't push-seek, so those branches
    // get a downloadbuffer; matroska (webm) branches stay lean. Set BEFORE the url properties.
    Q_PROPERTY(QString videoExt READ videoExt WRITE setVideoExt NOTIFY videoExtChanged)
    Q_PROPERTY(QString audioExt READ audioExt WRITE setAudioExt NOTIFY audioExtChanged)
    Q_PROPERTY(bool playing READ playing NOTIFY playingChanged)
    // Position and duration are in milliseconds, polled off the pipeline clock.
    Q_PROPERTY(qint64 position READ position NOTIFY positionChanged)
    Q_PROPERTY(qint64 duration READ duration NOTIFY durationChanged)
    // Playback speed (1.0 = normal); applied via a rate-seek, pitch-corrected by scaletempo.
    Q_PROPERTY(qreal rate READ rate WRITE setRate NOTIFY rateChanged)
    // Hardware decode: route video through droidvdec->droideglsink instead of the software
    // appsink. Set from Settings before play(); YOUFISH_HWDEC=1 forces it on for testing.
    Q_PROPERTY(bool hwDecode READ hwDecode WRITE setHwDecode NOTIFY hwDecodeChanged)
    // PulseAudio sink the audio stream is playing on ("" until known; kept across stops).
    // Polled with the position, so a switch to Bluetooth shows within half a second.
    Q_PROPERTY(QString audioDevice READ audioDevice NOTIFY audioDeviceChanged)

public:
    explicit VideoPlayer(QQuickItem *parent = nullptr);
    ~VideoPlayer() override;

    void paint(QPainter *painter) override;

    QString videoUrl() const { return m_videoUrl; }
    QString audioUrl() const { return m_audioUrl; }
    QString userAgent() const { return m_userAgent; }
    QString videoExt() const { return m_videoExt; }
    QString audioExt() const { return m_audioExt; }
    bool playing() const { return m_playing; }
    qint64 position() const { return m_position; }
    qint64 duration() const { return m_duration; }
    qreal rate() const { return m_rate; }
    bool hwDecode() const { return m_hwDecodeReq; }

    void setVideoUrl(const QString &url);
    void setAudioUrl(const QString &url);
    void setUserAgent(const QString &ua);
    void setVideoExt(const QString &ext);
    void setAudioExt(const QString &ext);
    void setRate(qreal rate);
    void setHwDecode(bool on);

    Q_INVOKABLE void play();
    Q_INVOKABLE void pause();
    Q_INVOKABLE void stop();
    Q_INVOKABLE void seek(qint64 positionMs);
    // Restore a position as soon as the pipeline can take it. Unlike seek(), which needs a live
    // pipeline NOW, this defers until preroll (both branches' pads linked) if we're not ready yet —
    // used for resume-from-saved-position and quality/audio-track switches, where seeking too early
    // let one branch (esp. a slow-buffering dub) miss the seek and desync.
    Q_INVOKABLE void seekWhenReady(qint64 positionMs);
    // Freeze/thaw just the video branch (audio keeps playing) when the app is hidden, so we
    // don't decode frames nobody can see. Auto-driven from QML by the app's active state.
    Q_INVOKABLE void setVideoActive(bool active);

    // Force a repaint so the current frame is re-uploaded from CPU memory. Called on resume from
    // a display-off/on cycle, which can drop/corrupt the frame's GL texture (black frame on wake).
    Q_INVOKABLE void requestRepaint();

    // 10-band equalizer (equalizer-10bands, spliced after scaletempo). Values persist across
    // pipeline rebuilds, so QML sets them once from settings and on each change. Gains are dB
    // (clamped -24..+12); disabled = flat (transparent). No-op if the plugin is unavailable.
    Q_INVOKABLE void setEqEnabled(bool on);
    Q_INVOKABLE void setEqBand(int index, double gainDb);

    // Volume boost above the system maximum, with a soft limiter after it so the extra gain
    // doesn't hard-clip (the distortion raw >100% causes). gain is linear (1.0 = no boost).
    Q_INVOKABLE void setBoost(double gain);

    // Channel handling for phones whose stereo speakers ignore rotation: 0 = as is, 1 = swap
    // left and right, 2 = mono. Applies live, to the next buffer, and persists across rebuilds.
    // QML decides the mode (logic.js speakerChannelMode).
    Q_INVOKABLE void setChannelMode(int mode);
    QString audioDevice() const { return m_audioDevice; }

signals:
    void videoUrlChanged();
    void audioUrlChanged();
    void userAgentChanged();
    void videoExtChanged();
    void audioExtChanged();
    void playingChanged();
    void positionChanged();
    void durationChanged();
    void rateChanged();
    void hwDecodeChanged();
    void audioDeviceChanged();
    void errorOccurred(const QString &message);
    void ended();                     // video reached its natural end (for autoplay queues)

private:
    void buildPipeline();
    void teardown();
    void setError(const QString &message);
    void updatePosition();
    void sendSeek(qint64 positionMs);
    void retrySplitSeek();        // recover a dual-branch seek that only ONE branch accepted
    void applyEqBands();          // push m_eqBands (or flat, when disabled) onto the live element

    static void onSourceSetup(GstElement *bin, GstElement *source, gpointer self);
    static void onVideoPad(GstElement *bin, GstPad *pad, gpointer self);
    static void onAudioPad(GstElement *bin, GstPad *pad, gpointer self);
    // Muxed streams (one URL carrying both tracks, e.g. YouTube's progressive itag 18 —
    // the only format left when YouTube forces SABR on the adaptive ones): a single
    // uridecodebin whose video AND audio pads are both routed to their sinks.
    static void onMuxedPad(GstElement *bin, GstPad *pad, gpointer self);
    static GstFlowReturn onNewSample(GstElement *sink, gpointer self);
    static gboolean onBusMessage(GstBus *bus, GstMessage *msg, gpointer self);
    static GstPadProbeReturn onChannelProbe(GstPad *pad, GstPadProbeInfo *info, gpointer self);

    QString m_videoUrl;
    QString m_audioUrl;
    QString m_userAgent;
    QString m_videoExt;
    QString m_audioExt;
    bool m_playing = false;
    bool m_ended = false;
    qint64 m_position = 0;
    qint64 m_duration = 0;
    qreal m_rate = 1.0;
    bool m_rateEngaged = false;   // non-default start speed engaged once, during preroll
    bool m_prerolled = false;     // pipeline has finished preroll (both branches' pads linked)
    qint64 m_pendingSeekMs = -1;  // deferred seekWhenReady() target, applied at preroll (-1 = none)
    QTimer *m_seekRetryTimer = nullptr;  // one-shot: re-send / recover a SPLIT dual-branch seek
    qint64 m_seekRetryMs = -1;    // the split seek's target (-1 = none pending)
    bool m_seekRetried = false;   // the single in-place retry has been spent for this target
    // The one rebuild per split episode is spent (see retrySplitSeek). Cleared only by a
    // fresh USER seek or a seek that comes back aligned — deliberately NOT by teardown,
    // which runs INSIDE the rebuild itself.
    bool m_seekRebuilt = false;
    // mp4-video seek, phase 2: the audio branch is re-seeked to the video's actual (keyframe)
    // landing position at the seek's ASYNC_DONE. -1 = no align pending. Holds the REQUESTED
    // target as the fallback when the landed-position query fails.
    qint64 m_pendingAudioAlignMs = -1;
    bool m_videoActive = true;
    bool m_muxed = false;   // single-source mode: m_videoBin carries both video + audio
    bool m_hwDecode = false;// effective mode this build (m_hwDecodeReq, reset each buildPipeline)
    bool m_hwDecodeReq = false; // requested via the hwDecode property / YOUFISH_HWDEC override
    QTimer *m_posTimer = nullptr;
    QElapsedTimer m_prerollTimer;   // play()->first PLAYING, for start-latency profiling
    bool m_prerollLogged = false;

    GstElement *m_pipeline = nullptr;
    GstElement *m_videoBin = nullptr;
    GstElement *m_audioBin = nullptr;
    GstElement *m_videoConvert = nullptr;
    GstElement *m_appsink = nullptr;
    GstElement *m_scaletempo = nullptr;
    GstElement *m_pulsesink = nullptr;
    // Optional 10-band equalizer inserted scaletempo -> eqConvIn -> equalizer -> eqConvOut -> sink.
    GstElement *m_equalizer = nullptr;
    GstElement *m_eqConvIn = nullptr;
    GstElement *m_eqConvOut = nullptr;
    bool m_eqEnabled = false;
    double m_eqBands[10] = {0};
    // Optional volume boost + soft limiter (audioconvert -> volume -> rglimiter) before the sink.
    GstElement *m_dynConv = nullptr;
    GstElement *m_boost = nullptr;
    GstElement *m_limiter = nullptr;
    double m_boostGain = 1.0;
    // Channel stage (audioconvert -> capsfilter F32 stereo) right after scaletempo; a buffer
    // probe on the capsfilter rewrites the samples per m_channelMode. Read on the streaming
    // thread, hence atomic.
    GstElement *m_chanConv = nullptr;
    GstElement *m_chanCaps = nullptr;
    std::atomic<int> m_channelMode{0};
    QString m_audioDevice;
    // Mode-independent handles onto the video branch: m_videoInput is what the decoded video
    // pad links into (videoconvert in SW, droideglsink in HW); m_videoSink is the branch tail
    // we address for seeks (appsink in SW, droideglsink in HW).
    GstElement *m_videoInput = nullptr;
    GstElement *m_videoSink = nullptr;
    GstElement *m_hwDec = nullptr; // explicit droidvdec (hw mode); encoded video links into it
    HwVideoSink *m_hw = nullptr;   // non-null only while the hardware path is active
    // Serialises the render thread's use of m_hw in paint() against teardown()'s delete of it on
    // the GUI thread, so a stop/close landing mid-paint can't free the sink under the renderer.
    QMutex m_hwMutex;
    guint m_busWatch = 0;

    QImage m_frame;
    QMutex m_frameMutex;
};

#endif // VIDEOPLAYER_H
