// VisualTweaks.m — implementación (sin compilar/probar en iPhone real)
#import "VisualTweaks.h"
#import "../../Core/BHTSettings.h"
#include <math.h>

static NSString* const kFollowersStart = @"visual_followers_start";
static NSString* const kPostTargets = @"visual_post_targets";
static NSString* const kFollowersPausedAt = @"visual_followers_paused_at";
static NSString* const kPostsPausedAt = @"visual_posts_paused_at";

@implementation NFBVisualTweaks

+ (double)growthCurve:(double)t {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    // Exponencial normalizada: sube más al principio, como un post real.
    return (1.0 - exp(-3.0 * t)) / (1.0 - exp(-3.0));
}

+ (long long)visualFollowersWithRealCount:(long long)realCount {
    if (![BHTSettings boolForKey:@"visual_followers_enabled"]) return realCount;
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    long long base = [BHTSettings integerForKey:@"visual_followers_base"];
    if (base <= 0) base = realCount; // sin base puesta, parte de los reales
    long long perDay = [BHTSettings integerForKey:@"visual_followers_per_day"];
    NSDate* start = [d objectForKey:kFollowersStart];
    if (![start isKindOfClass:[NSDate class]]) {
        start = [NSDate date];
        [d setObject:start forKey:kFollowersStart];
    }
    double days = [[NSDate date] timeIntervalSinceDate:start] / 86400.0;
    if (days < 0) days = 0;
    double wholeDays = floor(days);
    double today = [self growthCurve:days - wholeDays];
    return base + (long long)llround(perDay * (wholeDays + today));
}

+ (void)setTargetForStatusID:(long long)statusID
                       likes:(long long)likes
                    retweets:(long long)retweets
                    comments:(long long)comments
                   baseLikes:(long long)baseLikes
                 baseRetweets:(long long)baseRetweets
                baseComments:(long long)baseComments {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* all = [[d dictionaryForKey:kPostTargets] mutableCopy]
        ?: [NSMutableDictionary dictionary];
    [all setObject:@{
        @"likes" : @(likes), @"retweets" : @(retweets),
        @"comments" : @(comments),
        @"baseLikes" : @(baseLikes), @"baseRetweets" : @(baseRetweets),
        @"baseComments" : @(baseComments),
        @"start" : @([[NSDate date] timeIntervalSince1970])
    } forKey:[@(statusID) stringValue]];
    [d setObject:all forKey:kPostTargets];
}

+ (long long)visualCountForStatusID:(long long)statusID
                                kind:(NSString*)kind
                           realCount:(long long)realCount {
    if (![BHTSettings boolForKey:@"visual_post_growth_enabled"]) return -1;
    NSDictionary* all = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:kPostTargets];
    NSDictionary* e = [all objectForKey:[@(statusID) stringValue]];
    if (![e isKindOfClass:[NSDictionary class]]) return -1;
    NSNumber* targetNumber = [e objectForKey:kind];
    long long target = [targetNumber longLongValue];
    if (target <= 0) return -1;
    NSString* baseKey = [kind isEqualToString:@"likes"] ? @"baseLikes"
        : ([kind isEqualToString:@"comments"] ? @"baseComments" : @"baseRetweets");
    NSNumber* baseNumber = [e objectForKey:baseKey];
    long long base = [baseNumber longLongValue];
    NSNumber* startNumber = [e objectForKey:@"start"];
    double elapsed = [[NSDate date] timeIntervalSince1970] - [startNumber doubleValue];
    double t = elapsed / 86400.0; // objetivo alcanzado a las 24 horas
    long long shown = base + (long long)llround((target - base) * [self growthCurve:t]);
    return MAX(shown, realCount);
}

+ (long long)randomBetween:(long long)low high:(long long)high {
    if (high <= low) return low;
    return low + (long long)arc4random_uniform((uint32_t)MIN(high - low, 2000000000LL));
}
// Referencia: seguidores ficticios elegidos (base + subida acumulada).
// Sin base puesta, usa 1000 como suelo para no desproporcionar.
+ (long long)visualFollowersReference {
    long long ref = [self visualFollowersWithRealCount:0];
    long long base = [BHTSettings integerForKey:@"visual_followers_base"];
    if (base > ref) ref = base;
    if (ref < 1000) ref = 1000;
    return ref;
}
+ (void)ensureRandomTargetForStatusID:(long long)statusID
                            baseLikes:(long long)baseLikes
                          baseRetweets:(long long)baseRetweets
                         baseComments:(long long)baseComments {
    if (statusID == 0) return;
    if (![BHTSettings boolForKey:@"visual_post_growth_enabled"]) return;
    if (![BHTSettings boolForKey:@"visual_random_post_enabled"]) return;
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* all = [[d dictionaryForKey:kPostTargets] mutableCopy]
        ?: [NSMutableDictionary dictionary];
    NSString* key = [@(statusID) stringValue];
    NSDictionary* existing = [all objectForKey:key];
    if ([existing isKindOfClass:[NSDictionary class]]) return; // manual o ya sorteado
    long long followers = [self visualFollowersReference];
    // Proporcional y razonable: mg 2-12% de seguidores, RT 0,2-2%,
    // comentarios 0,1-1%. Nunca por debajo de lo real ya conseguido.
    long long likes = [self randomBetween:followers * 2 / 100
                                     high:followers * 12 / 100];
    long long retweets = [self randomBetween:followers * 2 / 1000
                                        high:followers * 2 / 100];
    long long comments = [self randomBetween:followers / 1000
                                        high:followers / 100];
    if (likes < baseLikes) likes = baseLikes + [self randomBetween:1 high:MAX(2, followers / 100)];
    if (retweets < baseRetweets) retweets = baseRetweets + [self randomBetween:0 high:MAX(2, followers / 500)];
    if (comments < baseComments) comments = baseComments + [self randomBetween:0 high:MAX(2, followers / 1000)];
    [all setObject:@{
        @"likes" : @(likes), @"retweets" : @(retweets),
        @"comments" : @(comments),
        @"baseLikes" : @(baseLikes), @"baseRetweets" : @(baseRetweets),
        @"baseComments" : @(baseComments),
        @"random" : @YES,
        @"followersRef" : @(followers),
        @"start" : @([[NSDate date] timeIntervalSince1970])
    } forKey:key];
    [d setObject:all forKey:kPostTargets];
}

+ (long long)targetForStatusID:(long long)statusID kind:(NSString*)kind {
    NSDictionary* all = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:kPostTargets];
    NSDictionary* e = [all objectForKey:[@(statusID) stringValue]];
    if (![e isKindOfClass:[NSDictionary class]]) return 0;
    NSNumber* n = [e objectForKey:kind];
    return [n longLongValue];
}

+ (NSString*)formattedCount:(long long)count {
    NSNumberFormatter* f = [[NSNumberFormatter alloc] init];
    [f setNumberStyle:NSNumberFormatterDecimalStyle];
    return [f stringFromNumber:@(count)] ?: [@(count) stringValue];
}

+ (NSArray*)fakeNotificationLines {
    NSMutableArray* lines = [NSMutableArray array];
    if ([BHTSettings boolForKey:@"visual_followers_enabled"]) {
        long long perDay = [BHTSettings integerForKey:@"visual_followers_per_day"];
        NSDate* start = [[NSUserDefaults standardUserDefaults] objectForKey:kFollowersStart];
        if (perDay > 0 && [start isKindOfClass:[NSDate class]]) {
            double days = [[NSDate date] timeIntervalSinceDate:start] / 86400.0;
            if (days < 0) days = 0;
            long long gained = (long long)llround(perDay *
                (floor(days) + [self growthCurve:days - floor(days)]));
            if (gained > 0)
                [lines addObject:[NSString stringWithFormat:
                    @"👤 +%lld seguidores visuales", gained]];
        }
    }
    if (![BHTSettings boolForKey:@"visual_post_growth_enabled"])
        return [lines copy];
    NSDictionary* all = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:kPostTargets];
    NSArray* kinds = @[@"likes", @"retweets", @"comments"];
    NSArray* icons = @[@"♥", @"↻", @"💬"];
    NSArray* names = @[@"me gusta", @"RT", @"comentarios"];
    for (NSString* sid in [all allKeys]) {
        NSDictionary* e = [all objectForKey:sid];
        if (![e isKindOfClass:[NSDictionary class]]) continue;
        for (NSUInteger i = 0; i < [kinds count]; i++) {
            NSString* kind = [kinds objectAtIndex:i];
            long long target = [[e objectForKey:kind] longLongValue];
            if (target <= 0) continue;
            long long shown = [self visualCountForStatusID:[sid longLongValue]
                kind:kind realCount:0];
            NSString* baseKey = [kind isEqualToString:@"likes"] ? @"baseLikes"
                : ([kind isEqualToString:@"comments"] ? @"baseComments" : @"baseRetweets");
            long long gained = shown - [[e objectForKey:baseKey] longLongValue];
            if (gained > 0)
                [lines addObject:[NSString stringWithFormat:@"%@ +%lld %@ visuales en tu post",
                    [icons objectAtIndex:i], gained, [names objectAtIndex:i]]];
        }
        if ([lines count] >= 12) break;
    }
    return [lines copy];
}

+ (NSString*)exportBackupJSON {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* out = [NSMutableDictionary dictionary];
    [out setObject:@4 forKey:@"version"];
    NSArray* keys = @[@"visual_followers_enabled",@"visual_followers_base",
        @"visual_followers_per_day",@"visual_post_growth_enabled",@"visual_random_post_enabled",@"visual_fake_notifications_enabled",
        @"visual_verified_enabled",@"visual_verified_username",
        @"vertical_tab_rail",@"lower_top_buttons_enabled",
        @"lower_top_buttons_offset",@"duo_aspect_enabled"];
    for (NSString* k in keys) {
        id v = [d objectForKey:k];
        if (v) [out setObject:v forKey:k];
    }
    NSDate* start = [d objectForKey:kFollowersStart];
    if ([start isKindOfClass:[NSDate class]])
        [out setObject:@([start timeIntervalSince1970]) forKey:@"visual_followers_start_ts"];
    NSDictionary* targets = [d dictionaryForKey:kPostTargets];
    if (targets) [out setObject:targets forKey:kPostTargets];
    NSData* data = [NSJSONSerialization dataWithJSONObject:out options:NSJSONWritingPrettyPrinted error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
}

+ (BOOL)importBackupJSON:(NSString*)json {
    NSData* data = [json dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return NO;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary* in = (NSDictionary*)obj;
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSArray* keys = @[@"visual_followers_enabled",@"visual_followers_base",
        @"visual_followers_per_day",@"visual_post_growth_enabled",@"visual_random_post_enabled",@"visual_fake_notifications_enabled",
        @"visual_verified_enabled",@"visual_verified_username",
        @"vertical_tab_rail",@"lower_top_buttons_enabled",
        @"lower_top_buttons_offset",@"duo_aspect_enabled"];
    for (NSString* k in keys) {
        id v = [in objectForKey:k];
        if (v && v != [NSNull null]) [d setObject:v forKey:k];
    }
    NSNumber* ts = [in objectForKey:@"visual_followers_start_ts"];
    if ([ts isKindOfClass:[NSNumber class]])
        [d setObject:[NSDate dateWithTimeIntervalSince1970:[ts doubleValue]] forKey:kFollowersStart];
    NSDictionary* targets = [in objectForKey:kPostTargets];
    if ([targets isKindOfClass:[NSDictionary class]])
        [d setObject:targets forKey:kPostTargets];
    [d synchronize];
    return YES;
}


// Desactivar = originales al instante y reloj en pausa; reactivar =
// sigue exactamente como estaba (se desplaza el inicio el tiempo pausado).
+ (NSInteger)syncToggleStates {
    static BOOL lastFollowers = NO, lastPosts = NO, initialized = NO;
    static BOOL syncing = NO;
    if (syncing) return 0;
    BOOL followers = [BHTSettings boolForKey:@"visual_followers_enabled"];
    BOOL posts = [BHTSettings boolForKey:@"visual_post_growth_enabled"];
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    double now = [[NSDate date] timeIntervalSince1970];
    NSInteger changed = 0;
    BOOL wrote = NO;
    syncing = YES;
    // Seguidores
    NSNumber* fPaused = [d objectForKey:kFollowersPausedAt];
    if (!followers && ![fPaused isKindOfClass:[NSNumber class]] &&
        [d objectForKey:kFollowersStart]) {
        [d setObject:@(now) forKey:kFollowersPausedAt]; wrote = YES;
    } else if (followers && [fPaused isKindOfClass:[NSNumber class]]) {
        NSDate* start = [d objectForKey:kFollowersStart];
        if ([start isKindOfClass:[NSDate class]])
            [d setObject:[start dateByAddingTimeInterval:now - [fPaused doubleValue]]
                  forKey:kFollowersStart];
        [d removeObjectForKey:kFollowersPausedAt]; wrote = YES;
    }
    // Mg/RT/comentarios
    NSNumber* pPaused = [d objectForKey:kPostsPausedAt];
    NSDictionary* targets = [d dictionaryForKey:kPostTargets];
    if (!posts && ![pPaused isKindOfClass:[NSNumber class]] && [targets count]) {
        [d setObject:@(now) forKey:kPostsPausedAt]; wrote = YES;
    } else if (posts && [pPaused isKindOfClass:[NSNumber class]]) {
        double shift = now - [pPaused doubleValue];
        if (shift > 0 && [targets count]) {
            NSMutableDictionary* all = [targets mutableCopy];
            for (NSString* sid in [all allKeys]) {
                NSDictionary* e = [all objectForKey:sid];
                if (![e isKindOfClass:[NSDictionary class]]) continue;
                NSMutableDictionary* entry = [e mutableCopy];
                NSNumber* start = [entry objectForKey:@"start"];
                if ([start isKindOfClass:[NSNumber class]])
                    [entry setObject:@([start doubleValue] + shift) forKey:@"start"];
                [all setObject:entry forKey:sid];
            }
            [d setObject:all forKey:kPostTargets];
        }
        [d removeObjectForKey:kPostsPausedAt]; wrote = YES;
    }
    // SIN synchronize incondicional: se llamaba en cada cambio de defaults
    // de X (constantes) y bloqueaba el hilo principal -> congelación v3.
    if (wrote) [d synchronize];
    syncing = NO;
    if (initialized) {
        if (followers != lastFollowers) changed |= 1;
        if (posts != lastPosts) changed |= 2;
    }
    initialized = YES;
    lastFollowers = followers;
    lastPosts = posts;
    return changed;
}

+ (CGFloat)lowerTopButtonsOffset {
    if (![BHTSettings boolForKey:@"lower_top_buttons_enabled"]) return 0;
    NSInteger offset = [BHTSettings integerForKey:@"lower_top_buttons_offset"];
    if (offset <= 0) offset = 28; // antes 14 y no se notaba
    if (offset > 64) offset = 64;
    return (CGFloat)offset;
}

+ (void)duoEscapeTapped:(id)sender {
    // Salida segura: apaga proporción Duo sin entrar en ajustes ni reinstalar.
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    [d setBool:NO forKey:@"duo_aspect_enabled"];
    [d synchronize];
    for (UIScene* scene in [[UIApplication sharedApplication] connectedScenes]) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        for (UIWindow* w in [(UIWindowScene*)scene windows]) {
            UIViewController* root = [w rootViewController];
            if (root) {
                UIEdgeInsets cur = [root additionalSafeAreaInsets];
                cur.top = 0; cur.bottom = 0; cur.right = 0;
                [root setAdditionalSafeAreaInsets:cur];
                [[root view] setNeedsLayout];
            }
        }
    }
}

@end
