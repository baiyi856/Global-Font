#import "FontDocumentPicker.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *const FontImportStagingDirName = @"FontImportStaging";
static NSMutableSet<FontDocumentPicker *> *sActivePickers = nil;

@interface FontDocumentPicker ()
@property (nonatomic, copy, nullable) void (^completion)(NSArray<NSURL *> *, NSError * _Nullable);
@property (nonatomic, assign) BOOL multiple;
@property (nonatomic, assign) BOOL finished;
@end

@implementation FontDocumentPicker

+ (NSMutableSet<FontDocumentPicker *> *)activePickers {
    if (!sActivePickers) {
        sActivePickers = [NSMutableSet set];
    }
    return sActivePickers;
}

+ (nullable UIViewController *)topMostViewController {
    UIWindow *keyWindow = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        if (windowScene.activationState != UISceneActivationStateForegroundActive &&
            windowScene.activationState != UISceneActivationStateForegroundInactive) {
            continue;
        }
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow) {
                keyWindow = window;
                break;
            }
            if (!keyWindow && !window.isHidden) {
                keyWindow = window;
            }
        }
        if (keyWindow) break;
    }

    UIViewController *top = keyWindow.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) {
        top = top.presentedViewController;
    }
    return top;
}

+ (void)presentWithMultipleSelection:(BOOL)multiple
                          completion:(void (^)(NSArray<NSURL *> *urls, NSError * _Nullable error))completion {
    UIViewController *presenter = [self topMostViewController];
    if (!presenter) {
        NSError *error = [NSError errorWithDomain:@"FontDocumentPicker" code:2
                                         userInfo:@{NSLocalizedDescriptionKey: @"无法打开文件选择器，请重试。"}];
        if (completion) completion(@[], error);
        return;
    }

    FontDocumentPicker *handler = [[FontDocumentPicker alloc] init];
    handler.multiple = multiple;
    handler.completion = completion;
    [[self activePickers] addObject:handler];

    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
    picker.allowsMultipleSelection = multiple;
    picker.shouldShowFileExtensions = YES;
    picker.delegate = handler;
    picker.presentationController.delegate = handler;

    [presenter presentViewController:picker animated:YES completion:nil];
}

+ (nullable NSURL *)stageFileURL:(NSURL *)url error:(NSError * _Nullable * _Nullable)error {
    if (!url || !url.isFileURL) {
        if (error) {
            *error = [NSError errorWithDomain:@"FontDocumentPicker" code:3
                                     userInfo:@{NSLocalizedDescriptionKey: @"无效的文件路径。"}];
        }
        return nil;
    }

    NSString *stagingRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:FontImportStagingDirName];
    NSString *resolvedStaging = [stagingRoot stringByResolvingSymlinksInPath];
    NSString *resolvedSource = [url.path stringByResolvingSymlinksInPath];
    if ([resolvedSource hasPrefix:resolvedStaging]) {
        return url;
    }

    NSString *uniqueDir = [stagingRoot stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSError *dirError = nil;
    if (![fm createDirectoryAtPath:uniqueDir withIntermediateDirectories:YES attributes:nil error:&dirError]) {
        if (error) *error = dirError;
        return nil;
    }

    NSString *filename = url.lastPathComponent.length > 0 ? url.lastPathComponent : @"font.ttf";
    NSURL *destURL = [NSURL fileURLWithPath:[uniqueDir stringByAppendingPathComponent:filename]];

    BOOL accessed = [url startAccessingSecurityScopedResource];
    __block NSError *copyError = nil;
    __block BOOL copied = NO;

    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    NSError *coordError = nil;
    [coordinator coordinateReadingItemAtURL:url
                                    options:NSFileCoordinatorReadingWithoutChanges
                                      error:&coordError
                                 byAccessor:^(NSURL *newURL) {
        NSError *localErr = nil;
        if ([fm copyItemAtURL:newURL toURL:destURL error:&localErr]) {
            copied = YES;
        } else {
            copyError = localErr;
        }
    }];

    if (!copied) {
        NSError *fallbackErr = nil;
        [fm removeItemAtURL:destURL error:nil];
        if ([fm copyItemAtURL:url toURL:destURL error:&fallbackErr]) {
            copied = YES;
            copyError = nil;
        } else if (!copyError) {
            copyError = fallbackErr ?: coordError;
        }
    }

    if (accessed) {
        [url stopAccessingSecurityScopedResource];
    }

    if (!copied) {
        [fm removeItemAtPath:uniqueDir error:nil];
        if (error) {
            *error = copyError ?: [NSError errorWithDomain:@"FontDocumentPicker" code:4
                                                  userInfo:@{NSLocalizedDescriptionKey: @"无法读取所选文件，请将文件保存到「文件」App 的「我的 iPhone」后再试。"}];
        }
        return nil;
    }

    return destURL;
}

+ (void)cleanupStagedURLs:(NSArray<NSURL *> *)urls {
    NSString *stagingRoot = [[NSTemporaryDirectory() stringByAppendingPathComponent:FontImportStagingDirName]
        stringByResolvingSymlinksInPath];
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSURL *url in urls) {
        NSString *parent = [url.URLByDeletingLastPathComponent.path stringByResolvingSymlinksInPath];
        if ([parent hasPrefix:stagingRoot] && ![parent isEqualToString:stagingRoot]) {
            [fm removeItemAtPath:parent error:nil];
        }
    }
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSArray<NSString *> *extensions = self.multiple ? @[@"ttf", @"ttc", @"otf"] : @[@"ttf", @"ttc"];
    NSMutableArray<NSURL *> *staged = [NSMutableArray arrayWithCapacity:urls.count];

    for (NSURL *url in urls) {
        if (![extensions containsObject:url.pathExtension.lowercaseString]) {
            [FontDocumentPicker cleanupStagedURLs:staged];
            NSString *formats = self.multiple ? @"TTF、TTC 或 OTF" : @"TTF 或 TTC";
            NSString *message = [NSString stringWithFormat:@"“%@”格式不支持，请选择 %@ 文件。", url.lastPathComponent, formats];
            NSError *error = [NSError errorWithDomain:@"FontDocumentPicker" code:1
                                             userInfo:@{NSLocalizedDescriptionKey: message}];
            [self finishWithURLs:@[] error:error];
            return;
        }

        NSError *stageError = nil;
        NSURL *localURL = [FontDocumentPicker stageFileURL:url error:&stageError];
        if (!localURL) {
            [FontDocumentPicker cleanupStagedURLs:staged];
            [self finishWithURLs:@[] error:stageError];
            return;
        }
        [staged addObject:localURL];
    }

    [self finishWithURLs:staged error:nil];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    [self finishWithURLs:@[] error:nil];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    [self finishWithURLs:@[] error:nil];
}

- (void)finishWithURLs:(NSArray<NSURL *> *)urls error:(NSError * _Nullable)error {
    if (self.finished) return;
    self.finished = YES;

    void (^completion)(NSArray<NSURL *> *, NSError *) = self.completion;
    self.completion = nil;
    [[FontDocumentPicker activePickers] removeObject:self];

    if (completion) {
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(urls, error);
        });
    }
}

@end
