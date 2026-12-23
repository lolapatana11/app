// VisualTweaks.m — implementación (sin compilar/probar en iPhone real)
#import "VisualTweaks.h"
#import "../../Core/BHTSettings.h"
#include <math.h>

static NSString* const kFollowersStart = @"visual_followers_start";
static NSString* const kPostTargets = @"visual_post_targets";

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
                   baseLikes:(long long)baseLikes
                 baseRetweets:(long long)baseRetweets {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* all = [[d dictionaryForKey:kPostTargets] mutableCopy]
        ?: [NSMutableDictionary dictionary];
    [all setObject:@{
        @"likes" : @(likes), @"retweets" : @(retweets),
        @"baseLikes" : @(baseLikes), @"baseRetweets" : @(baseRetweets),
        @"start" : @([[NSDate date] timeIntervalSince1970])
    } forKey:[@(statusID) stringValue]];
    [d setObject:all forKey:kPostTargets];
}

+ (long long)visualCountForStatusID:(long long)statusID
                                kind:(NSString*)kind
                           realCount:(long long)realCount {
    NSDictionary* all = [[NSUserDefaults standardUserDefaults]
        dictionaryForKey:kPostTargets];
    NSDictionary* e = [all objectForKey:[@(statusID) stringValue]];
    if (![e isKindOfClass:[NSDictionary class]]) return -1;
    NSNumber* targetNumber = [e objectForKey:kind];
    long long target = [targetNumber longLongValue];
    if (target <= 0) return -1;
    NSString* baseKey = [kind isEqualToString:@"likes"] ? @"baseLikes" : @"baseRetweets";
    NSNumber* baseNumber = [e objectForKey:baseKey];
    long long base = [baseNumber longLongValue];
    NSNumber* startNumber = [e objectForKey:@"start"];
    double elapsed = [[NSDate date] timeIntervalSince1970] - [startNumber doubleValue];
    double t = elapsed / 86400.0; // objetivo alcanzado a las 24 horas
    long long shown = base + (long long)llround((target - base) * [self growthCurve:t]);
    return MAX(shown, realCount);
}

+ (NSString*)formattedCount:(long long)count {
    NSNumberFormatter* f = [[NSNumberFormatter alloc] init];
    [f setNumberStyle:NSNumberFormatterDecimalStyle];
    return [f stringFromNumber:@(count)] ?: [@(count) stringValue];
}
+ (NSString*)exportBackupJSON {
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSMutableDictionary* out = [NSMutableDictionary dictionary];
    [out setObject:@1 forKey:@"version"];
    NSArray* keys = @[@"visual_followers_enabled",@"visual_followers_base",
        @"visual_followers_per_day",@"visual_post_growth_enabled",
        @"visual_verified_enabled",@"visual_verified_username",
        @"vertical_tab_rail",@"lower_top_buttons_enabled"];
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
        @"visual_followers_per_day",@"visual_post_growth_enabled",
        @"visual_verified_enabled",@"visual_verified_username",
        @"vertical_tab_rail",@"lower_top_buttons_enabled"];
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

@end
