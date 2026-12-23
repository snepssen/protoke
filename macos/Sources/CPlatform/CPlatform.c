#include "CPlatform.h"
#include <errno.h>
#include <stdio.h>
#include <string.h>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <fcntl.h>
#include <io.h>
#include <stdlib.h>

// Long enough for any path Windows accepts. The caller frees it.
static wchar_t *wide(const char *text) {
    int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, NULL, 0);
    if (count <= 0) return NULL;
    wchar_t *result = malloc((size_t)count * sizeof(wchar_t));
    if (!result) return NULL;
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, -1, result, count);
    for (wchar_t *c = result; *c; c++) if (*c == L'/') *c = L'\\';
    return result;
}

static int reason(DWORD error) {
    switch (error) {
    case ERROR_SUCCESS: return 0;
    case ERROR_FILE_NOT_FOUND: case ERROR_PATH_NOT_FOUND: case ERROR_INVALID_NAME: case ERROR_BAD_NETPATH: return ENOENT;
    case ERROR_FILE_EXISTS: case ERROR_ALREADY_EXISTS: return EEXIST;
    case ERROR_ACCESS_DENIED: case ERROR_SHARING_VIOLATION: case ERROR_LOCK_VIOLATION: case ERROR_WRITE_PROTECT: return EACCES;
    case ERROR_NOT_SUPPORTED: case ERROR_INVALID_FUNCTION: case ERROR_TOO_MANY_LINKS: return EPERM;
    case ERROR_DISK_FULL: case ERROR_HANDLE_DISK_FULL: return ENOSPC;
    case ERROR_NOT_SAME_DEVICE: return EXDEV;
    case ERROR_NOT_ENOUGH_MEMORY: case ERROR_OUTOFMEMORY: return ENOMEM;
    default: return EIO;
    }
}

int protoke_create(const char *path, int exclusive, int permissions) {
    (void)permissions;   // A file inherits the permissions of its folder, which is the user's own.
    wchar_t *name = wide(path);
    if (!name) return EINVAL;
    HANDLE file = CreateFileW(name, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                              exclusive ? CREATE_NEW : CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    int result = file == INVALID_HANDLE_VALUE ? reason(GetLastError()) : 0;
    if (file != INVALID_HANDLE_VALUE) CloseHandle(file);
    free(name);
    return result;
}

int protoke_rename(const char *from, const char *to) {
    wchar_t *source = wide(from), *target = wide(to);
    int result = EINVAL;
    if (source && target) {
        // A scanner or the search index can hold a new file open for a moment.
        for (int attempt = 0;; attempt++) {
            if (MoveFileExW(source, target, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) { result = 0; break; }
            DWORD error = GetLastError();
            result = reason(error);
            if (attempt == 20 || (error != ERROR_SHARING_VIOLATION && error != ERROR_ACCESS_DENIED)) break;
            Sleep(25);
        }
    }
    free(source);
    free(target);
    return result;
}

int protoke_link(const char *from, const char *to) {
    wchar_t *source = wide(from), *target = wide(to);
    int result = EINVAL;
    if (source && target) result = CreateHardLinkW(target, source, NULL) ? 0 : reason(GetLastError());
    free(source);
    free(target);
    return result;
}

int protoke_remove(const char *path) {
    wchar_t *name = wide(path);
    if (!name) return EINVAL;
    int result = DeleteFileW(name) ? 0 : reason(GetLastError());
    free(name);
    return result;
}

int protoke_can_read(const char *path) {
    wchar_t *name = wide(path);
    if (!name) return 0;
    HANDLE file = CreateFileW(name, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING, 0, NULL);
    free(name);
    if (file == INVALID_HANDLE_VALUE) return 0;
    CloseHandle(file);
    return 1;
}

int protoke_file(const char *path, int follow, ProtokeFile *out) {
    wchar_t *name = wide(path);
    if (!name) return EINVAL;
    HANDLE file = CreateFileW(name, FILE_READ_ATTRIBUTES, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
                              FILE_FLAG_BACKUP_SEMANTICS | (follow ? 0 : FILE_FLAG_OPEN_REPARSE_POINT), NULL);
    free(name);
    if (file == INVALID_HANDLE_VALUE) return reason(GetLastError());
    BY_HANDLE_FILE_INFORMATION info;
    FILE_ATTRIBUTE_TAG_INFO tag;
    int result = GetFileInformationByHandle(file, &info) ? 0 : reason(GetLastError());
    if (!result) {
        int isLink = !follow && (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)
            && GetFileInformationByHandleEx(file, FileAttributeTagInfo, &tag, sizeof tag)
            && (tag.ReparseTag == IO_REPARSE_TAG_SYMLINK || tag.ReparseTag == IO_REPARSE_TAG_MOUNT_POINT);
        uint64_t ticks = ((uint64_t)info.ftLastWriteTime.dwHighDateTime << 32) | info.ftLastWriteTime.dwLowDateTime;
        out->size = (int64_t)(((uint64_t)info.nFileSizeHigh << 32) | info.nFileSizeLow);
        out->modified = ((int64_t)ticks - 116444736000000000LL) * 100;
        out->kind = isLink ? 3 : (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) ? 2 : 1;
    }
    CloseHandle(file);
    return result;
}

intptr_t protoke_lock(const char *path, int wait, int make) {
    wchar_t *name = wide(path);
    if (!name) return -2;
    HANDLE file = CreateFileW(name, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL,
                              make ? OPEN_ALWAYS : OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
    DWORD error = GetLastError();
    free(name);
    if (file == INVALID_HANDLE_VALUE) return reason(error) == ENOENT ? -3 : -2;
    OVERLAPPED start = {0};
    // The first byte, which the Python service locks as well.
    if (!LockFileEx(file, LOCKFILE_EXCLUSIVE_LOCK | (wait ? 0 : LOCKFILE_FAIL_IMMEDIATELY), 0, 1, 0, &start)) {
        CloseHandle(file);
        return -1;
    }
    return (intptr_t)file;
}

void protoke_unlock(intptr_t lock) { if (lock >= 0) CloseHandle((HANDLE)lock); }

void *protoke_library(const char *path, const char **error) {
    static char text[128];
    wchar_t *name = wide(path);
    HMODULE module = NULL;
    if (name) {
        DWORD flags = LOAD_LIBRARY_SEARCH_DEFAULT_DIRS;
        // The libraries beside a named one are its own.
        if ((name[0] && name[1] == L':') || (name[0] == L'\\' && name[1] == L'\\')) flags |= LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR;
        module = LoadLibraryExW(name, NULL, flags);
    }
    if (!module && error) {
        snprintf(text, sizeof text, "Windows error %lu", GetLastError());
        *error = text;
    }
    free(name);
    return module;
}

void *protoke_symbol(void *library, const char *name) { return (void *)GetProcAddress((HMODULE)library, name); }

void protoke_kill(int64_t process) {
    HANDLE handle = OpenProcess(PROCESS_TERMINATE, FALSE, (DWORD)process);
    if (!handle) return;
    TerminateProcess(handle, 1);
    CloseHandle(handle);
}

void protoke_ignore_broken_pipes(void) {}

void protoke_binary_streams(void) {
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
}

void protoke_system(ProtokeSystem *out) {
    memset(out, 0, sizeof *out);
    snprintf(out->name, sizeof out->name, "Windows");
    // GetVersionEx answers with what the program was built for.
    typedef LONG(WINAPI * GetVersionFunction)(OSVERSIONINFOW *);
    HMODULE system = GetModuleHandleW(L"ntdll.dll");
    GetVersionFunction version = system ? (GetVersionFunction)(void *)GetProcAddress(system, "RtlGetVersion") : NULL;
    OSVERSIONINFOW info = {.dwOSVersionInfoSize = sizeof info};
    if (version && version(&info) == 0) {
        snprintf(out->release, sizeof out->release, "%lu.%lu.%lu", info.dwMajorVersion, info.dwMinorVersion, info.dwBuildNumber);
    }
    SYSTEM_INFO hardware;
    GetNativeSystemInfo(&hardware);
    const char *machine = hardware.wProcessorArchitecture == PROCESSOR_ARCHITECTURE_AMD64 ? "AMD64"
        : hardware.wProcessorArchitecture == PROCESSOR_ARCHITECTURE_ARM64 ? "ARM64" : "unknown";
    snprintf(out->machine, sizeof out->machine, "%s", machine);
}

#else
#include <dlfcn.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <sys/utsname.h>
#include <unistd.h>

int protoke_create(const char *path, int exclusive, int permissions) {
    int file = open(path, O_WRONLY | O_CREAT | O_CLOEXEC | (exclusive ? O_EXCL : O_TRUNC), (mode_t)permissions);
    if (file < 0) return errno;
    close(file);
    return 0;
}

int protoke_rename(const char *from, const char *to) { return rename(from, to) == 0 ? 0 : errno; }

int protoke_link(const char *from, const char *to) {
    if (link(from, to) == 0) return 0;
    return errno == ENOTSUP || errno == EOPNOTSUPP ? EPERM : errno;
}

int protoke_remove(const char *path) { return unlink(path) == 0 ? 0 : errno; }
int protoke_can_read(const char *path) { return access(path, R_OK) == 0; }

int protoke_file(const char *path, int follow, ProtokeFile *out) {
    struct stat info;
    if ((follow ? stat(path, &info) : lstat(path, &info)) != 0) return errno;
    out->size = info.st_size;
#ifdef __APPLE__
    out->modified = (int64_t)info.st_mtimespec.tv_sec * 1000000000 + info.st_mtimespec.tv_nsec;
#else
    out->modified = (int64_t)info.st_mtim.tv_sec * 1000000000 + info.st_mtim.tv_nsec;
#endif
    out->kind = S_ISREG(info.st_mode) ? 1 : S_ISDIR(info.st_mode) ? 2 : S_ISLNK(info.st_mode) ? 3 : 0;
    return 0;
}

intptr_t protoke_lock(const char *path, int wait, int make) {
    int file = open(path, O_RDWR | O_CLOEXEC | (make ? O_CREAT : 0), 0600);
    if (file < 0) return errno == ENOENT ? -3 : -2;
    int result;
    do { result = flock(file, LOCK_EX | (wait ? 0 : LOCK_NB)); } while (result != 0 && errno == EINTR);
    if (result != 0) {
        close(file);
        return -1;
    }
    return file;
}

void protoke_unlock(intptr_t lock) { if (lock >= 0) close((int)lock); }

void *protoke_library(const char *path, const char **error) {
    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!library && error) *error = dlerror();
    return library;
}

void *protoke_symbol(void *library, const char *name) { return dlsym(library, name); }
void protoke_kill(int64_t process) { if (process > 0) kill((pid_t)process, SIGKILL); }
void protoke_ignore_broken_pipes(void) { signal(SIGPIPE, SIG_IGN); }
void protoke_binary_streams(void) {}

void protoke_system(ProtokeSystem *out) {
    memset(out, 0, sizeof *out);
    struct utsname host;
    if (uname(&host) != 0) return;
    snprintf(out->name, sizeof out->name, "%s", host.sysname);
    snprintf(out->release, sizeof out->release, "%s", host.release);
    snprintf(out->machine, sizeof out->machine, "%s", host.machine);
}
#endif
