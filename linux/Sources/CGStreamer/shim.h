#include <gst/gst.h>

static inline void protoke_gst_configure(GstElement *player, const char *uri, GstElement *tempo) {
    // GstPlayFlags is registered by the playback plugin and is not in the public headers.
    const guint video = 1u << 0, text = 1u << 2;
    guint flags;
    g_object_get(player, "flags", &flags, NULL);
    g_object_set(player, "uri", uri, "audio-filter", tempo,
                 "flags", flags & ~(video | text), NULL);
}

static inline GstMessageType protoke_gst_message_type(GstMessage *message) {
    return GST_MESSAGE_TYPE(message);
}
