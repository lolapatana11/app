// VisualTweaks.x — hooks visuales (sin compilar/probar en iPhone real)
#import "VisualTweaks.h"
#import "../../Core/BHTSettings.h"
#import "../../Core/BHTBundle.h"
#import <objc/runtime.h>
#import "../../Headers/T1Headers.h"

static long long nfbLastStatusID = 0;
static long long nfbLastLikes = 0;
static long long nfbLastRetweets = 0;

static UIViewController* NFBTopVC(void) {
    UIWindow* win = nil;
    NSSet* scenes = [[UIApplication sharedApplication] connectedScenes];
    for (UIScene* s in scenes)
        if ([s isKindOfClass:[UIWindowScene class]])
            for (UIWindow* w in [(UIWindowScene*)s windows])
                if ([w isKeyWindow]) win = w;
    UIViewController* vc = [win rootViewController];
    while ([vc presentedViewController]) vc = [vc presentedViewController];
    return vc;
}

static void NFBPromptTwoNumbers(NSString* title, void (^done)(long long, long long)) {
    UIAlertController* a = [UIAlertController
        alertControllerWithTitle:title
        message:@"Solo visual, solo para ti. Llegará a ese número en 24 horas."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"Me gusta objetivo (ej. 8300)"];
        [tf setKeyboardType:UIKeyboardTypeNumberPad];
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"RT objetivo (ej. 1200)"];
        [tf setKeyboardType:UIKeyboardTypeNumberPad];
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Guardar"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction* _) {
            UITextField* likesField = [[a textFields] objectAtIndex:0];
            UITextField* rtsField = [[a textFields] objectAtIndex:1];
            done([[likesField text] longLongValue],
                 [[rtsField text] longLongValue]);
        }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancelar"
        style:UIAlertActionStyleCancel handler:nil]];
    [NFBTopVC() presentViewController:a animated:YES completion:nil];
}

// MARK: - Seguidores visuales (suben poco a poco cada día)
%hook T1ProfileFriendsFollowingViewModel
- (id)_t1_followCountTextWithLabel:(id)label
                     singularLabel:(id)singularLabel
                             count:(NSNumber*)count
                       highlighted:(BOOL)highlighted {
    id original = %orig;
    if (![BHTSettings boolForKey:@"visual_followers_enabled"]) return original;
    NSString* lab = [label isKindOfClass:[NSString class]] ? label : @"";
    NSString* low = [lab lowercaseString];
    BOOL isFollowers = [low containsString:@"follower"] ||
                       [low containsString:@"seguidor"];
    if (!isFollowers || ![original isKindOfClass:[NSAttributedString class]])
        return original;
    long long shown = [NFBVisualTweaks
        visualFollowersWithRealCount:[count longLongValue]];
    NSString* text = [NFBVisualTweaks formattedCount:shown];
    // Sustituye el primer número del texto por el visual.
    NSRegularExpression* re = [NSRegularExpression
        regularExpressionWithPattern:@"[0-9][0-9.,KMBkmb]*" options:0 error:nil];
    NSString* s = [(NSAttributedString*)original string];
    NSTextCheckingResult* m = [re firstMatchInString:s options:0
        range:NSMakeRange(0, [s length])];
    if (!m) return original;
    NSMutableAttributedString* out = [original mutableCopy];
    NSRange matchRange = [m range];
    [out replaceCharactersInRange:matchRange withString:text];
    return [out copy];
}
%end

// MARK: - Me gusta / RT repartidos en 24 h
%hook TFNTwitterStatus
- (long long)retweetCount {
    long long real = %orig;
    if ([self respondsToSelector:@selector(statusID)]) {
        TFNTwitterStatus* status = (TFNTwitterStatus*)self;
        nfbLastStatusID = (long long)[status statusID];
    }
    nfbLastRetweets = real;
    long long v = [NFBVisualTweaks visualCountForStatusID:nfbLastStatusID
        kind:@"retweets" realCount:real];
    return v >= 0 ? v : real;
}
- (long long)favoriteCount {
    long long real = %orig;
    if ([self respondsToSelector:@selector(statusID)]) {
        TFNTwitterStatus* status = (TFNTwitterStatus*)self;
        nfbLastStatusID = (long long)[status statusID];
    }
    nfbLastLikes = real;
    long long v = [NFBVisualTweaks visualCountForStatusID:nfbLastStatusID
        kind:@"likes" realCount:real];
    return v >= 0 ? v : real;
}
%end

// Entrada en el menú de los tres puntos del post.
%hook TFNMenuSheetViewController
- (id)initWithActionItems:(NSArray*)items {
    if (![BHTSettings boolForKey:@"visual_post_growth_enabled"] ||
        nfbLastStatusID == 0)
        return %orig;
    long long sid = nfbLastStatusID, bl = nfbLastLikes, br = nfbLastRetweets;
    id item = [%c(TFNActionItem)
        actionItemWithTitle:@"Me gusta y RT visuales…"
                  imageName:@"heart_stroke"
                     action:^{
                         NFBPromptTwoNumbers(@"Objetivo en 24 horas",
                             ^(long long likes, long long rts) {
                                 [NFBVisualTweaks setTargetForStatusID:sid
                                     likes:likes retweets:rts
                                     baseLikes:bl baseRetweets:br];
                             });
                     }];
    if (!item) return %orig;
    return %orig([items arrayByAddingObject:item]);
}
%end

// MARK: - Verificación visual (insignia junto a tu @)
static BOOL nfbInBadge = NO;
%hook UILabel
- (void)setText:(NSString*)text {
    if (nfbInBadge || ![BHTSettings boolForKey:@"visual_verified_enabled"]) {
        %orig; return;
    }
    NSString* user = [[NSUserDefaults standardUserDefaults]
        stringForKey:@"visual_verified_username"];
    if ([user length] && [text length] &&
        ([text isEqualToString:[@"@" stringByAppendingString:user]] ||
         [text isEqualToString:user]) &&
        ![text containsString:@"✓"]) {
        nfbInBadge = YES;
        %orig([text stringByAppendingString:@" ✓"]);
        nfbInBadge = NO;
        return;
    }
    %orig;
}
%end

// MARK: - Acciones de ajustes (prompts en español)
%hook ModernSettingsPageViewController
%new
- (void)showVisualFollowersPrompt:(id)sender {
    UIAlertController* a = [UIAlertController
        alertControllerWithTitle:@"Seguidores visuales"
        message:@"Solo visual. Subirán poco a poco durante el día."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"Número base (vacío = los reales)"];
        [tf setKeyboardType:UIKeyboardTypeNumberPad];
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"Subida al día (ej. 1600)"];
        [tf setKeyboardType:UIKeyboardTypeNumberPad];
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Guardar"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction* _) {
            NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
            UITextField* baseField = [[a textFields] objectAtIndex:0];
            UITextField* perDayField = [[a textFields] objectAtIndex:1];
            [d setInteger:[[baseField text] longLongValue]
                   forKey:@"visual_followers_base"];
            [d setInteger:[[perDayField text] longLongValue]
                   forKey:@"visual_followers_per_day"];
            [d setObject:[NSDate date] forKey:@"visual_followers_start"];
            [d setBool:YES forKey:@"visual_followers_enabled"];
        }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancelar"
        style:UIAlertActionStyleCancel handler:nil]];
    UIViewController* vc = (UIViewController*)self;
    [vc presentViewController:a animated:YES completion:nil];
}
%new
- (void)showVisualVerifiedPrompt:(id)sender {
    UIAlertController* a = [UIAlertController
        alertControllerWithTitle:@"Verificación visual"
        message:@"Tu @ sin la arroba. Solo verás la insignia tú."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"usuario"];
        [tf setAutocapitalizationType:UITextAutocapitalizationTypeNone];
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Guardar"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction* _) {
            NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
            UITextField* userField = [[a textFields] objectAtIndex:0];
            NSString* u = [[userField text]
                stringByReplacingOccurrencesOfString:@"@" withString:@""];
            [d setObject:u forKey:@"visual_verified_username"];
            [d setBool:YES forKey:@"visual_verified_enabled"];
        }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancelar"
        style:UIAlertActionStyleCancel handler:nil]];
    UIViewController* vc = (UIViewController*)self;
    [vc presentViewController:a animated:YES completion:nil];
}


%new
- (void)exportVisualBackup:(id)sender {
    NSString* json = [NFBVisualTweaks exportBackupJSON];
    UIPasteboard* pb = [UIPasteboard generalPasteboard];
    [pb setString:json];
    UIAlertController* a = [UIAlertController
        alertControllerWithTitle:@"Copia guardada"
        message:@"Copia de seguidores, me gusta y RT ficticios copiada. Pégala donde quieras guardarla."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Vale" style:UIAlertActionStyleDefault handler:nil]];
    UIViewController* vc = (UIViewController*)self;
    [vc presentViewController:a animated:YES completion:nil];
}
%new
- (void)importVisualBackup:(id)sender {
    UIAlertController* a = [UIAlertController
        alertControllerWithTitle:@"Restaurar copia"
        message:@"Pega tu copia JSON de seguidores, me gusta y RT ficticios."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"Pega aquí la copia"];
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Restaurar"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction* _) {
            UITextField* f = [[a textFields] objectAtIndex:0];
            BOOL ok = [NFBVisualTweaks importBackupJSON:[f text]];
            UIAlertController* b = [UIAlertController
                alertControllerWithTitle:ok ? @"Restaurado" : @"No válido"
                message:ok ? @"Valores ficticios restaurados. Cierra y abre X." : @"Esa copia no se pudo leer."
                preferredStyle:UIAlertControllerStyleAlert];
            [b addAction:[UIAlertAction actionWithTitle:@"Vale" style:UIAlertActionStyleDefault handler:nil]];
            UIViewController* vc = (UIViewController*)self;
            [vc presentViewController:b animated:YES completion:nil];
        }]];
    [a addAction:[UIAlertAction actionWithTitle:@"Cancelar" style:UIAlertActionStyleCancel handler:nil]];
    UIViewController* vc = (UIViewController*)self;
    [vc presentViewController:a animated:YES completion:nil];
}

%end

// MARK: - Bajar botones superiores (atrás/ajustes/foto, sin pisarse)
// Mueve TODA la barra de navegación 14 pt hacia abajo como un bloque:
// atrás, ajustes y foto mantienen su separación, ninguno se monta sobre
// otro. No se mueven frames sueltos (eso cerraba la app con el parche).
// Apagado por defecto en Laboratorio; si deja hueco o tapa contenido, se
// apaga y vuelve a su sitio.
%hook UINavigationBar
- (void)layoutSubviews {
    %orig;
    UINavigationBar* bar = (UINavigationBar*)self;
    if ([BHTSettings boolForKey:@"lower_top_buttons_enabled"]) {
        [bar setTransform:CGAffineTransformMakeTranslation(0, 14)];
    } else {
        [bar setTransform:CGAffineTransformIdentity];
    }
}
%end

// MARK: - Barra vertical en iPhone normal (engaña a X como la v2 parcheada)
%hook UITraitCollection
- (NSInteger)verticalBarEdge {
    if ([BHTSettings boolForKey:@"vertical_tab_rail"]) return 2; // trailing/derecha
    return %orig;
}
%end
