#import <Foundation/Foundation.h>
#import "../native/ios-native/folder_copy.h"
#include <stdio.h>
#include <stdlib.h>

static void require(BOOL condition, NSString *message) {
  if (condition) return;
  fprintf(stderr, "%s\n", message.UTF8String);
  exit(1);
}

static NSURL *make_directory(NSURL *parent, NSString *name) {
  NSURL *url = [parent URLByAppendingPathComponent:name isDirectory:YES];
  require([NSFileManager.defaultManager createDirectoryAtURL:url
                                withIntermediateDirectories:NO attributes:nil error:NULL], @"create directory");
  return url;
}

static DshFolderCopyResult copy_folder(NSURL *source, NSURL *destination, DshFolderCopyBudget budget) {
  int input = open_picked_directory(source.fileSystemRepresentation);
  require(input >= 0, @"open source directory");
  int output = open(destination.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  require(output >= 0, @"open destination directory");
  DshFolderCopyResult result = copy_folder_contents(input, output, 0, &budget);
  close(output);
  close(input);
  return result;
}

int main(void) {
  @autoreleasepool {
    NSURL *root = make_directory(NSFileManager.defaultManager.temporaryDirectory, NSUUID.UUID.UUIDString);
    @try {
      NSURL *source = make_directory(root, @"source");
      NSURL *nested = make_directory(source, @"nested");
      make_directory(nested, @"empty");
      NSURL *original = [nested URLByAppendingPathComponent:@"example.txt"];
      NSData *content = [@"the selected file\n" dataUsingEncoding:NSUTF8StringEncoding];
      require([content writeToURL:original options:0 error:NULL], @"write test fixture");
      require(open_picked_directory(original.fileSystemRepresentation) < 0, @"refuse a regular file as the selected folder");
      NSURL *sourceLink = [root URLByAppendingPathComponent:@"linked-source"];
      require(symlink(source.fileSystemRepresentation, sourceLink.fileSystemRepresentation) == 0,
              @"create a symbolic link to the source directory");
      require(open_picked_directory(sourceLink.fileSystemRepresentation) < 0,
              @"refuse a symbolic link as the selected folder");
      NSString *sourceLinkWithSlash = [sourceLink.path stringByAppendingString:@"/"];
      require(open_picked_directory(sourceLinkWithSlash.UTF8String) < 0,
              @"refuse a symbolic link followed by a separator");

      DshFolderCopyBudget budget = { .bytesLeft = content.length, .entriesLeft = 3, .depthLimit = 2 };
      NSURL *success = make_directory(root, @"success");
      require(copy_folder(source, success, budget) == DshFolderCopied, @"copy nested files and empty folders");
      NSURL *copied = [success URLByAppendingPathComponent:@"nested/example.txt"];
      require([[NSData dataWithContentsOfURL:copied] isEqualToData:content], @"verify exact file bytes");
      require([[success URLByAppendingPathComponent:@"nested/empty"] checkResourceIsReachableAndReturnError:NULL],
              @"preserve an empty directory");
      require([[NSData dataWithContentsOfURL:original] isEqualToData:content], @"preserve the source");

      DshFolderCopyBudget lowBytes = budget;
      lowBytes.bytesLeft--;
      require(copy_folder(source, make_directory(root, @"too-many-bytes"), lowBytes) == DshFolderLimitExceeded,
              @"enforce byte limit");
      DshFolderCopyBudget lowEntries = budget;
      lowEntries.entriesLeft--;
      require(copy_folder(source, make_directory(root, @"too-many-entries"), lowEntries) == DshFolderLimitExceeded,
              @"enforce entry limit");
      DshFolderCopyBudget lowDepth = budget;
      lowDepth.depthLimit--;
      require(copy_folder(source, make_directory(root, @"too-deep"), lowDepth) == DshFolderLimitExceeded,
              @"enforce nesting limit");

      NSURL *unselected = [root URLByAppendingPathComponent:@"unselected.txt"];
      require([content writeToURL:unselected options:0 error:NULL], @"create an unselected file");
      NSURL *link = [source URLByAppendingPathComponent:@"outside-link"];
      require(symlink(unselected.fileSystemRepresentation, link.fileSystemRepresentation) == 0, @"create a symbolic link");
      budget.entriesLeft++;
      NSURL *rejectedLink = make_directory(root, @"rejected-link");
      require(copy_folder(source, rejectedLink, budget) == DshFolderUnsupportedItem, @"refuse symbolic links");
      require(![[rejectedLink URLByAppendingPathComponent:@"outside-link"] checkResourceIsReachableAndReturnError:NULL],
              @"avoid staging a symbolic link or its target");
      require([NSFileManager.defaultManager removeItemAtURL:link error:NULL], @"remove test symbolic link");

      NSURL *fifo = [source URLByAppendingPathComponent:@"named-pipe"];
      require(mkfifo(fifo.fileSystemRepresentation, 0600) == 0, @"create a FIFO");
      require(copy_folder(source, make_directory(root, @"rejected-fifo"), budget) == DshFolderUnsupportedItem,
              @"refuse named pipes");
      puts("Folder copy checks passed.");
    } @finally {
      [NSFileManager.defaultManager removeItemAtURL:root error:NULL];
    }
  }
  return 0;
}
