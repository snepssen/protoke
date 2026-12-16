#pragma once
#include <stdint.h>
#include <stddef.h>

// Public libass image ABI. The bitmap belongs to the renderer until the next call.
typedef struct PTASSImage {
    int w, h, stride;
    const unsigned char *bitmap;
    uint32_t color;
    int dst_x, dst_y;
    struct PTASSImage *next;
    int type;
} PTASSImage;

typedef struct PTASS PTASS;
int pt_ass_library_available(const char *library);
PTASS *pt_ass_open(const char *library, const char *path, int width, int height);
PTASS *pt_ass_open_memory(const char *library, const uint8_t *script, size_t length,
                         int width, int height, const uint8_t *font, size_t font_length);
const PTASSImage *pt_ass_frame(PTASS *ass, int64_t milliseconds, int *changed);
void pt_ass_close(PTASS *ass);
