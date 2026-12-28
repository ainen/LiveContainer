#import "unarchive.h"

#include <limits.h>
#include <stdlib.h>
#include "archive.h"
#include "archive_entry.h"

#ifndef LC_MAXIMUM_EXPANDED_IPA_BYTES
#define LC_MAXIMUM_EXPANDED_IPA_BYTES (16LL * 1024 * 1024 * 1024)
#endif
static const la_int64_t kMaximumExpandedIPABytes = LC_MAXIMUM_EXPANDED_IPA_BYTES;
static const NSUInteger kMaximumIPAEntries = 100000;

// Validate the original relative ZIP name before giving libarchive a destination.
static NSString *safeRelativePath(struct archive_entry *entry) {
    const char *name = archive_entry_pathname_utf8(entry);
    if (name == NULL) {
        name = archive_entry_pathname(entry);
    }
    if (name == NULL) {
        return nil;
    }
    NSString *path = [NSString stringWithUTF8String:name];
    if (path.length == 0 || path.length > 4096 || [path hasPrefix:@"/"] ||
        [path containsString:@"\\"] || [path containsString:@":"]) {
        return nil;
    }
    if ([path hasSuffix:@"/"] && archive_entry_filetype(entry) == AE_IFDIR) {
        path = [path substringToIndex:path.length - 1];
    }
    for (NSString *part in [path componentsSeparatedByString:@"/"]) {
        if (part.length == 0 || [part isEqualToString:@"."] || [part isEqualToString:@".."]) {
            return nil;
        }
    }
    return path;
}

static BOOL copyIPAData(struct archive *reader, struct archive *writer,
                        la_int64_t declaredSize, NSProgress *progress) {
    la_int64_t written = 0;
    while (YES) {
        const void *bytes;
        size_t count;
        la_int64_t offset;
        int result = archive_read_data_block(reader, &bytes, &count, &offset);
        if (result == ARCHIVE_EOF) {
            return written == declaredSize;
        }
        if (result != ARCHIVE_OK || offset != written ||
            count > (uint64_t)(declaredSize - written)) {
            return NO;
        }
        if (archive_write_data_block(writer, bytes, count, offset) != ARCHIVE_OK) {
            return NO;
        }
        written += (la_int64_t)count;
        progress.completedUnitCount += (la_int64_t)count;
    }
}

static int processIPA(NSString *file, NSString *destination, NSProgress *progress) {
    struct archive *reader = archive_read_new();
    if (!reader) { return 1; }
    struct archive *writer = NULL;
    int result = 1;
    la_int64_t total = 0;
    NSUInteger count = 0;
    NSMutableSet<NSString *> *seen = [[NSMutableSet alloc] init];

    if (archive_read_support_filter_none(reader) != ARCHIVE_OK ||
        archive_read_support_format_zip_seekable(reader) != ARCHIVE_OK ||
        archive_read_open_filename(reader, file.fileSystemRepresentation, 65536) != ARCHIVE_OK) {
        goto finish;
    }
    if (destination) {
        writer = archive_write_disk_new();
        if (!writer || archive_write_disk_set_options(writer, ARCHIVE_EXTRACT_PERM |
                                                       ARCHIVE_EXTRACT_NO_OVERWRITE |
                                                       ARCHIVE_EXTRACT_SECURE_SYMLINKS |
                                                       ARCHIVE_EXTRACT_SECURE_NODOTDOT) != ARCHIVE_OK) {
            goto finish;
        }
    }

    struct archive_entry *entry = NULL;
    int status;
    while ((status = archive_read_next_header(reader, &entry)) == ARCHIVE_OK) {
        @autoreleasepool {
            if (++count > kMaximumIPAEntries) { goto finish; }
            mode_t type = archive_entry_filetype(entry);
            if ((type != AE_IFDIR && type != AE_IFREG) ||
                archive_entry_symlink(entry) != NULL || archive_entry_hardlink(entry) != NULL ||
                archive_entry_is_encrypted(entry) != 0 || !archive_entry_size_is_set(entry)) {
                goto finish;
            }
            NSString *relative = safeRelativePath(entry);
            if (!relative) { goto finish; }
            NSString *key = relative.precomposedStringWithCanonicalMapping.lowercaseString;
            if ([seen containsObject:key]) { goto finish; }
            [seen addObject:key];

            la_int64_t size = archive_entry_size(entry);
            if (size < 0 || size > kMaximumExpandedIPABytes - total ||
                (type == AE_IFDIR && size != 0)) {
                goto finish;
            }
            total += size;
            if (!writer) {
                if (archive_read_data_skip(reader) != ARCHIVE_OK) { goto finish; }
                continue;
            }

            NSString *output = [destination stringByAppendingPathComponent:relative];
            archive_entry_set_pathname(entry, output.fileSystemRepresentation);
            // Keep executable bits needed by the IPA; never restore special permissions,
            // owners, ACLs, extended attributes, or file flags from the archive.
            mode_t mode = archive_entry_perm(entry);
            archive_entry_set_perm(entry, type == AE_IFDIR ? 0755 : (0644 | (mode & 0111)));
            if (archive_write_header(writer, entry) != ARCHIVE_OK ||
                !copyIPAData(reader, writer, size, progress) ||
                archive_write_finish_entry(writer) != ARCHIVE_OK) {
                goto finish;
            }
        }
    }

    if (status == ARCHIVE_EOF && count > 0) {
        if (!writer) { progress.totalUnitCount = total > 0 ? total : 1; }
        result = 0;
    }

finish:
    if (archive_read_free(reader) != ARCHIVE_OK) { result = 1; }
    if (writer && archive_write_free(writer) != ARCHIVE_OK) { result = 1; }
    return result;
}

int extract(NSString *fileToExtract, NSString *extractionPath, NSProgress *progress) {
    // Resolve the trusted staging root, not any archive-controlled path.
    char resolved[PATH_MAX];
    if (!realpath(extractionPath.fileSystemRepresentation, resolved)) { return 1; }
    NSString *root = [[NSFileManager defaultManager] stringWithFileSystemRepresentation:resolved
                                                                                length:strlen(resolved)];
    if (processIPA(fileToExtract, nil, progress) != 0) { return 1; }
    return processIPA(fileToExtract, root, progress);
}
