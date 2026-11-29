// Local, bounded ScreenCaptureKit evidence. This CLI never requests TCC permission.
#import <Cocoa/Cocoa.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#import <ImageIO/ImageIO.h>
#import <VideoToolbox/VideoToolbox.h>
#import <math.h>
#import <limits.h>

static NSString *const BundleID = @"local.clarity.overlay";
static void Log(NSString *event, NSDictionary *fields) {
    NSMutableDictionary *row = [fields mutableCopy]; row[@"event"] = event;
    NSData *data = [NSJSONSerialization dataWithJSONObject:row options:NSJSONWritingSortedKeys error:nil];
    if (data) { fwrite(data.bytes, 1, data.length, stdout); fputc('\n', stdout); fflush(stdout); }
}
static NSString *DescribeRect(CGRect r) { return NSStringFromRect(NSRectFromCGRect(r)); }
static void Finish(int code, NSString *status) {
    Log(@"summary", @{@"status":status, @"interpretation":@"A saved frame is capture evidence only. Inspect it against a known visible synthetic marker in Clarity; blank, missing, or black content alone does not prove exclusion. Third-party sharing remains untested."});
    exit(code);
}

@interface CaptureVerifier : NSObject <SCStreamOutput, SCStreamDelegate>
@property NSString *output;
@property NSString *mode;
@property pid_t pid;
@property SCShareableContent *content;
@property SCWindow *window;
@property CGRect bounds;
@property BOOL haveBounds;
@property CGWindowID targetWindowID;
@property BOOL evidenceInvalid;
@property BOOL currentTargetStable;
@property NSUInteger completed;
@property NSUInteger saved;
@property NSUInteger generation;
@property SCStream *stream;
@property BOOL streamFinished;
- (BOOL)recordTargetState:(NSString *)phase expectedBounds:(CGRect)expected;
- (void)enumerate;
- (void)captureNext;
- (void)recordImage:(CGImageRef)image mode:(NSString *)mode error:(NSError *)error;
- (void)finishStreamWithImage:(CGImageRef)image error:(NSError *)error;
- (void)startStreamWithFilter:(SCContentFilter *)filter configuration:(SCStreamConfiguration *)config;
@end

@implementation CaptureVerifier
- (void)armTimeout:(NSString *)phase {
    NSUInteger token = ++self.generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (token == self.generation) {
            Log(@"timeout", @{@"phase":phase, @"seconds":@12});
            Finish(2, @"inconclusive — timeout");
        }
    });
}
- (void)enumerate {
    [self armTimeout:@"enumeration"];
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *content, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            ++self.generation;
            if (!content || error) {
                Log(@"enumeration", @{@"status":@"failed", @"error":error.localizedDescription ?: @"no content"});
                Finish(2, @"inconclusive — enumeration failed");
            }
            self.content = content;
            NSMutableArray *matches = [NSMutableArray array];
            for (SCWindow *w in content.windows) {
                if (w.owningApplication.processID == self.pid && [w.owningApplication.bundleIdentifier isEqualToString:BundleID] && [w.title isEqualToString:@"Clarity"] && w.isOnScreen && !CGRectIsEmpty(w.frame)) [matches addObject:w];
            }
            Log(@"enumeration", @{@"status":@"completed", @"windowCount":@(content.windows.count), @"displayCount":@(content.displays.count), @"exactClarityMatches":@(matches.count), @"pid":@(self.pid), @"bundleID":BundleID});
            if (matches.count > 1) Finish(2, @"inconclusive — ambiguous Clarity windows");
            self.window = matches.firstObject;
            if (self.window) {
                self.bounds = self.window.frame; self.haveBounds = YES; self.targetWindowID = self.window.windowID;
                Log(@"target", @{@"source":@"SCWindow", @"windowID":@(self.window.windowID), @"title":self.window.title, @"bounds":DescribeRect(self.bounds)});
            } else {
                // Metadata only; never use legacy CGWindow image APIs as screenshot evidence.
                NSArray *metadata = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
                NSMutableArray *candidates = [NSMutableArray array];
                for (NSDictionary *row in metadata) {
                    if ([row[(id)kCGWindowOwnerPID] intValue] == self.pid && [row[(id)kCGWindowName] isEqual:@"Clarity"]) [candidates addObject:row];
                }
                if (candidates.count == 1) {
                    NSDictionary *row = candidates.firstObject;
                    CGRect bounds;
                    if (row[(id)kCGWindowBounds] && CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)row[(id)kCGWindowBounds], &bounds) && !CGRectIsEmpty(bounds)) {
                        self.bounds = bounds; self.haveBounds = YES; self.targetWindowID = [row[(id)kCGWindowNumber] unsignedIntValue];
                        Log(@"target", @{@"source":@"CGWindow metadata only", @"windowID":row[(id)kCGWindowNumber], @"bounds":DescribeRect(bounds)});
                    }
                }
                Log(@"window-match", @{@"status":@"inconclusive — exact Clarity SCWindow absent", @"metadataBoundsAvailable":@(self.haveBounds)});
            }
            [self captureNext];
        });
    }];
}
- (BOOL)recordTargetState:(NSString *)phase expectedBounds:(CGRect)expected {
    // Metadata only: inspect this exact window rather than taking another screenshot.
    NSArray *rows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID));
    NSDictionary *match = nil;
    for (NSDictionary *row in rows) {
        if ([row[(id)kCGWindowOwnerPID] intValue] == self.pid &&
            [row[(id)kCGWindowNumber] unsignedIntValue] == self.targetWindowID &&
            [row[(id)kCGWindowName] isEqual:@"Clarity"]) { match = row; break; }
    }
    CGRect actual = CGRectZero;
    BOOL onScreen = match && match[(id)kCGWindowBounds] &&
        CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)match[(id)kCGWindowBounds], &actual) && !CGRectIsEmpty(actual);
    BOOL frameMatches = onScreen && CGRectEqualToRect(actual, expected);
    if (!frameMatches) { self.currentTargetStable = NO; self.evidenceInvalid = YES; }
    Log(@"target-state", @{@"phase":phase, @"pid":@(self.pid), @"windowID":@(self.targetWindowID), @"title":@"Clarity", @"source":@"CGWindow metadata onScreenOnly", @"targetOnScreen":@(onScreen), @"expectedFrameMatches":@(frameMatches), @"expectedBounds":DescribeRect(expected), @"actualBounds":onScreen ? DescribeRect(actual) : @"unavailable", @"interpretation":frameMatches ? @"target visible at expected frame at this observation" : @"inconclusive — target hidden, moved, resized, collapsed, or metadata unavailable; not evidence of capture protection"});
    return frameMatches;
}
- (void)recordImage:(CGImageRef)image mode:(NSString *)mode error:(NSError *)error {
    [self recordTargetState:[mode stringByAppendingString:@" after frame delivery / stream stop, before save"] expectedBounds:self.bounds];
            if (!image || error) {
                Log(@"capture", @{@"mode":mode, @"status":@"failed — inconclusive", @"error":error.localizedDescription ?: @"no image"});
            } else {
                NSString *path = [self.output stringByAppendingPathComponent:[mode stringByAppendingString:@".png"]];
                // Do not overwrite previous evidence.
                if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
                    Log(@"capture", @{@"mode":mode, @"status":@"not saved — output already exists", @"path":path});
                } else {
                    CGImageDestinationRef destination = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.png"), 1, NULL);
                    BOOL wrote = NO;
                    if (destination) { CGImageDestinationAddImage(destination, image, NULL); wrote = CGImageDestinationFinalize(destination); CFRelease(destination); }
                    if (wrote) ++self.saved;
                    Log(@"capture", @{@"mode":mode, @"status":wrote ? @"frame saved" : @"write failed", @"path":path, @"width":@(CGImageGetWidth(image)), @"height":@(CGImageGetHeight(image)), @"targetStableAtChecks":@(self.currentTargetStable), @"observation":self.currentTargetStable ? @"pending visual inspection against visible synthetic marker; saved image does not establish protection" : @"inconclusive — target changed visibility/frame during capture; this frame cannot establish capture protection"});
                }
            }
}
- (void)captureNext {
    NSArray *modes = [self.mode isEqual:@"both"] ? @[@"window", @"display-region", @"stream-display-region"] : @[self.mode];
    if (self.completed == modes.count) Finish(self.saved == modes.count && !self.evidenceInvalid ? 0 : 2, self.evidenceInvalid ? @"inconclusive — target visibility/frame changed or metadata unavailable" : (self.saved == modes.count ? @"frames saved — visual observation required" : @"inconclusive — one or more paths unavailable"));
    NSString *mode = modes[self.completed];
    SCContentFilter *filter;
    CGRect source = CGRectZero;
    double scale = 1;
    if ([mode isEqual:@"window"]) {
        if (!self.window) { Log(@"capture", @{@"mode":mode, @"status":@"not tested — exact SCWindow absent"}); ++self.completed; [self captureNext]; return; }
        filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:self.window];
        scale = filter.pointPixelScale;
        source = CGRectMake(0, 0, self.window.frame.size.width, self.window.frame.size.height);
    } else {
        if (!self.haveBounds) { Log(@"capture", @{@"mode":mode, @"status":@"not tested — no verified app rectangle"}); ++self.completed; [self captureNext]; return; }
        SCDisplay *selected = nil;
        CGFloat bestArea = 0;
        CGRect intersection = CGRectZero;
        for (SCDisplay *display in self.content.displays) {
            CGRect crop = CGRectIntersection(self.bounds, display.frame);
            CGFloat area = CGRectIsNull(crop) ? 0 : crop.size.width * crop.size.height;
            if (area > bestArea) { selected = display; intersection = crop; bestArea = area; }
        }
        if (!selected) { Log(@"capture", @{@"mode":mode, @"status":@"not tested — app rectangle outside enumerated displays"}); ++self.completed; [self captureNext]; return; }
        filter = [[SCContentFilter alloc] initWithDisplay:selected excludingWindows:@[]];
        scale = filter.pointPixelScale;
        // SCWindow/SCDisplay frames share top-left global coordinates. sourceRect is display-local points.
        source = CGRectOffset(intersection, -selected.frame.origin.x, -selected.frame.origin.y);
        Log(@"display-crop", @{@"displayID":@(selected.displayID), @"displayFrame":DescribeRect(selected.frame), @"globalAppIntersection":DescribeRect(intersection), @"sourceRect":DescribeRect(source), @"exclusions":@0, @"partialWindow":@(!CGRectEqualToRect(intersection, self.bounds))});
    }
    if (!isfinite(scale) || scale <= 0 || CGRectIsEmpty(source)) Finish(2, @"inconclusive — invalid capture geometry");
    SCStreamConfiguration *config = [SCStreamConfiguration new];
    config.sourceRect = source;
    config.width = (size_t)ceil(source.size.width * scale);
    config.height = (size_t)ceil(source.size.height * scale);
    config.showsCursor = NO; config.capturesAudio = NO;
    config.ignoreShadowsSingleWindow = YES;
    // sourceRect bounds capture before delivery; no full-display image is retained or written.
    self.currentTargetStable = YES;
    if (![self recordTargetState:[mode stringByAppendingString:@" immediately before capture-start"] expectedBounds:self.bounds]) {
        Log(@"capture", @{@"mode":mode, @"status":@"not tested — target no longer at verified visible app rectangle"});
        ++self.completed; [self captureNext]; return;
    }
    Log(@"capture-start", @{@"mode":mode, @"api":[mode isEqual:@"stream-display-region"] ? @"SCStream single complete frame" : @"SCScreenshotManager.captureImageWithFilter", @"sourceRect":DescribeRect(source), @"pointPixelScale":@(scale), @"width":@(config.width), @"height":@(config.height)});
    if ([mode isEqual:@"stream-display-region"]) {
        [self startStreamWithFilter:filter configuration:config]; return;
    }
    [self armTimeout:mode];
    [SCScreenshotManager captureImageWithFilter:filter configuration:config completionHandler:^(CGImageRef image, NSError *error) {
        if (image) CGImageRetain(image);
        dispatch_async(dispatch_get_main_queue(), ^{
            ++self.generation;
            [self recordImage:image mode:mode error:error];
            if (image) CGImageRelease(image);
            ++self.completed; [self captureNext];
        });
    }];
}
- (void)startStreamWithFilter:(SCContentFilter *)filter configuration:(SCStreamConfiguration *)config {
    self.streamFinished = NO;
    config.queueDepth = 3;
    self.stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:self];
    NSError *error = nil;
    if (![self.stream addStreamOutput:self type:SCStreamOutputTypeScreen sampleHandlerQueue:dispatch_get_main_queue() error:&error]) {
        self.stream = nil;
        [self recordImage:NULL mode:@"stream-display-region" error:error];
        ++self.completed; [self captureNext]; return;
    }
    NSUInteger token = ++self.generation;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (token == self.generation && !self.streamFinished) {
            Log(@"timeout", @{@"phase":@"SCStream complete frame", @"seconds":@5});
            [self finishStreamWithImage:NULL error:[NSError errorWithDomain:@"ClarityCaptureVerifier" code:1 userInfo:@{NSLocalizedDescriptionKey:@"No complete frame within five seconds"}]];
        }
    });
    [self.stream startCaptureWithCompletionHandler:^(NSError *startError) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.streamFinished) return;
            Log(@"stream-start", @{@"status":startError ? @"failed" : @"started", @"error":startError.localizedDescription ?: @"none"});
            if (startError) [self finishStreamWithImage:NULL error:startError];
        });
    }];
}
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer ofType:(SCStreamOutputType)type {
    if (stream != self.stream || self.streamFinished || type != SCStreamOutputTypeScreen || !CMSampleBufferIsValid(sampleBuffer)) return;
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, NO);
    NSDictionary *info = attachments && CFArrayGetCount(attachments) ? (__bridge NSDictionary *)CFArrayGetValueAtIndex(attachments, 0) : nil;
    NSNumber *status = info[SCStreamFrameInfoStatus];
    if (!status || status.integerValue != SCFrameStatusComplete) return;
    CVImageBufferRef buffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    CGImageRef image = NULL;
    OSStatus result = buffer ? VTCreateCGImageFromCVPixelBuffer(buffer, NULL, &image) : -1;
    Log(@"stream-frame", @{@"status":@"complete", @"conversionStatus":@(result)});
    NSError *error = result == noErr && image ? nil : [NSError errorWithDomain:NSOSStatusErrorDomain code:result userInfo:@{NSLocalizedDescriptionKey:@"Could not convert complete SCStream frame"}];
    [self finishStreamWithImage:image error:error];
    if (image) CGImageRelease(image);
}
- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (stream == self.stream && !self.streamFinished) [self finishStreamWithImage:NULL error:error];
    });
}
- (void)finishStreamWithImage:(CGImageRef)image error:(NSError *)error {
    if (self.streamFinished) return;
    self.streamFinished = YES;
    NSUInteger token = ++self.generation;
    SCStream *stream = self.stream;
    if (image) CGImageRetain(image);
    // Stop capture as soon as the first complete frame (or failure) arrives, before saving it.
    [stream stopCaptureWithCompletionHandler:^(NSError *stopError) {
        dispatch_async(dispatch_get_main_queue(), ^{
            ++self.generation;
            NSError *removeError = nil;
            BOOL removed = [stream removeStreamOutput:self type:SCStreamOutputTypeScreen error:&removeError];
            self.stream = nil;
            Log(@"stream-stop", @{@"status":stopError ? @"stop reported error" : @"stopped", @"error":stopError.localizedDescription ?: @"none", @"outputRemoved":@(removed), @"removeError":removeError.localizedDescription ?: @"none"});
            [self recordImage:image mode:@"stream-display-region" error:error];
            if (image) CGImageRelease(image);
            ++self.completed; [self captureNext];
        });
    }];
    // A stuck system stop must not keep capture running indefinitely in this CLI process.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self.generation == token) {
            Log(@"timeout", @{@"phase":@"SCStream stop", @"seconds":@2});
            Finish(2, @"inconclusive — stream stop timeout; terminating capture process");
        }
    });
}

@end

int main(int argc, const char *argv[]) { @autoreleasepool {
    CaptureVerifier *verifier = [CaptureVerifier new]; verifier.mode = @"both";
    for (int i=1; i<argc; i++) {
        NSString *arg = @(argv[i]);
        if ([arg isEqual:@"--help"]) {
            puts("Usage: capture-verifier --output-dir ABSOLUTE_DIRECTORY [--mode both|window|display-region|stream-display-region] [--pid PID]\nboth runs all three paths. First make a synthetic marker visible in Clarity. No permission prompt is requested. Outputs bounded PNGs and JSON lines. Exit 0 = requested frames saved, NOT proof of exclusion; 2 = not tested/inconclusive; 64 = usage. Existing PNGs are never overwritten."); return 0;
        }
        if (i+1 >= argc) return 64;
        NSString *value = @(argv[++i]);
        if ([arg isEqual:@"--output-dir"]) verifier.output = value;
        else if ([arg isEqual:@"--mode"]) verifier.mode = value;
        else if ([arg isEqual:@"--pid"]) {
            NSScanner *scanner = [NSScanner scannerWithString:value]; long long pid = 0;
            if (![scanner scanLongLong:&pid] || !scanner.isAtEnd || pid <= 0 || pid > INT_MAX) return 64;
            verifier.pid = (pid_t)pid;
        } else return 64;
    }
    if (!verifier.output.isAbsolutePath || ![@[@"both", @"window", @"display-region", @"stream-display-region"] containsObject:verifier.mode]) return 64;
    BOOL permission = CGPreflightScreenCaptureAccess();
    Log(@"preflight", @{@"os":NSProcessInfo.processInfo.operatingSystemVersionString, @"permission":@(permission), @"permissionRequested":@NO, @"api":@"ScreenCaptureKit / SCScreenshotManager / SCStream", @"mode":verifier.mode});
    if (!permission) Finish(2, @"not tested — permission unavailable");
    if (@available(macOS 14.0, *)) {} else Finish(2, @"not tested — SCScreenshotManager requires macOS 14");
    NSApplicationLoad();
    NSArray *apps = [NSRunningApplication runningApplicationsWithBundleIdentifier:BundleID];
    NSMutableArray *matches = [NSMutableArray array];
    for (NSRunningApplication *app in apps) if (!verifier.pid || app.processIdentifier == verifier.pid) [matches addObject:app];
    if (matches.count != 1) { Log(@"application-match", @{@"bundleID":BundleID, @"matches":@(matches.count)}); Finish(2, @"inconclusive — exact running Clarity app not uniquely identified"); }
    verifier.pid = [matches.firstObject processIdentifier];
    NSError *error;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:verifier.output withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:&error]) { Log(@"output", @{@"error":error.localizedDescription}); return 2; }
    // Keep verifier alive for async callbacks and run main queue without an app/event-loop dependency.
    [verifier enumerate];
    dispatch_main();
} }
