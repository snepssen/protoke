// The part of SQLite's stable C interface that Protoke uses, for systems whose
// SDK has no SQLite module. The library is opened at run time, so neither
// building nor starting Protoke needs its development files. The wrappers are
// static on purpose: GTK's own libraries may bring a SQLite into this process.
#pragma once

typedef struct sqlite3 sqlite3;
typedef struct sqlite3_stmt sqlite3_stmt;
typedef void (*sqlite3_destructor_type)(void *);

#define SQLITE_OK 0
#define SQLITE_CONSTRAINT 19
#define SQLITE_ROW 100
#define SQLITE_DONE 101
#define SQLITE_OPEN_READWRITE 0x00000002
#define SQLITE_OPEN_CREATE 0x00000004

struct protoke_sqlite {
    int (*open_v2)(const char *, sqlite3 **, int, const char *);
    int (*close_v2)(sqlite3 *);
    int (*busy_timeout)(sqlite3 *, int);
    const char *(*errmsg)(sqlite3 *);
    int (*errcode)(sqlite3 *);
    int (*exec)(sqlite3 *, const char *, int (*)(void *, int, char **, char **), void *, char **);
    int (*prepare_v2)(sqlite3 *, const char *, int, sqlite3_stmt **, const char **);
    int (*finalize)(sqlite3_stmt *);
    int (*bind_text)(sqlite3_stmt *, int, const char *, int, sqlite3_destructor_type);
    int (*step)(sqlite3_stmt *);
    int (*column_count)(sqlite3_stmt *);
    const unsigned char *(*column_text)(sqlite3_stmt *, int);
};

/// The library's functions, or NULL when this system has no SQLite 3. Ask before calling any wrapper.
const struct protoke_sqlite *protoke_sqlite(void);

static inline int sqlite3_open_v2(const char *file, sqlite3 **db, int flags, const char *vfs) { return protoke_sqlite()->open_v2(file, db, flags, vfs); }
static inline int sqlite3_close_v2(sqlite3 *db) { return protoke_sqlite()->close_v2(db); }
static inline int sqlite3_busy_timeout(sqlite3 *db, int milliseconds) { return protoke_sqlite()->busy_timeout(db, milliseconds); }
static inline const char *sqlite3_errmsg(sqlite3 *db) { return protoke_sqlite()->errmsg(db); }
static inline int sqlite3_errcode(sqlite3 *db) { return protoke_sqlite()->errcode(db); }
static inline int sqlite3_exec(sqlite3 *db, const char *sql, int (*row)(void *, int, char **, char **), void *context, char **message) { return protoke_sqlite()->exec(db, sql, row, context, message); }
static inline int sqlite3_prepare_v2(sqlite3 *db, const char *sql, int length, sqlite3_stmt **statement, const char **tail) { return protoke_sqlite()->prepare_v2(db, sql, length, statement, tail); }
static inline int sqlite3_finalize(sqlite3_stmt *statement) { return protoke_sqlite()->finalize(statement); }
static inline int sqlite3_bind_text(sqlite3_stmt *statement, int index, const char *text, int length, sqlite3_destructor_type release) { return protoke_sqlite()->bind_text(statement, index, text, length, release); }
static inline int sqlite3_step(sqlite3_stmt *statement) { return protoke_sqlite()->step(statement); }
static inline int sqlite3_column_count(sqlite3_stmt *statement) { return protoke_sqlite()->column_count(statement); }
static inline const unsigned char *sqlite3_column_text(sqlite3_stmt *statement, int column) { return protoke_sqlite()->column_text(statement, column); }
