#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

NS_SWIFT_UI_ACTOR
@interface FontDocumentPicker : NSObject <UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>

+ (void)presentWithMultipleSelection:(BOOL)multiple
                          completion:(void (^)(NSArray<NSURL *> *urls, NSError * _Nullable error))completion
    NS_SWIFT_NAME(present(multiple:completion:));

+ (nullable NSURL *)stageFileURL:(NSURL *)url error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(stageFileURL(_:));

+ (void)cleanupStagedURLs:(NSArray<NSURL *> *)urls
    NS_SWIFT_NAME(cleanupStagedURLs(_:));

@end

NS_ASSUME_NONNULL_END
