/*
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <CoreText/CoreText.h>

CFArrayRef CTFontManagerCopyAvailableFontURLs(void);

// Only macOS has this function. Here, the files of the fonts are asked from the fonts.
CFArrayRef CTFontManagerCopyAvailableFontURLs(void)
{
    CTFontCollectionRef collection = CTFontCollectionCreateFromAvailableFonts(NULL);
    CFArrayRef descriptors = CTFontCollectionCreateMatchingFontDescriptors(collection);
    CFRelease(collection);
    if (!descriptors)
        return NULL;

    CFMutableSetRef seen = CFSetCreateMutable(kCFAllocatorDefault, 0, &kCFTypeSetCallBacks);
    CFMutableArrayRef urls = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
    for (CFIndex i = 0; i < CFArrayGetCount(descriptors); ++i) {
        CTFontDescriptorRef descriptor = (CTFontDescriptorRef)CFArrayGetValueAtIndex(descriptors, i);
        CFTypeRef url = CTFontDescriptorCopyAttribute(descriptor, kCTFontURLAttribute);
        if (!url)
            continue;
        if (!CFSetContainsValue(seen, url)) {
            CFSetAddValue(seen, url);
            CFArrayAppendValue(urls, url);
        }
        CFRelease(url);
    }
    CFRelease(seen);
    CFRelease(descriptors);
    return urls;
}
