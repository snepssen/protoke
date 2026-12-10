import CGStreamer
import Foundation

/// GStreamer exposes rate-aware seeking, which GtkMediaStream does not.
final class SyncPlayback {
    private let player: UnsafeMutablePointer<GstElement>
    private let bus: UnsafeMutablePointer<GstBus>
    private var needsSeek = true
    private var waitingForSeek = false
    private(set) var position = 0.0
    private(set) var playing = false
    private(set) var error: String?
    private var rate: Double
    private let duration: Double

    init?(url: URL, duration: Double, position: Double, rate: Double) {
        gst_init(nil, nil)
        guard let tempo = gst_element_factory_make("scaletempo", nil) else { return nil }
        defer { gst_object_unref(tempo) }
        guard let player = gst_element_factory_make("playbin", nil) else { return nil }
        guard let bus = gst_element_get_bus(player) else {
            gst_object_unref(player)
            return nil
        }
        gst_object_ref_sink(tempo)
        protoke_gst_configure(player, url.absoluteString, tempo)
        self.player = player
        self.bus = bus
        self.duration = duration
        self.position = position
        self.rate = rate
        gst_element_set_state(player, GST_STATE_PAUSED)
    }

    deinit {
        gst_element_set_state(player, GST_STATE_NULL)
        gst_object_unref(bus)
        gst_object_unref(player)
    }

    func play() {
        guard error == nil, !playing else { return }
        if position >= duration { seek(to: 0) }
        playing = true
        applySeek()
        if !needsSeek { gst_element_set_state(player, GST_STATE_PLAYING) }
    }

    func pause() {
        guard playing else { return }
        playing = false
        gst_element_set_state(player, GST_STATE_PAUSED)
    }

    func seek(to seconds: Double) {
        position = min(max(0, seconds), duration)
        needsSeek = true
        applySeek()
    }

    func setRate(_ rate: Double) {
        guard self.rate != rate else { return }
        self.rate = rate
        seek(to: position)
    }

    func update() {
        guard error == nil else { return }
        let types = GstMessageType(rawValue: GST_MESSAGE_ERROR.rawValue | GST_MESSAGE_EOS.rawValue
                                   | GST_MESSAGE_ASYNC_DONE.rawValue)
        while let message = gst_bus_pop_filtered(bus, types) {
            defer { gst_message_unref(message) }
            switch protoke_gst_message_type(message) {
            case GST_MESSAGE_ERROR:
                // GStreamer's diagnostic can contain the private, token-bearing media URL.
                error = "Audio playback failed. Check your audio output and GStreamer plugins."
                pause()
                return
            case GST_MESSAGE_EOS:
                position = duration
                pause()
            case GST_MESSAGE_ASYNC_DONE:
                waitingForSeek = false
            default:
                break
            }
        }
        if needsSeek {
            applySeek()
            if playing && !needsSeek { gst_element_set_state(player, GST_STATE_PLAYING) }
        }
        var nanoseconds: gint64 = 0
        if playing, !needsSeek, !waitingForSeek, gst_element_query_position(player, GST_FORMAT_TIME, &nanoseconds) != 0 {
            position = min(duration, Double(nanoseconds) / 1_000_000_000)
        }
    }

    private func applySeek() {
        guard needsSeek, !waitingForSeek, error == nil else { return }
        var state = GST_STATE_NULL
        guard gst_element_get_state(player, &state, nil, 0) == GST_STATE_CHANGE_SUCCESS,
              state == GST_STATE_PAUSED || state == GST_STATE_PLAYING else { return }
        let flags = GstSeekFlags(rawValue: GST_SEEK_FLAG_FLUSH.rawValue | GST_SEEK_FLAG_ACCURATE.rawValue)
        let target = gint64(position * 1_000_000_000)
        if gst_element_seek(player, rate, GST_FORMAT_TIME, flags, GST_SEEK_TYPE_SET, target,
                            GST_SEEK_TYPE_NONE, -1) != 0 {
            needsSeek = false
            waitingForSeek = true
        } else {
            error = "This audio source did not support seeking."
            pause()
        }
    }
}
