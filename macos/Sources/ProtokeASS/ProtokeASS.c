#include "ProtokeASS.h"
#include <dlfcn.h>
#include <stdlib.h>
#include <stdarg.h>

struct PTASS {
    void *module, *library, *renderer, *track;
    void (*library_done)(void *);
    void (*renderer_done)(void *);
    void (*free_track)(void *);
    const PTASSImage *(*render)(void *, void *, long long, int *);
};

static void ignore_message(int level, const char *format, va_list args, void *data) {
    (void)level; (void)format; (void)args; (void)data;
}

PTASS *pt_ass_open(const char *library, const char *path, int width, int height) {
    PTASS *ass = calloc(1, sizeof(*ass));
    if (!ass) return NULL;
    ass->module = dlopen(library, RTLD_LOCAL | RTLD_NOW);
    if (!ass->module) goto fail;
    void *(*library_init)(void) = dlsym(ass->module, "ass_library_init");
    void *(*renderer_init)(void *) = dlsym(ass->module, "ass_renderer_init");
    void (*frame_size)(void *, int, int) = dlsym(ass->module, "ass_set_frame_size");
    void (*fonts)(void *, const char *, const char *, int, const char *, int) = dlsym(ass->module, "ass_set_fonts");
    void *(*read_file)(void *, char *, char *) = dlsym(ass->module, "ass_read_file");
    void (*message)(void *, void (*)(int, const char *, va_list, void *), void *) = dlsym(ass->module, "ass_set_message_cb");
    ass->library_done = dlsym(ass->module, "ass_library_done");
    ass->renderer_done = dlsym(ass->module, "ass_renderer_done");
    ass->free_track = dlsym(ass->module, "ass_free_track");
    ass->render = dlsym(ass->module, "ass_render_frame");
    if (!library_init || !renderer_init || !frame_size || !fonts || !read_file ||
        !ass->library_done || !ass->renderer_done || !ass->free_track || !ass->render) goto fail;
    ass->library = library_init();
    if (!ass->library) goto fail;
    if (message) message(ass->library, ignore_message, NULL);
    ass->renderer = renderer_init(ass->library);
    if (!ass->renderer) goto fail;
    frame_size(ass->renderer, width, height);
    fonts(ass->renderer, NULL, "Helvetica", 1, NULL, 1);
    ass->track = read_file(ass->library, (char *)path, NULL);
    if (!ass->track) goto fail;
    return ass;
fail:
    pt_ass_close(ass);
    return NULL;
}

const PTASSImage *pt_ass_frame(PTASS *ass, int64_t milliseconds, int *changed) {
    return ass->render(ass->renderer, ass->track, milliseconds, changed);
}

void pt_ass_close(PTASS *ass) {
    if (!ass) return;
    if (ass->track) ass->free_track(ass->track);
    if (ass->renderer) ass->renderer_done(ass->renderer);
    if (ass->library) ass->library_done(ass->library);
    if (ass->module) dlclose(ass->module);
    free(ass);
}
