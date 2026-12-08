// Reads what every app on this Mac is playing (title, artist, app) and prints it as JSON.
//
// Since macOS 15.4, MediaRemote only answers Apple's own programs, so Unspool doesn't load this
// itself: it runs /usr/bin/perl, which loads this library (see NowPlaying.swift). Built by `make`
// into Unspool.app/Contents/Frameworks. Nothing runs unless UNSPOOL_NOW_PLAYING is set.
#import <Foundation/Foundation.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

typedef void (*GetClients)(dispatch_queue_t, void (^)(NSArray *));
typedef void (*GetInfoForPlayer)(id, void *, dispatch_queue_t, void (^)(NSDictionary *, void *));
typedef id (*GetLocalOrigin)(void);
typedef void (*Register)(dispatch_queue_t);
typedef void (*GetClient)(dispatch_queue_t, void (^)(id));
typedef void (*RequestQueue)(id, id, dispatch_queue_t, void (^)(id, NSError *));
typedef void (*GetIsPlaying)(dispatch_queue_t, void (^)(BOOL));

static NSString *str(id v) { return [v isKindOfClass:[NSString class]] ? v : nil; }

__attribute__((constructor)) static void unspool_now_playing(void) {
    if (!getenv("UNSPOOL_NOW_PLAYING")) return;
    @autoreleasepool {
        void *h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW);
        GetClients clients = h ? (GetClients)dlsym(h, "MRMediaRemoteGetNowPlayingClients") : NULL;
        GetInfoForPlayer infoFor = h ? (GetInfoForPlayer)dlsym(h, "MRMediaRemoteGetNowPlayingInfoForPlayer") : NULL;
        GetLocalOrigin origin = h ? (GetLocalOrigin)dlsym(h, "MRMediaRemoteGetLocalOrigin") : NULL;
        Register reg = h ? (Register)dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications") : NULL;
        // The app macOS itself counts as playing (Control Center's): apps like Stremio give no info of their own.
        GetClient activeClient = h ? (GetClient)dlsym(h, "MRMediaRemoteGetNowPlayingClient") : NULL;
        GetIsPlaying activeIsPlaying = h ? (GetIsPlaying)dlsym(h, "MRMediaRemoteGetNowPlayingApplicationIsPlaying") : NULL;
        RequestQueue requestQueue = h ? (RequestQueue)dlsym(h, "MRMediaRemoteRequestNowPlayingPlaybackQueueForPlayer") : NULL;
        Class RequestClass = NSClassFromString(@"MRPlaybackQueueRequest");
        // Where to save each player's artwork (the image Control Center shows); none if unset.
        NSString *artDir = getenv("UNSPOOL_NOW_PLAYING_ART_DIR") ? @(getenv("UNSPOOL_NOW_PLAYING_ART_DIR")) : nil;
        Class PathClass = NSClassFromString(@"MRPlayerPath");
        SEL initPath = NSSelectorFromString(@"initWithOrigin:client:player:");
        SEL bundleSel = NSSelectorFromString(@"bundleIdentifier");
        SEL nameSel = NSSelectorFromString(@"displayName");
        if (!clients || !infoFor || !origin || !PathClass) { printf("[]\n"); exit(0); }
        if (reg) reg(dispatch_get_main_queue());

        NSMutableArray *out = [NSMutableArray array];
        __block NSInteger pending = 1;
        clients(dispatch_get_main_queue(), ^(NSArray *list) {
            for (id client in list) {
                NSMutableDictionary *item = [NSMutableDictionary dictionary];
                if ([client respondsToSelector:bundleSel]) item[@"bundleID"] = str(((id (*)(id, SEL))objc_msgSend)(client, bundleSel)) ?: @"";
                if ([client respondsToSelector:nameSel]) item[@"app"] = str(((id (*)(id, SEL))objc_msgSend)(client, nameSel)) ?: @"";
                [out addObject:item];
                id path = ((id (*)(id, SEL, id, id, id))objc_msgSend)([PathClass alloc], initPath, origin(), client, nil);
                if (!path) continue;
                pending++;
                infoFor(path, NULL, dispatch_get_main_queue(), ^(NSDictionary *info, void *unused) {
                    if ([info isKindOfClass:[NSDictionary class]]) {
                        item[@"title"] = str(info[@"kMRMediaRemoteNowPlayingInfoTitle"]) ?: @"";
                        item[@"artist"] = str(info[@"kMRMediaRemoteNowPlayingInfoArtist"]) ?: @"";
                        item[@"album"] = str(info[@"kMRMediaRemoteNowPlayingInfoAlbum"]) ?: @"";
                        id rate = info[@"kMRMediaRemoteNowPlayingInfoPlaybackRate"];
                        item[@"playing"] = ([rate respondsToSelector:@selector(doubleValue)] && [rate doubleValue] > 0) ? @YES : @NO;
                    }
                    pending--;
                });
                // The artwork comes with the playback queue, not the info above.
                NSString *bundle = item[@"bundleID"];
                if (artDir && requestQueue && RequestClass && bundle.length) {
                    id req = ((id (*)(id, SEL, NSRange))objc_msgSend)([RequestClass alloc], NSSelectorFromString(@"initWithRange:"), NSMakeRange(0, 1));
                    ((void (*)(id, SEL, double))objc_msgSend)(req, NSSelectorFromString(@"setArtworkWidth:"), 600);
                    ((void (*)(id, SEL, double))objc_msgSend)(req, NSSelectorFromString(@"setArtworkHeight:"), 600);
                    pending++;
                    requestQueue(req, path, dispatch_get_main_queue(), ^(id queue, NSError *err) {
                        @try {
                            id items = [queue valueForKey:@"contentItems"];
                            id first = [items isKindOfClass:[NSArray class]] ? [items firstObject] : nil;
                            id data = [[first valueForKey:@"artwork"] valueForKey:@"imageData"];
                            if ([data isKindOfClass:[NSData class]] && [data length] > 0) {
                                NSString *file = [artDir stringByAppendingPathComponent:[bundle stringByAppendingString:@".img"]];
                                if ([data writeToFile:file atomically:YES]) item[@"artwork"] = file;
                            }
                        } @catch (NSException *e) {}
                        pending--;
                    });
                }
            }
            pending--;
        });
        __block NSString *activeID = nil;
        __block BOOL activePlaying = NO;
        if (activeClient && activeIsPlaying) {
            pending += 2;
            activeClient(dispatch_get_main_queue(), ^(id client) {
                if (client && [client respondsToSelector:bundleSel]) activeID = str(((id (*)(id, SEL))objc_msgSend)(client, bundleSel));
                pending--;
            });
            activeIsPlaying(dispatch_get_main_queue(), ^(BOOL playing) { activePlaying = playing; pending--; });
        }
        NSDate *end = [NSDate dateWithTimeIntervalSinceNow:3];
        while (pending > 0 && end.timeIntervalSinceNow > 0)
            [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        for (NSMutableDictionary *item in out) {
            if (!activeID || ![item[@"bundleID"] isEqual:activeID]) continue;
            item[@"active"] = @YES;
            if (item[@"playing"] == nil) item[@"playing"] = activePlaying ? @YES : @NO;
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:out options:0 error:nil];
        fwrite(json.bytes, 1, json.length, stdout);
        printf("\n");
        fflush(stdout);
        exit(0);
    }
}
