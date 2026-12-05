#ifndef DSH_FOLDER_COPY_H
#define DSH_FOLDER_COPY_H

#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

typedef enum {
  DshFolderCopied,
  DshFolderUnreadable,
  DshFolderUnwritable,
  DshFolderUnsupportedItem,
  DshFolderLimitExceeded,
} DshFolderCopyResult;

typedef struct {
  uint64_t bytesLeft;
  unsigned int entriesLeft;
  unsigned int depthLimit;
} DshFolderCopyBudget;

// Use only with the coordinated URL from the picker while its security scope is active.
// The app's normal open() rebases absolute paths into the engine's filesystem view.
static int open_picked_directory(const char *path) {
  if (path == NULL || path[0] != '/') {
    errno = EINVAL;
    return -1;
  }
  char directory[PATH_MAX];
  size_t length = strnlen(path, sizeof directory);
  if (length == sizeof directory) {
    errno = ENAMETOOLONG;
    return -1;
  }
  // A trailing separator can make the kernel treat a symlink as an intermediate component.
  while (length > 1 && path[length - 1] == '/') length--;
  memcpy(directory, path, length);
  directory[length] = '\0';

  void *system = dlopen("/usr/lib/libSystem.B.dylib", RTLD_LAZY | RTLD_NOLOAD);
  if (system == NULL) {
    errno = ENOSYS;
    return -1;
  }
  typedef int (*SystemOpen)(const char *, int, ...);
  SystemOpen open_directory = (SystemOpen)dlsym(system, "open");
  int flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC;
  int descriptor = open_directory == NULL ? -1 : open_directory(directory, flags);
  int failure = open_directory == NULL ? ENOSYS : errno;
  dlclose(system);
  if (descriptor < 0) errno = failure;
  return descriptor;
}

static DshFolderCopyResult copy_folder_file(int source, int destination, const char *name,
                                            DshFolderCopyBudget *budget) {
  struct stat info;
  if (fstat(source, &info) != 0) return DshFolderUnreadable;
  if (!S_ISREG(info.st_mode)) return DshFolderUnsupportedItem;
  if (info.st_size < 0 || (uint64_t)info.st_size > budget->bytesLeft) return DshFolderLimitExceeded;

  int output = openat(destination, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (output < 0) return DshFolderUnwritable;

  DshFolderCopyResult result = DshFolderCopied;
  uint64_t total = 0;
  char buffer[64 * 1024];
  for (;;) {
    ssize_t count = read(source, buffer, sizeof buffer);
    if (count == 0) {
      if (total != (uint64_t)info.st_size) result = DshFolderUnreadable;
      break;
    }
    if (count < 0) {
      if (errno == EINTR) continue;
      result = DshFolderUnreadable;
      break;
    }
    if ((uint64_t)count > budget->bytesLeft) {
      result = DshFolderLimitExceeded;
      break;
    }
    budget->bytesLeft -= (uint64_t)count;
    total += (uint64_t)count;
    for (ssize_t offset = 0; offset < count;) {
      ssize_t written = write(output, buffer + offset, (size_t)(count - offset));
      if (written < 0 && errno == EINTR) continue;
      if (written <= 0) {
        result = DshFolderUnwritable;
        break;
      }
      offset += written;
    }
    if (result != DshFolderCopied) break;
  }
  if (close(output) != 0 && result == DshFolderCopied) result = DshFolderUnwritable;
  return result;
}

static DshFolderCopyResult copy_folder_contents(int source, int destination, unsigned int depth,
                                                DshFolderCopyBudget *budget);

static DshFolderCopyResult copy_folder_entry(int source, int destination, const char *name,
                                             unsigned int depth, DshFolderCopyBudget *budget) {
  struct stat info;
  if (fstatat(source, name, &info, AT_SYMLINK_NOFOLLOW) != 0) return DshFolderUnreadable;
  int flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC;
  if (S_ISDIR(info.st_mode)) {
    if (depth == budget->depthLimit) return DshFolderLimitExceeded;
    flags |= O_DIRECTORY;
  } else if (!S_ISREG(info.st_mode)) {
    return DshFolderUnsupportedItem;
  }

  // Anchor subsequent lookups to this descriptor, even if a provider renames the entry.
  int input = openat(source, name, flags);
  if (input < 0) return DshFolderUnreadable;
  DshFolderCopyResult result;
  if (S_ISDIR(info.st_mode)) {
    int output = -1;
    if (mkdirat(destination, name, 0700) == 0) {
      output = openat(destination, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    }
    result = output < 0 ? DshFolderUnwritable : copy_folder_contents(input, output, depth + 1, budget);
    if (output >= 0) close(output);
  } else {
    result = copy_folder_file(input, destination, name, budget);
  }
  close(input);
  return result;
}

static DshFolderCopyResult copy_folder_contents(int source, int destination, unsigned int depth,
                                                DshFolderCopyBudget *budget) {
  int listing = dup(source);
  if (listing < 0) return DshFolderUnreadable;
  DIR *directory = fdopendir(listing);
  if (directory == NULL) {
    close(listing);
    return DshFolderUnreadable;
  }

  DshFolderCopyResult result = DshFolderCopied;
  for (;;) {
    errno = 0;
    struct dirent *entry = readdir(directory);
    if (entry == NULL) {
      if (errno != 0) result = DshFolderUnreadable;
      break;
    }
    const char *name = entry->d_name;
    if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) continue;
    if (budget->entriesLeft == 0) {
      result = DshFolderLimitExceeded;
      break;
    }
    budget->entriesLeft--;
    result = copy_folder_entry(source, destination, name, depth, budget);
    if (result != DshFolderCopied) break;
  }
  closedir(directory);
  return result;
}

#endif
