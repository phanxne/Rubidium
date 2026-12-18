//
//  RubidiumZsign.cpp
//  Rubidium
//

#include "RubidiumZsign.h"

#include <errno.h>
#include <fcntl.h>
#include <getopt.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <dirent.h>
#include <sys/stat.h>
#include <sys/types.h>

#include <string>
#include <vector>
#include <algorithm>

#include "unzip.h"
#include "zip.h"

#include <openssl/bn.h>
#include <openssl/err.h>
#include <openssl/evp.h>
#include <openssl/rand.h>
#include <openssl/x509v3.h>
#include <openssl/pem.h>
#include <openssl/pkcs12.h>
#include <openssl/x509.h>

// zsign.cpp is compiled with -Dmain=zsign_main. It is C++, so this declaration
// must have C++ linkage to match the mangled symbol - do not wrap in extern "C".
int zsign_main(int argc, char *argv[]);

#if defined(__APPLE__)
extern "C" int optreset;
#endif

namespace {

constexpr size_t kPipeChunk = 4096;
constexpr size_t kCopyChunk = 128 * 1024;

// -------------------------------------------------------------------------
// stdout/stderr capture
//
// zsign logs through its own ZLog class, which writes to the process's
// standard streams. Rather than patch zsign (which would make the submodule
// painful to update), redirect fd 1 and 2 into a pipe for the duration of the
// call and split what comes out into lines.
// -------------------------------------------------------------------------

struct LogPump {
    int             readFD   = -1;
    CRZLogCallback  callback = nullptr;
    void           *context  = nullptr;
    pthread_t       thread{};
    bool            running  = false;
    std::string     partial;
};

/// Removes the terminal colour codes zsign puts in its messages (ESC [ ... m)
/// and any trailing CR, so a line reads as plain text.
std::string plainLine(const std::string &raw) {
    std::string line;
    line.reserve(raw.size());
    for (size_t i = 0; i < raw.size(); ++i) {
        if (raw[i] == '\x1B' && i + 1 < raw.size() && raw[i + 1] == '[') {
            size_t end = i + 2;
            while (end < raw.size() && (raw[end] < '@' || raw[end] > '~')) ++end;
            i = end;
            continue;
        }
        line.push_back(raw[i]);
    }
    while (!line.empty() && (line.back() == '\r' || line.back() == '\0')) {
        line.pop_back();
    }
    return line;
}

void *logPumpMain(void *raw) {
    LogPump *pump = static_cast<LogPump *>(raw);
    char buffer[kPipeChunk];

    for (;;) {
        ssize_t n = read(pump->readFD, buffer, sizeof(buffer));
        if (n > 0) {
            pump->partial.append(buffer, static_cast<size_t>(n));

            size_t start = 0;
            for (;;) {
                size_t nl = pump->partial.find('\n', start);
                if (nl == std::string::npos) break;

                std::string line = plainLine(pump->partial.substr(start, nl - start));
                if (pump->callback) {
                    pump->callback(line.c_str(), pump->context);
                }
                start = nl + 1;
            }
            pump->partial.erase(0, start);

            // Defend against a pathological single line with no newline.
            if (pump->partial.size() > 1u << 20) {
                if (pump->callback) pump->callback(pump->partial.c_str(), pump->context);
                pump->partial.clear();
            }
        } else if (n == 0) {
            break;                                   // EOF: all write ends closed.
        } else if (errno == EINTR) {
            continue;
        } else {
            break;
        }
    }

    if (!pump->partial.empty() && pump->callback) {
        // The reset code after the last message arrives here on its own.
        std::string line = plainLine(pump->partial);
        if (!line.empty()) pump->callback(line.c_str(), pump->context);
        pump->partial.clear();
    }
    return nullptr;
}

/// Owns the fd surgery so every early return restores the streams.
class StreamRedirect {
public:
    StreamRedirect(CRZLogCallback callback, void *context) {
        int fds[2];
        if (pipe(fds) != 0) { ok_ = false; return; }

        savedOut_ = dup(STDOUT_FILENO);
        savedErr_ = dup(STDERR_FILENO);
        if (savedOut_ < 0 || savedErr_ < 0) {
            close(fds[0]); close(fds[1]);
            ok_ = false;
            return;
        }

        if (dup2(fds[1], STDOUT_FILENO) < 0 || dup2(fds[1], STDERR_FILENO) < 0) {
            close(fds[0]); close(fds[1]);
            ok_ = false;
            return;
        }
        close(fds[1]);                                // Only fd 1 and 2 hold the write end now.

        // ZLog buffers; without this the callback would only fire at flush time.
        setvbuf(stdout, nullptr, _IONBF, 0);
        setvbuf(stderr, nullptr, _IONBF, 0);

        pump_.readFD   = fds[0];
        pump_.callback = callback;
        pump_.context  = context;

        if (pthread_create(&pump_.thread, nullptr, logPumpMain, &pump_) != 0) {
            restoreStreams();
            close(fds[0]);
            ok_ = false;
            return;
        }
        pump_.running = true;
        ok_ = true;
    }

    ~StreamRedirect() {
        if (!ok_) return;

        fflush(stdout);
        fflush(stderr);
        restoreStreams();                             // Closes the last write ends -> pump sees EOF.

        if (pump_.running) {
            pthread_join(pump_.thread, nullptr);
            pump_.running = false;
        }
        if (pump_.readFD >= 0) {
            close(pump_.readFD);
            pump_.readFD = -1;
        }
    }

    bool ok() const { return ok_; }

    StreamRedirect(const StreamRedirect &)            = delete;
    StreamRedirect &operator=(const StreamRedirect &) = delete;

private:
    void restoreStreams() {
        if (savedOut_ >= 0) { dup2(savedOut_, STDOUT_FILENO); close(savedOut_); savedOut_ = -1; }
        if (savedErr_ >= 0) { dup2(savedErr_, STDERR_FILENO); close(savedErr_); savedErr_ = -1; }
    }

    LogPump pump_;
    int     savedOut_ = -1;
    int     savedErr_ = -1;
    bool    ok_       = false;
};

// -------------------------------------------------------------------------
// Filesystem helpers
// -------------------------------------------------------------------------

bool makeDirectories(const std::string &path) {
    if (path.empty()) return false;

    std::string accumulated;
    size_t i = 0;
    if (path[0] == '/') { accumulated = "/"; i = 1; }

    while (i < path.size()) {
        size_t slash = path.find('/', i);
        std::string component = (slash == std::string::npos)
            ? path.substr(i)
            : path.substr(i, slash - i);

        if (!component.empty()) {
            if (accumulated.empty())        accumulated = component;
            else if (accumulated == "/")    accumulated += component;
            else                            accumulated += "/" + component;

            struct stat st;
            if (stat(accumulated.c_str(), &st) != 0) {
                if (mkdir(accumulated.c_str(), 0755) != 0 && errno != EEXIST) return false;
            } else if (!S_ISDIR(st.st_mode)) {
                return false;
            }
        }

        if (slash == std::string::npos) break;
        i = slash + 1;
    }
    return true;
}

/// True when `path` resolves (following every symlink) to `realRoot` itself or
/// something below it. `realRoot` must already be a realpath. A path that does
/// not resolve (dangling link, missing component) is treated as outside.
bool resolvesInside(const std::string &realRoot, const std::string &path) {
    char resolved[PATH_MAX];
    if (!realpath(path.c_str(), resolved)) return false;
    std::string real(resolved);
    if (real == realRoot) return true;
    std::string prefix = realRoot;
    if (prefix.empty() || prefix.back() != '/') prefix += '/';
    return real.compare(0, prefix.size(), prefix) == 0;
}

/// Creates `relative` under `destination` one component at a time, checking
/// after each step that the real location is still inside `realRoot`. The
/// plain makeDirectories() follows symlinks through stat(), so an archive that
/// plants a link and then names entries beneath it would otherwise steer the
/// extraction outside the destination. mkdir only ever runs on a prefix that
/// has already been verified, so nothing is created outside either.
bool makeDirectoriesWithin(const std::string &destination,
                           const std::string &realRoot,
                           const std::string &relative) {
    std::string accumulated = destination;
    size_t i = 0;
    while (i < relative.size()) {
        size_t slash = relative.find('/', i);
        std::string component = (slash == std::string::npos)
            ? relative.substr(i)
            : relative.substr(i, slash - i);

        if (!component.empty()) {
            accumulated += "/" + component;
            struct stat st;
            if (stat(accumulated.c_str(), &st) != 0) {
                if (mkdir(accumulated.c_str(), 0755) != 0 && errno != EEXIST) return false;
            }
            if (!resolvesInside(realRoot, accumulated)) return false;
            if (stat(accumulated.c_str(), &st) != 0 || !S_ISDIR(st.st_mode)) return false;
        }

        if (slash == std::string::npos) break;
        i = slash + 1;
    }
    return true;
}

/// A symlink entry's payload is acceptable only if it is relative and, read
/// lexically from the link's own directory, never climbs out of the
/// destination. `entryName` is the link's path relative to the destination.
bool isSafeLinkTarget(const std::string &entryName, const std::string &linkTarget) {
    if (linkTarget.empty() || linkTarget[0] == '/') return false;
    if (linkTarget.find('\0') != std::string::npos) return false;

    int depth = 0;   // Directories between the destination and the link's parent.
    {
        size_t start = 0;
        for (;;) {
            size_t slash = entryName.find('/', start);
            if (slash == std::string::npos) break;
            if (slash > start) ++depth;
            start = slash + 1;
        }
    }

    size_t start = 0;
    while (start <= linkTarget.size()) {
        size_t slash = linkTarget.find('/', start);
        std::string component = (slash == std::string::npos)
            ? linkTarget.substr(start)
            : linkTarget.substr(start, slash - start);

        if (component == "..") {
            if (--depth < 0) return false;
        } else if (!component.empty() && component != ".") {
            ++depth;
        }

        if (slash == std::string::npos) break;
        start = slash + 1;
    }
    return true;
}

std::string parentDirectory(const std::string &path) {
    size_t slash = path.find_last_of('/');
    return slash == std::string::npos ? std::string() : path.substr(0, slash);
}

/// Rejects absolute paths and any component that escapes the destination.
/// IPAs are untrusted input, so this is a security boundary, not a nicety.
bool isSafeEntryName(const std::string &name) {
    if (name.empty())      return false;
    if (name[0] == '/')    return false;
    if (name.find('\\') != std::string::npos) return false;   // Windows-style separators.

    size_t start = 0;
    while (start <= name.size()) {
        size_t slash = name.find('/', start);
        std::string component = (slash == std::string::npos)
            ? name.substr(start)
            : name.substr(start, slash - start);

        if (component == "..") return false;

        if (slash == std::string::npos) break;
        start = slash + 1;
    }
    return true;
}

/// Unix mode from a zip entry's external attributes, or 0 if absent
/// (archives written on Windows carry no mode).
mode_t modeFromExternalAttributes(uLong externalFA) {
    mode_t mode = static_cast<mode_t>((externalFA >> 16) & 0xFFFF);
    return mode;
}

struct ZipEntry {
    std::string relativePath;
    std::string absolutePath;
    bool        isDirectory = false;
    bool        isSymlink   = false;
    mode_t      mode        = 0644;
    off_t       size        = 0;
};

bool collectEntries(const std::string &root,
                    const std::string &relative,
                    std::vector<ZipEntry> &out) {
    std::string dirPath = relative.empty() ? root : root + "/" + relative;

    DIR *dir = opendir(dirPath.c_str());
    if (!dir) return false;

    std::vector<std::string> names;
    while (struct dirent *entry = readdir(dir)) {
        std::string name = entry->d_name;
        if (name == "." || name == "..") continue;
        names.push_back(name);
    }
    closedir(dir);

    // Deterministic ordering keeps archives reproducible between runs.
    std::sort(names.begin(), names.end());

    for (const std::string &name : names) {
        std::string rel = relative.empty() ? name : relative + "/" + name;
        std::string abs = root + "/" + rel;

        struct stat st;
        if (lstat(abs.c_str(), &st) != 0) return false;

        ZipEntry item;
        item.relativePath = rel;
        item.absolutePath = abs;
        item.mode         = st.st_mode & 0xFFFF;
        item.size         = st.st_size;

        if (S_ISLNK(st.st_mode)) {
            item.isSymlink = true;
            out.push_back(item);
        } else if (S_ISDIR(st.st_mode)) {
            item.isDirectory = true;
            out.push_back(item);
            if (!collectEntries(root, rel, out)) return false;
        } else if (S_ISREG(st.st_mode)) {
            out.push_back(item);
        }
        // Sockets, fifos and devices cannot appear in a valid .app bundle; skip.
    }
    return true;
}

}  // namespace

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

extern "C" const char *rubidium_zsign_error_string(int code) {
    switch (code) {
        case CRZOk:                   return "OK";
        case CRZErrorSignFailed:      return "zsign reported a failure";
        case CRZErrorBadArguments:    return "invalid arguments";
        case CRZErrorPipeSetupFailed: return "could not capture zsign output";
        case CRZErrorOpenArchive:     return "could not open archive";
        case CRZErrorReadArchive:     return "could not read archive";
        case CRZErrorWriteArchive:    return "could not write archive";
        case CRZErrorCreateDirectory: return "could not create directory";
        case CRZErrorWriteFile:       return "could not write file";
        case CRZErrorUnsafeEntryPath: return "archive contains an unsafe entry path";
        case CRZErrorCancelled:       return "cancelled";
        case CRZErrorBusy:            return "another signing operation is in progress";
        case CRZErrorBadPEM:          return "a PEM certificate or key could not be parsed";
        case CRZErrorPKCS12Failed:    return "could not assemble a PKCS#12 bundle";
        default:                      return "unknown error";
    }
}

extern "C" int rubidium_zsign_run(int argc,
                                  const char *const *argv,
                                  CRZLogCallback log,
                                  void *context) {
    if (argc <= 0 || argv == nullptr) return CRZErrorBadArguments;

    // zsign is not reentrant: getopt keeps global state and we rewrite the
    // process's stdout/stderr. Refuse rather than interleave.
    static pthread_mutex_t gate = PTHREAD_MUTEX_INITIALIZER;
    if (pthread_mutex_trylock(&gate) != 0) return CRZErrorBusy;

    int result = CRZOk;

    {
        // zsign_main takes char*const[]; copy so it may legally mutate.
        std::vector<std::string> storage;
        storage.reserve(static_cast<size_t>(argc));
        for (int i = 0; i < argc; ++i) {
            storage.emplace_back(argv[i] ? argv[i] : "");
        }

        std::vector<char *> mutableArgv;
        mutableArgv.reserve(storage.size() + 1);
        for (std::string &s : storage) mutableArgv.push_back(&s[0]);
        mutableArgv.push_back(nullptr);

        StreamRedirect redirect(log, context);
        if (!redirect.ok()) {
            pthread_mutex_unlock(&gate);
            return CRZErrorPipeSetupFailed;
        }

        // getopt_long carries state across calls; without this reset the second
        // sign in a session silently parses nothing.
        optind = 1;
#if defined(__APPLE__)
        optreset = 1;
#endif

        int rc = zsign_main(static_cast<int>(mutableArgv.size() - 1), mutableArgv.data());
        result = (rc == 0) ? CRZOk : CRZErrorSignFailed;

        // redirect's destructor restores the streams and drains the pump before
        // we return, so no output is lost.
    }

    pthread_mutex_unlock(&gate);
    return result;
}

extern "C" int rubidium_unzip(const char *archivePath,
                              const char *destinationDir,
                              CRZProgressCallback progress,
                              void *context) {
    if (!archivePath || !destinationDir) return CRZErrorBadArguments;

    unzFile archive = unzOpen64(archivePath);
    if (!archive) return CRZErrorOpenArchive;

    unz_global_info64 global;
    if (unzGetGlobalInfo64(archive, &global) != UNZ_OK) {
        unzClose(archive);
        return CRZErrorReadArchive;
    }

    std::string destination(destinationDir);
    while (destination.size() > 1 && destination.back() == '/') destination.pop_back();

    if (!makeDirectories(destination)) {
        unzClose(archive);
        return CRZErrorCreateDirectory;
    }

    // Every write below is checked against the destination's real location, so
    // a symlink planted by an earlier entry cannot redirect a later one.
    char realDestinationBuffer[PATH_MAX];
    if (!realpath(destination.c_str(), realDestinationBuffer)) {
        unzClose(archive);
        return CRZErrorCreateDirectory;
    }
    const std::string realDestination(realDestinationBuffer);

    int status = unzGoToFirstFile(archive);
    if (status != UNZ_OK) {
        unzClose(archive);
        return (global.number_entry == 0) ? CRZOk : CRZErrorReadArchive;
    }

    std::vector<char> buffer(kCopyChunk);
    ZPOS64_T processed = 0;
    int result = CRZOk;

    while (status == UNZ_OK) {
        unz_file_info64 info;
        char rawName[4096];

        if (unzGetCurrentFileInfo64(archive, &info, rawName, sizeof(rawName) - 1,
                                    nullptr, 0, nullptr, 0) != UNZ_OK) {
            result = CRZErrorReadArchive;
            break;
        }
        rawName[sizeof(rawName) - 1] = '\0';

        std::string name(rawName);
        bool isDirectory = !name.empty() && name.back() == '/';
        if (isDirectory) name.pop_back();

        if (!isSafeEntryName(name)) {
            result = CRZErrorUnsafeEntryPath;
            break;
        }

        std::string target = destination + "/" + name;
        mode_t mode = modeFromExternalAttributes(info.external_fa);

        if (isDirectory) {
            if (!makeDirectoriesWithin(destination, realDestination, name)) {
                result = CRZErrorCreateDirectory;
                break;
            }
            if (mode & 0777) chmod(target.c_str(), mode & 0777);
        } else {
            std::string relativeParent = parentDirectory(name);
            if (!relativeParent.empty() &&
                !makeDirectoriesWithin(destination, realDestination, relativeParent)) {
                result = CRZErrorCreateDirectory;
                break;
            }

            if (unzOpenCurrentFile(archive) != UNZ_OK) { result = CRZErrorReadArchive; break; }

            if (S_ISLNK(mode)) {
                // Symlink payload is the target path. Frameworks inside an IPA
                // can carry these; writing them as regular files breaks the bundle.
                std::string linkTarget;
                for (;;) {
                    int n = unzReadCurrentFile(archive, buffer.data(),
                                               static_cast<unsigned>(buffer.size()));
                    if (n < 0)  { result = CRZErrorReadArchive; break; }
                    if (n == 0) break;
                    linkTarget.append(buffer.data(), static_cast<size_t>(n));
                }
                if (result == CRZOk) {
                    if (!isSafeLinkTarget(name, linkTarget)) {
                        result = CRZErrorUnsafeEntryPath;
                    } else {
                        unlink(target.c_str());
                        if (symlink(linkTarget.c_str(), target.c_str()) != 0) {
                            result = CRZErrorWriteFile;
                        } else {
                            // The lexical check cannot see links created
                            // earlier in the archive; a link that already
                            // resolves outside is removed rather than kept.
                            struct stat linked;
                            if (stat(target.c_str(), &linked) == 0 &&
                                !resolvesInside(realDestination, target)) {
                                unlink(target.c_str());
                                result = CRZErrorUnsafeEntryPath;
                            }
                        }
                    }
                }
            } else {
                // Remove whatever is there first (a planted symlink included),
                // then create exclusively without following a link.
                unlink(target.c_str());
                int fd = open(target.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0644);
                FILE *out = (fd >= 0) ? fdopen(fd, "wb") : nullptr;
                if (!out) {
                    if (fd >= 0) close(fd);
                    unzCloseCurrentFile(archive);
                    result = CRZErrorWriteFile;
                    break;
                }
                for (;;) {
                    int n = unzReadCurrentFile(archive, buffer.data(),
                                               static_cast<unsigned>(buffer.size()));
                    if (n < 0)  { result = CRZErrorReadArchive; break; }
                    if (n == 0) break;
                    if (fwrite(buffer.data(), 1, static_cast<size_t>(n), out) != static_cast<size_t>(n)) {
                        result = CRZErrorWriteFile;
                        break;
                    }
                }
                fclose(out);

                // Executable bit is load-bearing: the app binary, every nested
                // dylib and every appex binary must stay +x to launch.
                if (result == CRZOk && (mode & 0777)) {
                    chmod(target.c_str(), mode & 0777);
                }
            }

            unzCloseCurrentFile(archive);
            if (result != CRZOk) break;
        }

        ++processed;
        if (progress && global.number_entry > 0) {
            double fraction = static_cast<double>(processed) /
                              static_cast<double>(global.number_entry);
            if (progress(fraction, name.c_str(), context) != 0) {
                result = CRZErrorCancelled;
                break;
            }
        }

        status = unzGoToNextFile(archive);
        if (status != UNZ_OK && status != UNZ_END_OF_LIST_OF_FILE) {
            result = CRZErrorReadArchive;
            break;
        }
    }

    unzClose(archive);
    return result;
}

extern "C" void rubidium_free(void *bytes) {
    free(bytes);
}

/// True if `name` is a loose file directly inside a `Payload/<x>.app/`
/// directory - not a nested framework/extension's own resources.
static bool isDirectAppBundleChild(const std::string &name, std::string &tailOut) {
    if (name.rfind("Payload/", 0) != 0 || name.size() <= 8) return false;

    std::string rest = name.substr(8);
    size_t slash = rest.find('/');
    if (slash == std::string::npos) return false;

    std::string bundle = rest.substr(0, slash);
    std::string tail = rest.substr(slash + 1);
    bool isAppBundle = bundle.size() > 4 && bundle.compare(bundle.size() - 4, 4, ".app") == 0;
    bool directChild = tail.find('/') == std::string::npos;
    if (!isAppBundle || !directChild) return false;

    tailOut = tail;
    return true;
}

extern "C" int rubidium_copy_app_icon(const char *archivePath,
                                      const char *iconBaseName,
                                      void **outBytes,
                                      size_t *outLength) {
    if (!archivePath || !iconBaseName || !outBytes || !outLength) return CRZErrorBadArguments;

    *outBytes = nullptr;
    *outLength = 0;

    unzFile archive = unzOpen64(archivePath);
    if (!archive) return CRZErrorOpenArchive;

    std::string base(iconBaseName);
    std::string best3x, best2x, bestPlain;

    int status = unzGoToFirstFile(archive);
    while (status == UNZ_OK) {
        unz_file_info64 info;
        char rawName[4096];

        if (unzGetCurrentFileInfo64(archive, &info, rawName, sizeof(rawName) - 1,
                                    nullptr, 0, nullptr, 0) != UNZ_OK) {
            break;
        }
        rawName[sizeof(rawName) - 1] = '\0';
        std::string name(rawName);

        std::string tail;
        if (isDirectAppBundleChild(name, tail) &&
            tail.size() > 4 &&
            tail.compare(tail.size() - 4, 4, ".png") == 0 &&
            tail.compare(0, base.size(), base) == 0) {
            if (tail.find("@3x") != std::string::npos)      best3x = name;
            else if (tail.find("@2x") != std::string::npos) best2x = name;
            else if (bestPlain.empty())                     bestPlain = name;
        }

        status = unzGoToNextFile(archive);
    }

    std::string chosen = !best3x.empty() ? best3x : (!best2x.empty() ? best2x : bestPlain);
    if (chosen.empty()) {
        unzClose(archive);
        return CRZErrorReadArchive;
    }

    // A second linear pass rather than unzLocateFile: everything else in this
    // file already walks the archive with unzGoToFirstFile/unzGoToNextFile,
    // so this reuses a path that is already known to work rather than
    // introducing an unexercised minizip entry point.
    int result = CRZErrorReadArchive;
    status = unzGoToFirstFile(archive);
    while (status == UNZ_OK) {
        unz_file_info64 info;
        char rawName[4096];
        if (unzGetCurrentFileInfo64(archive, &info, rawName, sizeof(rawName) - 1,
                                    nullptr, 0, nullptr, 0) != UNZ_OK) {
            break;
        }
        rawName[sizeof(rawName) - 1] = '\0';

        if (chosen == rawName) {
            if (unzOpenCurrentFile(archive) != UNZ_OK) { result = CRZErrorReadArchive; break; }

            std::string contents;
            std::vector<char> chunk(kCopyChunk);
            bool failed = false;

            for (;;) {
                int n = unzReadCurrentFile(archive, chunk.data(),
                                           static_cast<unsigned>(chunk.size()));
                if (n < 0)  { failed = true; break; }
                if (n == 0) break;
                contents.append(chunk.data(), static_cast<size_t>(n));
            }
            unzCloseCurrentFile(archive);

            if (failed || contents.empty()) {
                result = CRZErrorReadArchive;
            } else {
                void *buffer = malloc(contents.size());
                if (!buffer) {
                    result = CRZErrorReadArchive;
                } else {
                    memcpy(buffer, contents.data(), contents.size());
                    *outBytes = buffer;
                    *outLength = contents.size();
                    result = CRZOk;
                }
            }
            break;
        }

        status = unzGoToNextFile(archive);
    }

    unzClose(archive);
    return result;
}

extern "C" int rubidium_copy_app_info_plist(const char *archivePath,
                                            void **outBytes,
                                            size_t *outLength) {
    if (!archivePath || !outBytes || !outLength) return CRZErrorBadArguments;

    *outBytes = nullptr;
    *outLength = 0;

    unzFile archive = unzOpen64(archivePath);
    if (!archive) return CRZErrorOpenArchive;

    int status = unzGoToFirstFile(archive);
    int result = CRZErrorReadArchive;

    while (status == UNZ_OK) {
        unz_file_info64 info;
        char rawName[4096];

        if (unzGetCurrentFileInfo64(archive, &info, rawName, sizeof(rawName) - 1,
                                    nullptr, 0, nullptr, 0) != UNZ_OK) {
            break;
        }
        rawName[sizeof(rawName) - 1] = '\0';
        std::string name(rawName);

        // Match exactly Payload/<something>.app/Info.plist - not a nested
        // framework's or app extension's Info.plist, which would give the
        // wrong bundle ID entirely.
        bool matches = false;
        if (name.rfind("Payload/", 0) == 0 && name.size() > 8) {
            std::string rest = name.substr(8);
            size_t slash = rest.find('/');
            if (slash != std::string::npos) {
                std::string bundle = rest.substr(0, slash);
                std::string tail = rest.substr(slash + 1);
                matches = tail == "Info.plist" &&
                          bundle.size() > 4 &&
                          bundle.compare(bundle.size() - 4, 4, ".app") == 0;
            }
        }

        if (matches) {
            if (unzOpenCurrentFile(archive) != UNZ_OK) { result = CRZErrorReadArchive; break; }

            std::string contents;
            std::vector<char> chunk(kCopyChunk);
            bool failed = false;

            for (;;) {
                int n = unzReadCurrentFile(archive, chunk.data(),
                                           static_cast<unsigned>(chunk.size()));
                if (n < 0)  { failed = true; break; }
                if (n == 0) break;
                contents.append(chunk.data(), static_cast<size_t>(n));
            }
            unzCloseCurrentFile(archive);

            if (failed || contents.empty()) {
                result = CRZErrorReadArchive;
            } else {
                void *buffer = malloc(contents.size());
                if (!buffer) {
                    result = CRZErrorReadArchive;
                } else {
                    memcpy(buffer, contents.data(), contents.size());
                    *outBytes = buffer;
                    *outLength = contents.size();
                    result = CRZOk;
                }
            }
            break;
        }

        status = unzGoToNextFile(archive);
    }

    unzClose(archive);
    return result;
}

extern "C" int rubidium_zip(const char *sourceDir,
                            const char *archivePath,
                            int compressionLevel,
                            CRZProgressCallback progress,
                            void *context) {
    if (!sourceDir || !archivePath) return CRZErrorBadArguments;

    int level = compressionLevel;
    if (level < 0) level = 0;
    if (level > 9) level = 9;

    std::string root(sourceDir);
    while (root.size() > 1 && root.back() == '/') root.pop_back();

    std::vector<ZipEntry> entries;
    if (!collectEntries(root, "", entries)) return CRZErrorOpenArchive;

    zipFile archive = zipOpen64(archivePath, APPEND_STATUS_CREATE);
    if (!archive) return CRZErrorWriteArchive;

    std::vector<char> buffer(kCopyChunk);
    int result = CRZOk;
    size_t processed = 0;

    for (const ZipEntry &entry : entries) {
        zip_fileinfo info;
        memset(&info, 0, sizeof(info));
        info.external_fa = (static_cast<uLong>(entry.mode) << 16);

        std::string name = entry.relativePath;
        if (entry.isDirectory) name += "/";

        int method = (level == 0 || entry.isSymlink) ? 0 /* store */ : Z_DEFLATED;

        if (zipOpenNewFileInZip64(archive, name.c_str(), &info,
                                  nullptr, 0, nullptr, 0, nullptr,
                                  method, level,
                                  entry.size > 0xFFFFFFFFLL ? 1 : 0) != ZIP_OK) {
            result = CRZErrorWriteArchive;
            break;
        }

        if (entry.isSymlink) {
            char link[PATH_MAX];
            ssize_t n = readlink(entry.absolutePath.c_str(), link, sizeof(link));
            if (n < 0) { zipCloseFileInZip(archive); result = CRZErrorWriteArchive; break; }
            if (zipWriteInFileInZip(archive, link, static_cast<unsigned>(n)) != ZIP_OK) {
                zipCloseFileInZip(archive);
                result = CRZErrorWriteArchive;
                break;
            }
        } else if (!entry.isDirectory) {
            FILE *in = fopen(entry.absolutePath.c_str(), "rb");
            if (!in) { zipCloseFileInZip(archive); result = CRZErrorWriteArchive; break; }
            for (;;) {
                size_t n = fread(buffer.data(), 1, buffer.size(), in);
                if (n == 0) break;
                if (zipWriteInFileInZip(archive, buffer.data(), static_cast<unsigned>(n)) != ZIP_OK) {
                    result = CRZErrorWriteArchive;
                    break;
                }
            }
            fclose(in);
        }

        zipCloseFileInZip(archive);
        if (result != CRZOk) break;

        ++processed;
        if (progress && !entries.empty()) {
            double fraction = static_cast<double>(processed) /
                              static_cast<double>(entries.size());
            if (progress(fraction, entry.relativePath.c_str(), context) != 0) {
                result = CRZErrorCancelled;
                break;
            }
        }
    }

    if (zipClose(archive, nullptr) != ZIP_OK && result == CRZOk) {
        result = CRZErrorWriteArchive;
    }
    return result;
}

#pragma mark - Certificates

extern "C" int rubidium_pem_to_pkcs12(const char *certPEM,
                                      const char *keyPEM,
                                      const char *caPEM,
                                      const char *password,
                                      void **outBytes,
                                      size_t *outLength) {
    if (certPEM == nullptr || keyPEM == nullptr || password == nullptr ||
        outBytes == nullptr || outLength == nullptr) {
        return CRZErrorBadArguments;
    }

    *outBytes = nullptr;
    *outLength = 0;

    X509 *cert = nullptr;
    EVP_PKEY *pkey = nullptr;
    STACK_OF(X509) *caChain = nullptr;
    PKCS12 *p12 = nullptr;
    BIO *bio = nullptr;
    int result = CRZErrorBadPEM;

    bio = BIO_new_mem_buf(certPEM, -1);
    if (bio == nullptr) { result = CRZErrorPKCS12Failed; goto cleanup; }
    cert = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr);
    BIO_free(bio);
    bio = nullptr;
    if (cert == nullptr) goto cleanup;

    bio = BIO_new_mem_buf(keyPEM, -1);
    if (bio == nullptr) { result = CRZErrorPKCS12Failed; goto cleanup; }
    pkey = PEM_read_bio_PrivateKey(bio, nullptr, nullptr, (void *)password);
    BIO_free(bio);
    bio = nullptr;
    if (pkey == nullptr) goto cleanup;

    // A certificate that does not belong to this key would produce a p12 that
    // imports cleanly and then fails the TLS handshake with nothing to point at.
    if (!X509_check_private_key(cert, pkey)) goto cleanup;

    // Intermediates are optional but nearly always necessary in practice: a
    // leaf on its own validates on hosts that have cached the issuer and fails
    // on ones that have not.
    if (caPEM != nullptr && caPEM[0] != '\0') {
        bio = BIO_new_mem_buf(caPEM, -1);
        if (bio != nullptr) {
            caChain = sk_X509_new_null();
            if (caChain != nullptr) {
                X509 *issuer = nullptr;
                while ((issuer = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr)) != nullptr) {
                    if (!sk_X509_push(caChain, issuer)) {
                        X509_free(issuer);
                        break;
                    }
                }
                // Trailing parse failure just means the last block ended; the
                // certificates already collected are still good.
                ERR_clear_error();
            }
            BIO_free(bio);
            bio = nullptr;
        }
    }

    // 3DES rather than the OpenSSL 3 default of AES-256: SecPKCS12Import has
    // accepted this pairing for as long as it has existed, and this blob is
    // read back immediately by that exact API, so there is nothing to gain from
    // a stronger cipher and a compatibility cliff to lose.
    //
    // The integrity MAC is the other half of the same cliff: OpenSSL 3 defaults
    // it to SHA-256, which Security on iOS 17 and earlier rejects with
    // errSecAuthFailed - indistinguishable from a wrong password, and it broke
    // Fully Local on every phone that old. mac_iter -1 leaves it off so it can
    // be set explicitly, with SHA-1, which every version reads.
    p12 = PKCS12_create(password,
                        "Rubidium TLS",
                        pkey,
                        cert,
                        caChain,
                        NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
                        NID_pbe_WithSHA1And3_Key_TripleDES_CBC,
                        0, -1, 0);
    if (p12 == nullptr) { result = CRZErrorPKCS12Failed; goto cleanup; }
    if (PKCS12_set_mac(p12, password, -1, nullptr, 0, 1, EVP_sha1()) != 1) {
        result = CRZErrorPKCS12Failed;
        goto cleanup;
    }

    bio = BIO_new(BIO_s_mem());
    if (bio == nullptr) { result = CRZErrorPKCS12Failed; goto cleanup; }
    if (i2d_PKCS12_bio(bio, p12) != 1) { result = CRZErrorPKCS12Failed; goto cleanup; }

    {
        char *data = nullptr;
        long length = BIO_get_mem_data(bio, &data);
        if (length <= 0 || data == nullptr) { result = CRZErrorPKCS12Failed; goto cleanup; }

        void *buffer = malloc(static_cast<size_t>(length));
        if (buffer == nullptr) { result = CRZErrorPKCS12Failed; goto cleanup; }

        memcpy(buffer, data, static_cast<size_t>(length));
        *outBytes = buffer;
        *outLength = static_cast<size_t>(length);
        result = CRZOk;
    }

cleanup:
    if (bio != nullptr) BIO_free(bio);
    if (p12 != nullptr) PKCS12_free(p12);
    if (caChain != nullptr) sk_X509_pop_free(caChain, X509_free);
    if (pkey != nullptr) EVP_PKEY_free(pkey);
    if (cert != nullptr) X509_free(cert);
    ERR_clear_error();
    return result;
}

extern "C" int rubidium_pem_certificate_not_after(const char *certPEM,
                                                  long long *outUnixSeconds) {
    if (certPEM == nullptr || outUnixSeconds == nullptr) return CRZErrorBadArguments;
    *outUnixSeconds = 0;

    BIO *bio = BIO_new_mem_buf(certPEM, -1);
    if (bio == nullptr) return CRZErrorBadPEM;

    X509 *cert = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr);
    BIO_free(bio);
    if (cert == nullptr) { ERR_clear_error(); return CRZErrorBadPEM; }

    int result = CRZErrorBadPEM;
    struct tm expiry;
    memset(&expiry, 0, sizeof(expiry));

    if (ASN1_TIME_to_tm(X509_get0_notAfter(cert), &expiry) == 1) {
        // ASN1_TIME_to_tm yields UTC, so timegm is correct here and mktime
        // (which assumes local time) would be off by the device's offset.
        *outUnixSeconds = static_cast<long long>(timegm(&expiry));
        result = CRZOk;
    }

    X509_free(cert);
    ERR_clear_error();
    return result;
}


// -------------------------------------------------------------------------
// Local certificate authority
// -------------------------------------------------------------------------

namespace {

EVP_PKEY *makeECKey() {
    return EVP_EC_gen("P-256");
}

bool setRandomSerial(X509 *cert) {
    unsigned char bytes[16];
    if (RAND_bytes(bytes, sizeof bytes) != 1) return false;
    bytes[0] &= 0x7F;   // positive
    BIGNUM *number = BN_bin2bn(bytes, sizeof bytes, nullptr);
    if (number == nullptr) return false;
    ASN1_INTEGER *serial = X509_get_serialNumber(cert);
    bool ok = BN_to_ASN1_INTEGER(number, serial) != nullptr;
    BN_free(number);
    return ok;
}

bool setValidity(X509 *cert, int days) {
    // Backdated a day so a phone whose clock is slightly behind still accepts it.
    return X509_gmtime_adj(X509_getm_notBefore(cert), -24 * 60 * 60) != nullptr
        && X509_gmtime_adj(X509_getm_notAfter(cert), (long)days * 24 * 60 * 60) != nullptr;
}

bool addExtension(X509 *cert, X509 *issuer, int nid, const char *value) {
    X509V3_CTX ctx;
    X509V3_set_ctx_nodb(&ctx);
    X509V3_set_ctx(&ctx, issuer, cert, nullptr, nullptr, 0);
    X509_EXTENSION *extension = X509V3_EXT_conf_nid(nullptr, &ctx, nid, value);
    if (extension == nullptr) return false;
    bool ok = X509_add_ext(cert, extension, -1) == 1;
    X509_EXTENSION_free(extension);
    return ok;
}

bool setSubjectCommonName(X509 *cert, const char *commonName) {
    X509_NAME *name = X509_get_subject_name(cert);
    return X509_NAME_add_entry_by_txt(name, "CN", MBSTRING_UTF8,
                                      (const unsigned char *)commonName, -1, -1, 0) == 1;
}

char *pemOfCertificate(X509 *cert) {
    BIO *bio = BIO_new(BIO_s_mem());
    if (bio == nullptr) return nullptr;
    char *result = nullptr;
    if (PEM_write_bio_X509(bio, cert) == 1) {
        char *data = nullptr;
        long length = BIO_get_mem_data(bio, &data);
        result = (char *)malloc((size_t)length + 1);
        if (result != nullptr) { memcpy(result, data, (size_t)length); result[length] = '\0'; }
    }
    BIO_free(bio);
    return result;
}

char *pemOfKey(EVP_PKEY *key) {
    BIO *bio = BIO_new(BIO_s_mem());
    if (bio == nullptr) return nullptr;
    char *result = nullptr;
    if (PEM_write_bio_PrivateKey(bio, key, nullptr, nullptr, 0, nullptr, nullptr) == 1) {
        char *data = nullptr;
        long length = BIO_get_mem_data(bio, &data);
        result = (char *)malloc((size_t)length + 1);
        if (result != nullptr) { memcpy(result, data, (size_t)length); result[length] = '\0'; }
    }
    BIO_free(bio);
    return result;
}

X509 *readCertificate(const char *pem) {
    BIO *bio = BIO_new_mem_buf(pem, -1);
    if (bio == nullptr) return nullptr;
    X509 *cert = PEM_read_bio_X509(bio, nullptr, nullptr, nullptr);
    BIO_free(bio);
    return cert;
}

EVP_PKEY *readKey(const char *pem) {
    BIO *bio = BIO_new_mem_buf(pem, -1);
    if (bio == nullptr) return nullptr;
    EVP_PKEY *key = PEM_read_bio_PrivateKey(bio, nullptr, nullptr, nullptr);
    BIO_free(bio);
    return key;
}

} // namespace

static const char *const kLocalNameConstraints =
    "critical,"
    "permitted;DNS:localhost,"
    "permitted;DNS:local,"
    "permitted;IP:127.0.0.0/255.0.0.0,"
    "permitted;IP:10.0.0.0/255.0.0.0,"
    "permitted;IP:172.16.0.0/255.240.0.0,"
    "permitted;IP:192.168.0.0/255.255.0.0,"
    "permitted;IP:169.254.0.0/255.255.0.0,"
    "permitted;IP:100.64.0.0/255.192.0.0,"
    "permitted;IP:0:0:0:0:0:0:0:1/ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff,"
    "permitted;IP:fc00:0:0:0:0:0:0:0/fe00:0:0:0:0:0:0:0,"
    "permitted;IP:fe80:0:0:0:0:0:0:0/ffc0:0:0:0:0:0:0:0";

extern "C" int rubidium_local_ca_generate(const char *commonName,
                                          int validDays,
                                          char **outCertPEM,
                                          char **outKeyPEM) {
    if (commonName == nullptr || outCertPEM == nullptr || outKeyPEM == nullptr || validDays <= 0) {
        return CRZErrorBadArguments;
    }
    *outCertPEM = nullptr;
    *outKeyPEM = nullptr;

    int result = CRZErrorPKCS12Failed;
    EVP_PKEY *key = makeECKey();
    X509 *cert = X509_new();
    if (key == nullptr || cert == nullptr) goto cleanup;

    if (X509_set_version(cert, 2) != 1) goto cleanup;
    if (!setRandomSerial(cert) || !setValidity(cert, validDays)) goto cleanup;
    if (!setSubjectCommonName(cert, commonName)) goto cleanup;
    if (X509_set_issuer_name(cert, X509_get_subject_name(cert)) != 1) goto cleanup;
    if (X509_set_pubkey(cert, key) != 1) goto cleanup;
    if (!addExtension(cert, cert, NID_basic_constraints, "critical,CA:TRUE,pathlen:0")) goto cleanup;
    if (!addExtension(cert, cert, NID_key_usage, "critical,keyCertSign,cRLSign")) goto cleanup;
    if (!addExtension(cert, cert, NID_subject_key_identifier, "hash")) goto cleanup;
    // Limits the root to this device and local networks, so a copy of its key
    // cannot vouch for a public site: localhost, .local names, loopback, the
    // private and link-local ranges, and carrier-grade NAT.
    if (!addExtension(cert, cert, NID_name_constraints, kLocalNameConstraints)) goto cleanup;
    if (X509_sign(cert, key, EVP_sha256()) <= 0) goto cleanup;

    *outCertPEM = pemOfCertificate(cert);
    *outKeyPEM = pemOfKey(key);
    if (*outCertPEM == nullptr || *outKeyPEM == nullptr) {
        free(*outCertPEM); free(*outKeyPEM);
        *outCertPEM = nullptr; *outKeyPEM = nullptr;
        goto cleanup;
    }
    result = CRZOk;

cleanup:
    X509_free(cert);
    EVP_PKEY_free(key);
    return result;
}

extern "C" int rubidium_local_ca_issue_server(const char *rootCertPEM,
                                              const char *rootKeyPEM,
                                              const char *extraNames,
                                              int validDays,
                                              char **outCertPEM,
                                              char **outKeyPEM) {
    if (rootCertPEM == nullptr || rootKeyPEM == nullptr || outCertPEM == nullptr ||
        outKeyPEM == nullptr || validDays <= 0 || validDays > 825) {
        return CRZErrorBadArguments;
    }
    *outCertPEM = nullptr;
    *outKeyPEM = nullptr;

    int result = CRZErrorBadPEM;
    X509 *root = readCertificate(rootCertPEM);
    EVP_PKEY *rootKey = readKey(rootKeyPEM);
    EVP_PKEY *key = nullptr;
    X509 *cert = nullptr;
    std::string alternativeNames = "DNS:localhost,IP:127.0.0.1,IP:::1";
    if (root == nullptr || rootKey == nullptr) goto cleanup;
    if (!X509_check_private_key(root, rootKey)) goto cleanup;

    result = CRZErrorPKCS12Failed;
    key = makeECKey();
    cert = X509_new();
    if (key == nullptr || cert == nullptr) goto cleanup;

    if (extraNames != nullptr && extraNames[0] != '\0') {
        alternativeNames += ",";
        alternativeNames += extraNames;
    }

    if (X509_set_version(cert, 2) != 1) goto cleanup;
    if (!setRandomSerial(cert) || !setValidity(cert, validDays)) goto cleanup;
    if (!setSubjectCommonName(cert, "localhost")) goto cleanup;
    if (X509_set_issuer_name(cert, X509_get_subject_name(root)) != 1) goto cleanup;
    if (X509_set_pubkey(cert, key) != 1) goto cleanup;
    if (!addExtension(cert, root, NID_basic_constraints, "critical,CA:FALSE")) goto cleanup;
    if (!addExtension(cert, root, NID_key_usage, "critical,digitalSignature")) goto cleanup;
    if (!addExtension(cert, root, NID_ext_key_usage, "serverAuth")) goto cleanup;
    if (!addExtension(cert, root, NID_subject_alt_name, alternativeNames.c_str())) goto cleanup;
    if (!addExtension(cert, root, NID_subject_key_identifier, "hash")) goto cleanup;
    if (!addExtension(cert, root, NID_authority_key_identifier, "keyid")) goto cleanup;
    if (X509_sign(cert, rootKey, EVP_sha256()) <= 0) goto cleanup;

    *outCertPEM = pemOfCertificate(cert);
    *outKeyPEM = pemOfKey(key);
    if (*outCertPEM == nullptr || *outKeyPEM == nullptr) {
        free(*outCertPEM); free(*outKeyPEM);
        *outCertPEM = nullptr; *outKeyPEM = nullptr;
        goto cleanup;
    }
    result = CRZOk;

cleanup:
    X509_free(cert);
    X509_free(root);
    EVP_PKEY_free(key);
    EVP_PKEY_free(rootKey);
    return result;
}

extern "C" int rubidium_pem_certificate_to_der(const char *certPEM,
                                               void **outBytes,
                                               size_t *outLength) {
    if (certPEM == nullptr || outBytes == nullptr || outLength == nullptr) return CRZErrorBadArguments;
    *outBytes = nullptr;
    *outLength = 0;
    X509 *cert = readCertificate(certPEM);
    if (cert == nullptr) return CRZErrorBadPEM;
    unsigned char *der = nullptr;
    int length = i2d_X509(cert, &der);
    X509_free(cert);
    if (length <= 0 || der == nullptr) return CRZErrorBadPEM;
    void *copy = malloc((size_t)length);
    if (copy == nullptr) { OPENSSL_free(der); return CRZErrorPKCS12Failed; }
    memcpy(copy, der, (size_t)length);
    OPENSSL_free(der);
    *outBytes = copy;
    *outLength = (size_t)length;
    return CRZOk;
}
