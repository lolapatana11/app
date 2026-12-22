// VisualTweaks.h — opciones visuales estilo iPhone Duo (solo para ti)
// Todo es visual: no cambia datos reales ni lo que ven los demás.
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

@interface NFBVisualTweaks : NSObject
// Curva natural de crecimiento: rápido al principio, lento después.
// t en [0,1] -> [0,1], con f(1)=1 exacto.
+ (double)growthCurve:(double)t;
// Seguidores visuales ahora (base + subida diaria repartida en el día).
+ (long long)visualFollowersWithRealCount:(long long)realCount;
// Me gusta/RT visuales de un post con objetivo a 24 h (o -1 si no hay).
+ (long long)visualCountForStatusID:(long long)statusID
                                kind:(NSString*)kind
                           realCount:(long long)realCount;
+ (void)setTargetForStatusID:(long long)statusID
                       likes:(long long)likes
                    retweets:(long long)retweets
                   baseLikes:(long long)baseLikes
                 baseRetweets:(long long)baseRetweets;
+ (NSString*)formattedCount:(long long)count;
// Barra lateral Duo: separación mínima entre foto, atrás, + y pastilla.
+ (void)installDuoChromeIfNeeded;
@end
