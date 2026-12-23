#include "CSQLite.h"
#include "CPlatform.h"
#include <stddef.h>
#ifdef _WIN32
#include <windows.h>
#else
#include <pthread.h>
#endif

static struct protoke_sqlite functions;
static int found;

static void load(void) {
#ifdef _WIN32
    void *library = protoke_library("winsqlite3.dll", NULL);   // part of Windows
#else
    void *library = protoke_library("libsqlite3.so.0", NULL);
    if (!library) library = protoke_library("libsqlite3.so", NULL);
#endif
    if (!library) return;
    // The library stays open for as long as this process runs.
#define FIND(name) if (!(*(void **)&functions.name = protoke_symbol(library, "sqlite3_" #name))) return
    FIND(open_v2); FIND(close_v2); FIND(busy_timeout); FIND(errmsg); FIND(errcode); FIND(exec);
    FIND(prepare_v2); FIND(finalize); FIND(bind_text); FIND(step); FIND(column_count); FIND(column_text);
#undef FIND
    found = 1;
}

#ifdef _WIN32
static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
static BOOL CALLBACK start(PINIT_ONCE token, PVOID value, PVOID *context) {
    (void)token; (void)value; (void)context;
    load();
    return TRUE;
}
#else
static pthread_once_t once = PTHREAD_ONCE_INIT;
#endif

const struct protoke_sqlite *protoke_sqlite(void) {
#ifdef _WIN32
    InitOnceExecuteOnce(&once, start, NULL, NULL);
#else
    pthread_once(&once, load);
#endif
    return found ? &functions : NULL;
}
