// VisualTweaks.x — hooks visuales (sin compilar/probar en iPhone real)
#import "VisualTweaks.h"
#import "../../Core/BHTSettings.h"
#import "../../Core/BHTBundle.h"
#import <objc/runtime.h>
#import "../../Headers/T1Headers.h"

static long long nfbLastStatusID = 0;
static long long nfbLastLikes = 0;
static long long nfbLastRetweets = 0;
static long long nfbLastComments = 0;


// MARK: - Solo tu cuenta (seguidores ficticios)
// Antes el hook cambiaba el contador en CUALQUIER perfil. Ahora se compara
// el perfil mostrado con la cuenta actual (userID y, si no, @). Si no se
// puede identificar el perfil, NO se aplica: mejor no tocarlo que subirle
// los seguidores a todo el mundo.
static id NFBCurrentAccount(void) {
    Class hostClass = objc_getClass("T1HostViewController");
    if (!hostClass) return nil;
    id host = ((id (*)(id, SEL))objc_msgSend)((id)hostClass,
        @selector(sharedHostViewController));
    if (![host respondsToSelector:@selector(currentAccount)]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(host, @selector(currentAccount));
}
static long long NFBUserIDOf(id obj) {
    if (obj && [obj respondsToSelector:@selector(userID)])
        return ((long long (*)(id, SEL))objc_msgSend)(obj, @selector(userID));
    return 0;
}
static NSString* NFBUsernameOf(id obj) {
    for (NSString* key in @[@"username", @"screenName", @"displayUsername"]) {
        SEL sel = NSSelectorFromString(key);
        if (obj && [obj respondsToSelector:sel]) {
            id v = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
            if ([v isKindOfClass:[NSString class]] && [v length])
                return [[v stringByReplacingOccurrencesOfString:@"@" withString:@""]
                    lowercaseString];
        }
    }
    return nil;
}
// Busca userID/@ en el view model y en sus objetos de usuario conocidos.
static BOOL NFBObjectMatchesAccount(id obj, long long myID, NSString* myName, int depth) {
    if (!obj || depth < 0) return NO;
    long long uid = NFBUserIDOf(obj);
    if (myID != 0 && uid != 0) return uid == myID;
    NSString* name = NFBUsernameOf(obj);
    if ([myName length] && [name length]) return [name isEqualToString:myName];
    for (NSString* key in @[@"userDataSource", @"user", @"representedUser",
                            @"profileUser", @"account", @"viewModel"]) {
        SEL sel = NSSelectorFromString(key);
        if ([obj respondsToSelector:sel]) {
            id child = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
            if (child && child != obj &&
                NFBObjectMatchesAccount(child, myID, myName, depth - 1))
                return YES;
        }
    }
    return NO;
}
static BOOL NFBIsOwnProfile(id viewModel) {
    id account = NFBCurrentAccount();
    if (!account) return NO;
    return NFBObjectMatchesAccount(viewModel, NFBUserIDOf(account),
                                   NFBUsernameOf(account), 3);
}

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

// Acceso rápido: una sola pantalla con los tres objetivos, ya rellena con
// los valores guardados. Vacío/0 = no tocar ese contador.
static void NFBPromptTargets(long long sid, long long bl, long long br, long long bc) {
    UIAlertController* a = [UIAlertController
        alertControllerWithTitle:@"Mg, RT y comentarios visuales"
        message:@"Solo visual, solo para ti. Llegará a ese número en 24 horas."
        preferredStyle:UIAlertControllerStyleAlert];
    NSArray* placeholders = @[@"Me gusta objetivo (ej. 8300)",
                              @"RT objetivo (ej. 1200)",
                              @"Comentarios objetivo (ej. 300)"];
    NSArray* kinds = @[@"likes", @"retweets", @"comments"];
    for (NSUInteger i = 0; i < [placeholders count]; i++) {
        NSString* ph = [placeholders objectAtIndex:i];
        long long cur = [NFBVisualTweaks targetForStatusID:sid
            kind:[kinds objectAtIndex:i]];
        [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
            [tf setPlaceholder:ph];
            [tf setKeyboardType:UIKeyboardTypeNumberPad];
            if (cur > 0) [tf setText:[@(cur) stringValue]];
        }];
    }
    [a addAction:[UIAlertAction actionWithTitle:@"Guardar"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction* _) {
            NSArray* f = [a textFields];
            [NFBVisualTweaks setTargetForStatusID:sid
                likes:[[[f objectAtIndex:0] text] longLongValue]
                retweets:[[[f objectAtIndex:1] text] longLongValue]
                comments:[[[f objectAtIndex:2] text] longLongValue]
                baseLikes:bl baseRetweets:br baseComments:bc];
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
    if (!NFBIsOwnProfile(self)) return original; // solo tu cuenta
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
- (long long)replyCount {
    long long real = %orig;
    if ([self respondsToSelector:@selector(statusID)]) {
        TFNTwitterStatus* status = (TFNTwitterStatus*)self;
        nfbLastStatusID = (long long)[status statusID];
    }
    nfbLastComments = real;
    long long v = [NFBVisualTweaks visualCountForStatusID:nfbLastStatusID
        kind:@"comments" realCount:real];
    return v >= 0 ? v : real;
}
%end

// Entrada en el menú de los tres puntos del post.
%hook TFNMenuSheetViewController
- (id)initWithActionItems:(NSArray*)items {
    if (![BHTSettings boolForKey:@"visual_post_growth_enabled"] ||
        nfbLastStatusID == 0)
        return %orig;
    long long sid = nfbLastStatusID, bl = nfbLastLikes, br = nfbLastRetweets, bc = nfbLastComments;
    id item = [%c(TFNActionItem)
        actionItemWithTitle:@"Mg, RT y comentarios visuales…"
                  imageName:@"heart_stroke"
                     action:^{
                         NFBPromptTargets(sid, bl, br, bc);
                     }];
    if (!item) return %orig;
        // Primero en el menú: sin bajar ni clicar de más.
    NSMutableArray* newItems = [items mutableCopy] ?: [NSMutableArray array];
    [newItems insertObject:item atIndex:0];
    return %orig([newItems copy]);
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
        message:@"Solo visual y solo en tu cuenta. Subirán poco a poco durante el día."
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
        message:@"Copia de seguidores, me gusta, RT y comentarios ficticios copiada. Pégala donde quieras guardarla."
        preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"Vale" style:UIAlertActionStyleDefault handler:nil]];
    UIViewController* vc = (UIViewController*)self;
    [vc presentViewController:a animated:YES completion:nil];
}
%new
- (void)importVisualBackup:(id)sender {
    UIAlertController* a = [UIAlertController
        alertControllerWithTitle:@"Restaurar copia"
        message:@"Pega tu copia JSON de seguidores, me gusta, RT y comentarios ficticios."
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


// MARK: - Notificaciones falsas visuales (solo locales, en tu pantalla)
// Tarjeta arriba de Notificaciones con lo que han subido tus contadores
// ficticios. No se envía nada ni aparece a nadie más.
%hook T1NotificationsViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    UIViewController* vc = (UIViewController*)self;
    UIView* old = [[vc view] viewWithTag:987654];
    [old removeFromSuperview];
    if (![BHTSettings boolForKey:@"visual_fake_notifications_enabled"]) return;
    NSArray* lines = [NFBVisualTweaks fakeNotificationLines];
    if (![lines count]) return;
    UITextView* card = [[UITextView alloc] initWithFrame:CGRectZero];
    [card setTag:987654];
    [card setEditable:NO];
    [card setScrollEnabled:YES];
    [card setFont:[UIFont systemFontOfSize:14]];
    [card setText:[@"Notificaciones visuales (solo tú)\n"
        stringByAppendingString:[lines componentsJoinedByString:@"\n"]]];
    [card setBackgroundColor:[UIColor secondarySystemBackgroundColor]];
    [card setTextColor:[UIColor labelColor]];
    [[card layer] setCornerRadius:14];
    [card setTranslatesAutoresizingMaskIntoConstraints:NO];
    [[vc view] addSubview:card];
    UILayoutGuide* safe = [[vc view] safeAreaLayoutGuide];
    CGFloat height = MIN(52 + [lines count] * 20, 190);
    [NSLayoutConstraint activateConstraints:@[
        [[card leadingAnchor] constraintEqualToAnchor:[safe leadingAnchor] constant:12],
        [[card trailingAnchor] constraintEqualToAnchor:[safe trailingAnchor] constant:-12],
        [[card topAnchor] constraintEqualToAnchor:[safe topAnchor] constant:8],
        [[card heightAnchor] constraintEqualToConstant:height]
    ]];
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
