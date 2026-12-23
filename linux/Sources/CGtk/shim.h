#include <gtk/gtk.h>

typedef gboolean (*ProtokeKey)(guint key, guint state, gpointer data);
typedef void (*ProtokeDrop)(const char *path, gboolean last, gpointer data);

/* Variadic and value-based GTK calls that Swift cannot make itself. */
static inline void protoke_prefer_dark(int choice) {
    GtkSettings *settings = gtk_settings_get_default();
    if (!settings) return;
    if (choice < 0) gtk_settings_reset_property(settings, "gtk-application-prefer-dark-theme");
    else g_object_set(settings, "gtk-application-prefer-dark-theme", choice, NULL);
}

static gboolean protoke_key_pressed(GtkEventControllerKey *controller, guint key, guint code, GdkModifierType state, gpointer data) {
    (void)code;
    ProtokeKey handler = (ProtokeKey)g_object_get_data(G_OBJECT(controller), "protoke-key");
    return handler(key, (guint)state, data);
}

static inline void protoke_on_key(GtkWidget *widget, ProtokeKey handler, gpointer data) {
    GtkEventController *controller = gtk_event_controller_key_new();
    g_object_set_data(G_OBJECT(controller), "protoke-key", (gpointer)handler);
    g_signal_connect(controller, "key-pressed", G_CALLBACK(protoke_key_pressed), data);
    gtk_widget_add_controller(widget, controller);
}

#if GTK_CHECK_VERSION(4, 6, 0)
static gboolean protoke_dropped(GtkDropTarget *target, const GValue *value, double x, double y, gpointer data) {
    (void)x; (void)y;
    if (!G_VALUE_HOLDS(value, GDK_TYPE_FILE_LIST)) return FALSE;
    ProtokeDrop handler = (ProtokeDrop)g_object_get_data(G_OBJECT(target), "protoke-drop");
    GSList *files = gdk_file_list_get_files((GdkFileList *)g_value_get_boxed(value));
    for (GSList *item = files; item; item = item->next) {
        char *path = g_file_get_path((GFile *)item->data);
        if (path) handler(path, FALSE, data);
        g_free(path);
    }
    g_slist_free(files);
    handler("", TRUE, data);
    return TRUE;
}
#endif

static inline void protoke_on_drop(GtkWidget *widget, ProtokeDrop handler, gpointer data) {
#if GTK_CHECK_VERSION(4, 6, 0)
    GtkDropTarget *target = gtk_drop_target_new(GDK_TYPE_FILE_LIST, GDK_ACTION_COPY);
    g_object_set_data(G_OBJECT(target), "protoke-drop", (gpointer)handler);
    g_signal_connect(target, "drop", G_CALLBACK(protoke_dropped), data);
    gtk_widget_add_controller(widget, GTK_EVENT_CONTROLLER(target));
#else
    (void)widget; (void)handler; (void)data;
#endif
}
