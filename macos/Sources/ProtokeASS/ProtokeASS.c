#include "ProtokeASS.h"
#ifdef _WIN32
#include <windows.h>
static void *load_module(const char *path) {
    wchar_t wide[32768];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, wide, 32768)) return NULL;
    DWORD flags = LOAD_LIBRARY_SEARCH_DEFAULT_DIRS;
    if ((wide[0] && wide[1] == L':') || (wide[0] == L'\\' && wide[1] == L'\\')) {
        flags |= LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR;
    }
    return LoadLibraryExW(wide, NULL, flags);
}
#define symbol(module, name) ((void *)GetProcAddress((HMODULE)(module), name))
#define close_module(module) FreeLibrary((HMODULE)(module))
#else
#include <dlfcn.h>
#define load_module(path) dlopen(path, RTLD_LOCAL | RTLD_NOW)
#define symbol(module, name) dlsym(module, name)
#define close_module(module) dlclose(module)
#endif
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>

#ifndef PT_ASS_BITMAP_CACHE_MB
#define PT_ASS_BITMAP_CACHE_MB 32
#endif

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

static PTASS *open_ass(const char *library, const char *path, const uint8_t *script,
                       size_t length, int width, int height,
                       const uint8_t *font, size_t font_length) {
    PTASS *ass = calloc(1, sizeof(*ass));
    if (!ass) return NULL;
    ass->module = load_module(library);
    if (!ass->module) goto fail;
    void *(*library_init)(void) = symbol(ass->module, "ass_library_init");
    void *(*renderer_init)(void *) = symbol(ass->module, "ass_renderer_init");
    void (*frame_size)(void *, int, int) = symbol(ass->module, "ass_set_frame_size");
    void (*fonts)(void *, const char *, const char *, int, const char *, int) = symbol(ass->module, "ass_set_fonts");
    void *(*read_file)(void *, char *, char *) = symbol(ass->module, "ass_read_file");
    void (*message)(void *, void (*)(int, const char *, va_list, void *), void *) = symbol(ass->module, "ass_set_message_cb");
    ass->library_done = symbol(ass->module, "ass_library_done");
    ass->renderer_done = symbol(ass->module, "ass_renderer_done");
    ass->free_track = symbol(ass->module, "ass_free_track");
    ass->render = symbol(ass->module, "ass_render_frame");
    if (!library_init || !renderer_init || !frame_size || !fonts || !read_file ||
        !ass->library_done || !ass->renderer_done || !ass->free_track || !ass->render) goto fail;
    ass->library = library_init();
    if (!ass->library) goto fail;
    if (message) message(ass->library, ignore_message, NULL);
    ass->renderer = renderer_init(ass->library);
    if (!ass->renderer) goto fail;
    frame_size(ass->renderer, width, height);
    // libass's default caches (about 128 MB of bitmaps plus 64 MB of
    // composites per renderer) fill during a full song of blurred face
    // outlines; cap them. Rendering is unchanged, only reuse is bounded.
    void (*cache_limits)(void *, int, int) = symbol(ass->module, "ass_set_cache_limits");
    if (cache_limits) cache_limits(ass->renderer, 0, PT_ASS_BITMAP_CACHE_MB);
    fonts(ass->renderer, NULL, "Helvetica", 1, NULL, 1);
    if (font && font_length <= INT32_MAX) {
        void (*add_font)(void *, const char *, const char *, int) = symbol(ass->module, "ass_add_font");
        if (add_font) add_font(ass->library, "Protoke fixture font.ttf", (const char *)font, (int)font_length);
    }
    if (script) {
        void *(*read_memory)(void *, char *, size_t, char *) = symbol(ass->module, "ass_read_memory");
        if (!read_memory || length > 64 * 1024 * 1024) goto fail;
        char *data = malloc(length + 1);
        if (!data) goto fail;
        memcpy(data, script, length);
        data[length] = 0;
        ass->track = read_memory(ass->library, data, length, NULL);
        free(data);
    } else {
        ass->track = read_file(ass->library, (char *)path, NULL);
    }
    if (!ass->track) goto fail;
    return ass;
fail:
    pt_ass_close(ass);
    return NULL;
}

int pt_ass_library_available(const char *library) {
    void *module = load_module(library);
    if (!module) return 0;
    int supported = symbol(module, "ass_library_init") && symbol(module, "ass_render_frame") &&
                    symbol(module, "ass_read_memory") && symbol(module, "ass_set_fonts");
    close_module(module);
    return supported;
}

PTASS *pt_ass_open(const char *library, const char *path, int width, int height) {
    return open_ass(library, path, NULL, 0, width, height, NULL, 0);
}

PTASS *pt_ass_open_memory(const char *library, const uint8_t *script, size_t length,
                         int width, int height, const uint8_t *font, size_t font_length) {
    return open_ass(library, NULL, script, length, width, height, font, font_length);
}

const PTASSImage *pt_ass_frame(PTASS *ass, int64_t milliseconds, int *changed) {
    return ass->render(ass->renderer, ass->track, milliseconds, changed);
}

void pt_ass_close(PTASS *ass) {
    if (!ass) return;
    if (ass->track) ass->free_track(ass->track);
    if (ass->renderer) ass->renderer_done(ass->renderer);
    if (ass->library) ass->library_done(ass->library);
    if (ass->module) close_module(ass->module);
    free(ass);
}
