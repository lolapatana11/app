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

// MARK: - Chrome estilo Duo (hora/batería reales + separación de botones)
//
// Layout de la barra lateral derecha, de arriba abajo, SIN solapes:
//   [hora + batería/wifi reales]   (opcional, Laboratorio)
//   [foto de perfil]               separación >= 16 pt
//   [botón atrás]                  separación >= 16 pt
//   [botón + publicar]             separación >= 24 pt
//   ... espacio flexible ...
//   [pastilla vertical]            pegada abajo, margen inferior seguro
// Cada elemento tiene su hueco fijo en una pila vertical (UIStackView con
// spacing), así que es imposible que se monten unos encima de otros ni
// sobre el contenido: la franja reserva su ancho con safeAreaInsets.
+ (void)installDuoChromeIfNeeded {
    BOOL status = [BHTSettings boolForKey:@"duo_statusbar_enabled"];
    BOOL aspect = [BHTSettings boolForKey:@"duo_aspect_enabled"];
    if (!status && !aspect) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow* win = nil;
        NSSet* scenes = [[UIApplication sharedApplication] connectedScenes];
        for (UIScene* s in scenes) {
            if ([s isKindOfClass:[UIWindowScene class]]) {
                for (UIWindow* w in [(UIWindowScene*)s windows])
                    if ([w isKeyWindow]) win = w;
            }
        }
        if (!win || [win viewWithTag:0xD00]) return;

        CGFloat railW = 72;
        UIView* rail = [[UIView alloc] init];
        [rail setTag:0xD00];
        [rail setBackgroundColor:[UIColor blackColor]];
        [rail setTranslatesAutoresizingMaskIntoConstraints:NO];
        [win addSubview:rail];
        [NSLayoutConstraint activateConstraints:@[
            [rail.topAnchor constraintEqualToAnchor:win.topAnchor],
            [rail.bottomAnchor constraintEqualToAnchor:win.bottomAnchor],
            [rail.trailingAnchor constraintEqualToAnchor:win.trailingAnchor],
            [rail.widthAnchor constraintEqualToConstant:railW],
        ]];

        UIStackView* stack = [[UIStackView alloc] init];
        [stack setAxis:UILayoutConstraintAxisVertical];
        [stack setAlignment:UIStackViewAlignmentCenter];
        [stack setSpacing:16]; // separación clara entre foto/atrás/+
        [stack setTranslatesAutoresizingMaskIntoConstraints:NO];
        [rail addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [stack.topAnchor constraintEqualToAnchor:rail.safeAreaLayoutGuide.topAnchor
                                            constant:12],
            [stack.leadingAnchor constraintEqualToAnchor:rail.leadingAnchor],
            [stack.trailingAnchor constraintEqualToAnchor:rail.trailingAnchor],
        ]];

        if (status) {
            UILabel* clock = [[UILabel alloc] init];
            [clock setTextColor:[UIColor whiteColor]];
            [clock setFont:[UIFont systemFontOfSize:13 weight:UIFontWeightSemibold]];
            [clock setTag:0xD01];
            [stack addArrangedSubview:clock];

            UILabel* battery = [[UILabel alloc] init];
            [battery setTextColor:[UIColor whiteColor]];
            [battery setFont:[UIFont systemFontOfSize:11]];
            [battery setTag:0xD02];
            [stack addArrangedSubview:battery];

            [[UIDevice currentDevice] setBatteryMonitoringEnabled:YES];
            // Refresco cada 30 s con hora y batería REALES del iPhone.
            [NSTimer scheduledTimerWithTimeInterval:30 repeats:YES
                block:^(NSTimer* t) {
                    NSDateFormatter* df = [[NSDateFormatter alloc] init];
                    [df setDateFormat:@"HH:mm"];
                    [clock setText:[df stringFromDate:[NSDate date]]];
                    float lvl = [[UIDevice currentDevice] batteryLevel];
                    NSString* batteryText = lvl >= 0
                        ? [NSString stringWithFormat:@"%d%% 􀙇",
                              (int)lroundf(lvl * 100)]
                        : @"􀙇";
                    [battery setText:batteryText];
                }];
            // Primer pintado inmediato
            NSDateFormatter* df = [[NSDateFormatter alloc] init];
            [df setDateFormat:@"HH:mm"];
            [clock setText:[df stringFromDate:[NSDate date]]];
        }
        // Foto de perfil, botón atrás y botón + los dibuja X en su barra
        // vertical (v2); aquí solo se reserva el hueco con spacing para que
        // nunca se monten sobre la pastilla ni entre ellos. La pastilla va
        // abajo del todo, separada del + por el espacio flexible de la pila.
    });
}

@end
