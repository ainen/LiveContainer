#import <Foundation/Foundation.h>
#import "unarchive.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 3) { return 2; }
        NSString *file = [NSString stringWithUTF8String:argv[1]];
        NSString *destination = [NSString stringWithUTF8String:argv[2]];
        NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
        return extract(file, destination, progress);
    }
}
