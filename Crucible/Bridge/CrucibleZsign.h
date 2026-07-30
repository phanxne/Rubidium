//
//  CrucibleZsign.h
//  Crucible
//
//  C interface over zsign (github.com/zhlynn/zsign, MIT).
//
//  zsign exposes no library API - only main(). This bridge compiles zsign.cpp
//  with -Dmain=zsign_main (see project.yml) and re-enters it, capturing
//  everything it writes to stdout/stderr so the UI can surface real signing
//  errors verbatim instead of a generic failure.
//
//  Also provides the archive primitives the signing pipeline needs, built on
//  the minizip that zsign already vendors, so we take on no extra dependency.
//

#ifndef CRUCIBLE_ZSIGN_H
#define CRUCIBLE_ZSIGN_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#pragma mark - Result codes

typedef enum {
    CRZOk                    =  0,
    CRZErrorSignFailed       = -1,   ///< zsign itself returned failure; read the log.
    CRZErrorBadArguments     = -2,
    CRZErrorPipeSetupFailed  = -3,
    CRZErrorOpenArchive      = -4,
    CRZErrorReadArchive      = -5,
    CRZErrorWriteArchive     = -6,
    CRZErrorCreateDirectory  = -7,
    CRZErrorWriteFile        = -8,
    CRZErrorUnsafeEntryPath  = -9,   ///< Zip-slip: entry tried to escape the destination.
    CRZErrorCancelled        = -10,
    CRZErrorBusy             = -11   ///< Another signing operation is already running.
} CRZResult;

/// Human-readable name for a CRZResult. Never NULL.
const char *crucible_zsign_error_string(int code);

#pragma mark - Callbacks

/// Receives one line of zsign output (trailing newline stripped).
/// Invoked on a dedicated reader thread - never on the calling thread.
typedef void (*CRZLogCallback)(const char *line, void *context);

/// Archive progress. `fraction` is 0.0-1.0, `entry` is the current path.
/// Return 0 to continue, non-zero to cancel the operation.
typedef int (*CRZProgressCallback)(double fraction, const char *entry, void *context);

#pragma mark - Signing

/**
 Runs zsign with the given argv.

 `argv[0]` must be present (conventionally "zsign"); the remaining entries are
 zsign's own flags. Arguments are copied before use, so the caller may free them
 on return.

 Serialized process-wide: zsign relies on getopt state and this function
 redirects the process's stdout/stderr, neither of which is reentrant. A second
 concurrent call returns CRZErrorBusy rather than corrupting the first.

 Blocking, and slow (seconds to minutes). Call it off the main thread and off
 the Swift cooperative pool.

 @return CRZOk on success, CRZErrorSignFailed if zsign reported failure, or a
         CRZResult describing a setup failure.
 */
int crucible_zsign_run(int argc,
                       const char *const *argv,
                       CRZLogCallback log,
                       void *context);

#pragma mark - Archives

/**
 Extracts a zip archive.

 Preserves Unix permission bits and symlinks, both of which matter for .app
 bundles: the main executable and every nested dylib must stay +x or the signed
 result will not launch.

 Rejects entries whose resolved path would escape `destinationDir` (zip slip).
 IPAs come from untrusted repositories, so this check is load-bearing.
 */
int crucible_unzip(const char *archivePath,
                   const char *destinationDir,
                   CRZProgressCallback progress,
                   void *context);

/**
 Recursively zips `sourceDir` into `archivePath`.

 `compressionLevel` is 0-9 (0 = store). Permission bits and symlinks are written
 back into the archive so a round-trip through unzip/zip is lossless.

 The contents of `sourceDir` become the archive root - to produce a valid IPA,
 pass the directory that *contains* Payload/, not Payload/ itself.
 */
int crucible_zip(const char *sourceDir,
                 const char *archivePath,
                 int compressionLevel,
                 CRZProgressCallback progress,
                 void *context);

/**
 Reads just `Payload/<name>.app/Info.plist` out of an IPA.

 Used to show an imported app's real name, bundle ID and version without
 extracting the whole archive - which for a 500MB IPA would be an absurd cost
 for four strings.

 On success `*outBytes` holds a malloc'd buffer the caller must release with
 `crucible_free`, and `*outLength` its size.
 */
int crucible_copy_app_info_plist(const char *archivePath,
                                 void **outBytes,
                                 size_t *outLength);

/**
 Reads an app icon PNG out of an IPA's `Payload/<name>.app/` directory.

 `iconBaseName` is the icon's base filename with no extension or scale suffix
 (e.g. "AppIcon60x60", read out of Info.plist's CFBundleIconFiles by the
 caller) - this looks for `<iconBaseName>@3x.png`, then `@2x`, then the bare
 name, and returns whichever is found first. Only files directly inside the
 app bundle are considered, not a nested framework's or extension's.

 Fails with CRZErrorReadArchive if the app has no matching loose PNG - which
 is expected and not a bug for apps that pack their icon into an asset
 catalog (Assets.car) instead; the caller falls back to a placeholder.

 On success `*outBytes` holds a malloc'd buffer the caller must release with
 `crucible_free`, and `*outLength` its size.
 */
int crucible_copy_app_icon(const char *archivePath,
                           const char *iconBaseName,
                           void **outBytes,
                           size_t *outLength);

void crucible_free(void *bytes);

#ifdef __cplusplus
}
#endif

#endif /* CRUCIBLE_ZSIGN_H */
