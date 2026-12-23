#ifndef CPLATFORM_H
#define CPLATFORM_H
#include <stdint.h>

// What Protoke needs of the operating system beyond Foundation. Every path is UTF-8.
// Functions that answer an int give 0 for success and otherwise an errno value, on Windows too.

/// Makes an empty file. With `exclusive`, a file that exists is refused and left alone.
int protoke_create(const char *path, int exclusive, int permissions);
/// Moves a file, replacing the one that has the name, in one step.
int protoke_rename(const char *from, const char *to);
/// Gives a file a second name. EEXIST when that name is taken, EPERM where the volume has no hard links.
int protoke_link(const char *from, const char *to);
int protoke_remove(const char *path);
int protoke_can_read(const char *path);

typedef struct {
    int64_t size;
    int64_t modified;   // nanoseconds since 1970
    int kind;           // 1 file, 2 folder, 3 link, 0 anything else
} ProtokeFile;
/// With `follow`, a link is answered with what it leads to.
int protoke_file(const char *path, int follow, ProtokeFile *out);

/// Locks a file that is made if it is missing. The system lets go when this process ends.
/// Answers a lock of 0 or more, -1 when another process holds it, -2 when the file cannot be opened.
/// `make` 0 leaves a missing file missing and answers -3.
intptr_t protoke_lock(const char *path, int wait, int make);
void protoke_unlock(intptr_t lock);

/// Opens a library for as long as this process runs. NULL with a reason on failure.
void *protoke_library(const char *path, const char **error);
void *protoke_symbol(void *library, const char *name);

/// Ends a process at once.
void protoke_kill(int64_t process);
/// Lets writes to a closed pipe fail instead of ending this program.
void protoke_ignore_broken_pipes(void);
/// Sends and receives bytes on standard input and output unchanged.
void protoke_binary_streams(void);

typedef struct { char name[64], release[64], machine[64]; } ProtokeSystem;
void protoke_system(ProtokeSystem *out);
#endif
