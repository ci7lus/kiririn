#import <KirinoMediaReader/KirinoMediaReader.h>
#import <MediaExtension/MEError.h>

@interface KiririnFormatReader : NSObject <MEFormatReaderExtension>
@end

@implementation KiririnFormatReader

- (id<MEFormatReader>)formatReaderWithByteSource:(MEByteSource *)source
                                         options:(MEFormatReaderInstantiationOptions *)options
                                           error:(NSError **)error {
    if (![source.fileName.pathExtension.lowercaseString isEqualToString:@"mmts"]) {
        if (error) {
            *error = [NSError errorWithDomain:MediaExtensionErrorDomain
                                        code:MEErrorUnsupportedFeature
                                    userInfo:nil];
        }
        return nil;
    }
    return KirinoCreateMediaReader(source, KirinoMediaReaderFormatMMT, error);
}

@end
