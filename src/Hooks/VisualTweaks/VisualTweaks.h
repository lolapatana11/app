// VisualTweaks.h — opciones visuales (solo para ti)
#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

@interface NFBVisualTweaks : NSObject
+ (double)growthCurve:(double)t;
+ (long long)visualFollowersWithRealCount:(long long)realCount;
+ (long long)visualCountForStatusID:(long long)statusID
                                kind:(NSString*)kind
                           realCount:(long long)realCount;
+ (void)setTargetForStatusID:(long long)statusID
                       likes:(long long)likes
                    retweets:(long long)retweets
                    comments:(long long)comments
                   baseLikes:(long long)baseLikes
                 baseRetweets:(long long)baseRetweets
                baseComments:(long long)baseComments;
+ (long long)targetForStatusID:(long long)statusID kind:(NSString*)kind;
// Modo aleatorio: crea (una sola vez, persistido) objetivos proporcionales
// a los seguidores ficticios elegidos. No pisa objetivos manuales.
+ (void)ensureRandomTargetForStatusID:(long long)statusID
                            baseLikes:(long long)baseLikes
                          baseRetweets:(long long)baseRetweets
                         baseComments:(long long)baseComments;
+ (NSString*)formattedCount:(long long)count;
+ (NSArray*)fakeNotificationLines;
// Copia de seguridad JSON de seguidores/me gusta/RT/comentarios ficticios.
+ (void)duoEscapeTapped:(id)sender;
+ (NSInteger)syncToggleStates; // bit1 seguidores, bit2 mg/RT/comentarios
+ (CGFloat)lowerTopButtonsOffset;
+ (NSString*)exportBackupJSON;
+ (BOOL)importBackupJSON:(NSString*)json;
@end
