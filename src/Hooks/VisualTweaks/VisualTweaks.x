// VisualTweaks.x — hooks visuales (sin compilar/probar en iPhone real)
#import "VisualTweaks.h"
#import "../../Core/BHTSettings.h"
#import "../../Core/BHTBundle.h"
#import <objc/runtime.h>
#import <objc/message.h>
#include <math.h>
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


// MARK: - Seguidores en barra lateral / drawer
// El drawer no usa T1ProfileFriendsFollowingViewModel: pinta el contador
// en una UILabel/TFNAttributedTextView suelta, por eso salían los reales.
// Solo se toca si el contenedor cercano muestra TU @ (y ningún otro @),
// así no se le suben los seguidores a otra cuenta del selector.
static char NFBFollowersOriginalKey;
static char NFBFollowersRewrittenKey;
static char NFBFollowersOriginalAttrKey;
static char NFBFollowersOriginalModelKey;
static BOOL nfbRewritingFollowers = NO;

static NSString* NFBOwnUsername(void) {
    NSString* name = NFBUsernameOf(NFBCurrentAccount());
    if ([name length]) return name;
    NSString* stored = [[NSUserDefaults standardUserDefaults]
        stringForKey:@"visual_verified_username"];
    if ([stored length])
        return [[stored stringByReplacingOccurrencesOfString:@"@" withString:@""]
            lowercaseString];
    return nil;
}
static long long NFBParseCountToken(NSString* token) {
    NSString* t = [[token lowercaseString]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    double mult = 1;
    if ([t hasSuffix:@"mil"]) { mult = 1000; t = [t substringToIndex:[t length] - 3]; }
    else if ([t hasSuffix:@"k"]) { mult = 1000; t = [t substringToIndex:[t length] - 1]; }
    else if ([t hasSuffix:@"m"]) { mult = 1000000; t = [t substringToIndex:[t length] - 1]; }
    else if ([t hasSuffix:@"b"]) { mult = 1000000000; t = [t substringToIndex:[t length] - 1]; }
    t = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (mult > 1) {
        t = [t stringByReplacingOccurrencesOfString:@"," withString:@"."];
        return (long long)llround([t doubleValue] * mult);
    }
    t = [t stringByReplacingOccurrencesOfString:@"." withString:@""];
    t = [t stringByReplacingOccurrencesOfString:@"," withString:@""];
    return [t longLongValue];
}
static NSString* NFBTextOfView(UIView* view) {
    if ([view isKindOfClass:[UILabel class]]) return [(UILabel*)view text];
    if ([view isKindOfClass:[UITextView class]]) return [(UITextView*)view text];
    if ([view respondsToSelector:@selector(textModel)]) {
        id model = ((id (*)(id, SEL))objc_msgSend)(view, @selector(textModel));
        if ([model respondsToSelector:@selector(attributedString)]) {
            id attr = ((id (*)(id, SEL))objc_msgSend)(model,
                @selector(attributedString));
            if ([attr isKindOfClass:[NSAttributedString class]])
                return [(NSAttributedString*)attr string];
        }
    }
    if ([view respondsToSelector:@selector(attributedText)]) {
        id attr = ((id (*)(id, SEL))objc_msgSend)(view, @selector(attributedText));
        if ([attr isKindOfClass:[NSAttributedString class]])
            return [(NSAttributedString*)attr string];
    }
    return [view accessibilityLabel];
}
static void NFBCollectTreeText(UIView* view, NSMutableString* out,
                               int depth, int* budget) {
    if (!view || depth < 0 || *budget <= 0) return;
    (*budget)--;
    NSString* text = NFBTextOfView(view);
    if ([text length]) { [out appendString:@" "]; [out appendString:text]; }
    NSString* aid = [view accessibilityIdentifier];
    if ([aid length]) { [out appendString:@" "]; [out appendString:aid]; }
    for (UIView* sub in [view subviews])
        NFBCollectTreeText(sub, out, depth - 1, budget);
}
static NSString* NFBTreeText(UIView* view) {
    NSMutableString* out = [NSMutableString string];
    int budget = 250;
    NFBCollectTreeText(view, out, 6, &budget);
    return out;
}
static BOOL NFBContainerIsOwnAccount(UIView* view) {
    NSString* own = NFBOwnUsername();
    if (![own length] || !view) return NO;
    UIView* ancestor = view;
    for (int i = 0; i < 7 && ancestor; i++) {
        NSString* tree = [NFBTreeText(ancestor) lowercaseString];
        NSRegularExpression* re = [NSRegularExpression
            regularExpressionWithPattern:@"@([a-z0-9_]{1,30})"
            options:0 error:nil];
        NSMutableSet* handles = [NSMutableSet set];
        for (NSTextCheckingResult* m in
             [re matchesInString:tree options:0
                           range:NSMakeRange(0, [tree length])])
            [handles addObject:[tree substringWithRange:[m rangeAtIndex:1]]];
        if ([handles containsObject:own] && [handles count] == 1) return YES;
        if ([handles count] > 1) return NO; // selector con varias cuentas
        ancestor = [ancestor superview];
    }
    return NO;
}
static BOOL NFBTextHasFollowersWord(NSString* text) {
    NSString* low = [text lowercaseString];
    return [low containsString:@"follower"] ||
           [low containsString:@"seguidor"];
}
// Devuelve el número visual a mostrar, o -1 si este texto no es tu contador.
static long long NFBVisualFollowersShown(UIView* view, NSString* text) {
    if (![BHTSettings boolForKey:@"visual_followers_enabled"]) return -1;
    if (![text length] || [text length] > 120) return -1;
    NSString* low = [text lowercaseString];
    long long real = -1;
    if (NFBTextHasFollowersWord(text)) {
        NSRegularExpression* re = [NSRegularExpression
            regularExpressionWithPattern:
                @"([0-9][0-9.,]*\\s*(?:mil|[kmb])?)\\s+(?:followers?|seguidores|seguidor)\\b"
            options:NSRegularExpressionCaseInsensitive error:nil];
        NSTextCheckingResult* m = [re firstMatchInString:text options:0
            range:NSMakeRange(0, [text length])];
        if (!m) return -1;
        real = NFBParseCountToken([text substringWithRange:[m rangeAtIndex:1]]);
    } else {
        // Contador suelto: número solo, con "Seguidores" en una vista hermana
        // y sin "Siguiendo" en ese mismo contenedor (si no, es ambiguo).
        NSString* trimmed = [text stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSRegularExpression* pure = [NSRegularExpression
            regularExpressionWithPattern:@"^[0-9][0-9.,]*\\s*(?:mil|[kmb])?$"
            options:NSRegularExpressionCaseInsensitive error:nil];
        if (![pure firstMatchInString:trimmed options:0
                                range:NSMakeRange(0, [trimmed length])])
            return -1;
        UIView* parent = [view superview];
        if (!parent) return -1;
        NSString* tree = [NFBTreeText(parent) lowercaseString];
        if (!NFBTextHasFollowersWord(tree) ||
            [tree containsString:@"following"] ||
            [tree containsString:@"siguiendo"])
            return -1;
        real = NFBParseCountToken(trimmed);
    }
    (void)low;
    if (real < 0 || !NFBContainerIsOwnAccount(view)) return -1;
    return [NFBVisualTweaks visualFollowersWithRealCount:real];
}
static NSAttributedString* NFBReplaceFollowersNumber(
        NSAttributedString* attr, long long shown) {
    NSString* text = [attr string];
    NSString* formatted = [NFBVisualTweaks formattedCount:shown];
    NSMutableAttributedString* out = [attr mutableCopy];
    if (NFBTextHasFollowersWord(text)) {
        NSRegularExpression* re = [NSRegularExpression
            regularExpressionWithPattern:
                @"([0-9][0-9.,]*\\s*(?:mil|[kmb])?)(\\s+(?:followers?|seguidores|seguidor)\\b)"
            options:NSRegularExpressionCaseInsensitive error:nil];
        NSTextCheckingResult* m = [re firstMatchInString:text options:0
            range:NSMakeRange(0, [text length])];
        if (!m) return attr;
        [out replaceCharactersInRange:[m rangeAtIndex:1] withString:formatted];
    } else {
        NSRegularExpression* re = [NSRegularExpression
            regularExpressionWithPattern:@"[0-9][0-9.,]*\\s*(?:mil|[kmb])?"
            options:NSRegularExpressionCaseInsensitive error:nil];
        NSTextCheckingResult* m = [re firstMatchInString:text options:0
            range:NSMakeRange(0, [text length])];
        if (!m) return attr;
        [out replaceCharactersInRange:[m range] withString:formatted];
    }
    return [out copy];
}
static void NFBRememberFollowersRewrite(UIView* view, NSString* original,
                                        NSString* rewritten) {
    objc_setAssociatedObject(view, &NFBFollowersOriginalKey, original,
        OBJC_ASSOCIATION_COPY_NONATOMIC);
    objc_setAssociatedObject(view, &NFBFollowersRewrittenKey, rewritten,
        OBJC_ASSOCIATION_COPY_NONATOMIC);
}
static NSString* NFBFollowersSourceText(UIView* view, NSString* current) {
    NSString* rewritten = objc_getAssociatedObject(view,
        &NFBFollowersRewrittenKey);
    NSString* original = objc_getAssociatedObject(view,
        &NFBFollowersOriginalKey);
    if ([rewritten length] && [current isEqualToString:rewritten] &&
        [original length])
        return original;
    return current;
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
// Modo aleatorio: solo en TUS posts (autor = cuenta actual). Si no se
// puede identificar el autor, no se sortea nada.
static BOOL NFBStatusIsOwn(id status) {
    id account = NFBCurrentAccount();
    if (!account || !status) return NO;
    return NFBObjectMatchesAccount(status, NFBUserIDOf(account),
                                   NFBUsernameOf(account), 3);
}
static void NFBEnsureRandom(id status, long long sid,
                            long long bl, long long br, long long bc) {
    if (![BHTSettings boolForKey:@"visual_random_post_enabled"]) return;
    if (!NFBStatusIsOwn(status)) return;
    [NFBVisualTweaks ensureRandomTargetForStatusID:sid
        baseLikes:bl baseRetweets:br baseComments:bc];
}
%hook TFNTwitterStatus
- (long long)retweetCount {
    long long real = %orig;
    if ([self respondsToSelector:@selector(statusID)]) {
        TFNTwitterStatus* status = (TFNTwitterStatus*)self;
        nfbLastStatusID = (long long)[status statusID];
    }
    nfbLastRetweets = real;
    NFBEnsureRandom(self, nfbLastStatusID, nfbLastLikes, nfbLastRetweets, nfbLastComments);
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
    NFBEnsureRandom(self, nfbLastStatusID, nfbLastLikes, nfbLastRetweets, nfbLastComments);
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
    NFBEnsureRandom(self, nfbLastStatusID, nfbLastLikes, nfbLastRetweets, nfbLastComments);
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

// MARK: - Verificación visual (insignia junto a tu @) + seguidores en drawer
static BOOL nfbInBadge = NO;
%hook UILabel
- (void)setText:(NSString*)text {
    UILabel* label = (UILabel*)self;
    if (!nfbRewritingFollowers && [text length]) {
        NSString* source = NFBFollowersSourceText(label, text);
        long long shown = NFBVisualFollowersShown(label, source);
        if (shown >= 0) {
            NSAttributedString* attr = [[NSAttributedString alloc]
                initWithString:source];
            NSString* rewritten = [NFBReplaceFollowersNumber(attr, shown) string];
            if (![rewritten isEqualToString:text]) {
                NFBRememberFollowersRewrite(label, source, rewritten);
                nfbRewritingFollowers = YES;
                %orig(rewritten);
                nfbRewritingFollowers = NO;
                return;
            }
        }
    }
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
- (void)setAttributedText:(NSAttributedString*)text {
    UILabel* label = (UILabel*)self;
    if (!nfbRewritingFollowers && text && [[text string] length]) {
        NSString* source = NFBFollowersSourceText(label, [text string]);
        long long shown = NFBVisualFollowersShown(label, source);
        if (shown >= 0) {
            NSAttributedString* rewritten =
                NFBReplaceFollowersNumber(text, shown);
            if (![[rewritten string] isEqualToString:[text string]]) {
                NFBRememberFollowersRewrite(label, source, [rewritten string]);
                objc_setAssociatedObject(label, &NFBFollowersOriginalAttrKey,
                    text, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                nfbRewritingFollowers = YES;
                %orig(rewritten);
                nfbRewritingFollowers = NO;
                return;
            }
        }
    }
    %orig;
}
- (void)didMoveToWindow {
    %orig;
    UILabel* label = (UILabel*)self;
    // Al entrar en pantalla ya existe la jerarquía del drawer con tu @.
    // Solo etiquetas que puedan ser el contador (no todas: era carísimo).
    NSString* t = [label text];
    if ([label window] && [t length] && [t length] <= 120 &&
        !nfbRewritingFollowers &&
        (NFBTextHasFollowersWord(t) ||
         objc_getAssociatedObject(label, &NFBFollowersOriginalKey)))
        [label setText:t];
}
%end

// El drawer también puede pintar el contador con TFNAttributedTextView.
%hook TFNAttributedTextView
- (void)setTextModel:(id)model {
    UIView* view = (UIView*)self;
    if (!nfbRewritingFollowers && model &&
        [model respondsToSelector:@selector(attributedString)]) {
        id attr = ((id (*)(id, SEL))objc_msgSend)(model,
            @selector(attributedString));
        if ([attr isKindOfClass:[NSAttributedString class]]) {
            NSString* source = NFBFollowersSourceText(view,
                [(NSAttributedString*)attr string]);
            long long shown = NFBVisualFollowersShown(view, source);
            if (shown >= 0) {
                NSAttributedString* rewritten =
                    NFBReplaceFollowersNumber(attr, shown);
                if (![[rewritten string]
                        isEqualToString:[(NSAttributedString*)attr string]]) {
                    NFBRememberFollowersRewrite(view, source,
                        [rewritten string]);
                    Class modelClass = objc_getClass("TFNAttributedTextModel");
                    id newModel = modelClass
                        ? [[modelClass alloc]
                              initWithAttributedString:[rewritten mutableCopy]]
                        : nil;
                    if (newModel) {
                        objc_setAssociatedObject(view,
                            &NFBFollowersOriginalModelKey, model,
                            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                        nfbRewritingFollowers = YES;
                        %orig(newModel);
                        nfbRewritingFollowers = NO;
                        return;
                    }
                }
            }
        }
    }
    %orig;
}
- (void)didMoveToWindow {
    %orig;
    UIView* view = (UIView*)self;
    if ([view window] && !nfbRewritingFollowers &&
        [view respondsToSelector:@selector(textModel)]) {
        id model = ((id (*)(id, SEL))objc_msgSend)(view, @selector(textModel));
        if (model) [view performSelector:@selector(setTextModel:)
                              withObject:model];
    }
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
- (void)showLowerTopButtonsPrompt:(id)sender {
    UIAlertController* a = [UIAlertController
        alertControllerWithTitle:@"Altura botones superiores"
        message:@"Cuánto baja toda la barra superior en bloque: atrás, ajustes, tu foto y filtros/Grok cuando aparecen, sin pisarse (0 a 64). 14 por defecto."
        preferredStyle:UIAlertControllerStyleAlert];
    NSInteger cur = [BHTSettings integerForKey:@"lower_top_buttons_offset"];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"14"];
        [tf setKeyboardType:UIKeyboardTypeNumberPad];
        if (cur > 0) [tf setText:[@(cur) stringValue]];
    }];
    [a addAction:[UIAlertAction actionWithTitle:@"Guardar"
        style:UIAlertActionStyleDefault handler:^(UIAlertAction* _) {
            NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
            UITextField* f = [[a textFields] objectAtIndex:0];
            NSInteger v = [[f text] integerValue];
            if (v < 0) v = 0;
            if (v > 64) v = 64;
            [d setInteger:v forKey:@"lower_top_buttons_offset"];
            [d setBool:YES forKey:@"lower_top_buttons_enabled"];
            [d synchronize];
            for (UIScene* scene in [[UIApplication sharedApplication] connectedScenes]) {
                if (![scene isKindOfClass:[UIWindowScene class]]) continue;
                for (UIWindow* w in [(UIWindowScene*)scene windows])
                    [[[w rootViewController] view] setNeedsLayout];
            }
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

// MARK: - Barra vertical en iPhone normal (engaña a X como la v2 parcheada)
%hook UITraitCollection
- (NSInteger)verticalBarEdge {
    if ([BHTSettings boolForKey:@"vertical_tab_rail"]) return 2; // trailing/derecha
    return %orig;
}
%end

// MARK: - Franja derecha estilo Duo original
// El additionalSafeAreaInsets de la raíz baja el contenido, pero X pinta
// atrás, filtros, foto de perfil, ajustes, Grok, etc. como chrome flotante
// en la franja derecha y ese chrome ignora el inset: por eso no bajaban.
// Aquí se desplaza SOLO ese chrome con un transform. No se toca la
// jerarquía, no se fuerza layout, no hay observador de defaults ni recarga
// de tablas (eso era v3/v4 y congelaba la app).
//
// Proporciones como el Duo original (comparando capturas): en el iPhone
// normal la píldora y los botones van pegados al borde derecho y la foto
// de perfil queda metida en la barra superior. En el original hay más
// aire: la franja derecha es más ancha, la píldora respira del borde y la
// foto va en la franja, debajo de la barra superior. Por eso, con la
// barra vertical activa: todo el chrome de la franja, el botón de
// publicar y la píldora se mueven 12 pt a la izquierda (alineados entre
// sí, sin pisarse), el contenido se estrecha 12 pt por la derecha y 6 por
// la izquierda (ver NFBApplyDuoInsets), y la pila superior de la franja
// baja 36 pt extra además de la altura elegida, así la foto de perfil
// queda debajo de la barra superior y el resto de botones mantiene su
// separación debajo de ella, sin solaparse.
static char nfbTopButtonsAppliedOffsetKey;
static char nfbTopButtonsBaseTransformKey;
static const CGFloat NFBDuoStripLeftShift = -12;
static const CGFloat NFBDuoStripTopExtra = 36;

static CGSize NFBAppliedStripOffset(UIView* target) {
    NSValue* value = objc_getAssociatedObject(
        target, &nfbTopButtonsAppliedOffsetKey);
    return value ? [value CGSizeValue] : CGSizeZero;
}

static BOOL NFBIsRightStripTopChrome(UIView* target, CGSize applied) {
    UIWindow* win = [target window];
    if (!win) return NO;
    CGRect frame = [target convertRect:[target bounds] toView:win];
    // Posición natural, sin nuestro desplazamiento.
    frame.origin.x -= applied.width;
    frame.origin.y -= applied.height;
    CGFloat winWidth = CGRectGetWidth([win bounds]);
    CGFloat winHeight = CGRectGetHeight([win bounds]);
    if (winWidth <= 0 || winHeight <= winWidth) return NO; // solo vertical
    CGFloat width = CGRectGetWidth(frame);
    CGFloat height = CGRectGetHeight(frame);
    if (width < 36 || width > 132 || height < 36 || height > 280) return NO;
    if (CGRectGetMinX(frame) < winWidth - 132) return NO;
    if (CGRectGetMidX(frame) < winWidth - 84) return NO;
    if (CGRectGetMinY(frame) < -20 || CGRectGetMinY(frame) > 460) return NO;
    if (CGRectGetMaxY(frame) > MIN(560.0, winHeight * 0.62)) return NO;
    return YES;
}

// Botón de publicar: redondo, en la franja, justo encima de la píldora.
// Se mueve a la izquierda lo mismo que ella para seguir alineado.
static BOOL NFBIsRightStripComposeChrome(UIView* target, CGSize applied) {
    UIWindow* win = [target window];
    if (!win) return NO;
    CGRect frame = [target convertRect:[target bounds] toView:win];
    frame.origin.x -= applied.width;
    frame.origin.y -= applied.height;
    CGFloat winWidth = CGRectGetWidth([win bounds]);
    CGFloat winHeight = CGRectGetHeight([win bounds]);
    if (winWidth <= 0 || winHeight <= winWidth) return NO;
    CGFloat width = CGRectGetWidth(frame);
    CGFloat height = CGRectGetHeight(frame);
    if (width < 44 || width > 84 || height < 44 || height > 84) return NO;
    if (CGRectGetMinX(frame) < winWidth - 120) return NO;
    if (CGRectGetMidX(frame) < winWidth - 80) return NO;
    CGFloat midY = CGRectGetMidY(frame);
    if (midY < winHeight * 0.48 || midY > winHeight * 0.80) return NO;
    return YES;
}

static BOOL NFBHasNavigationResponder(UIView* view) {
    Class navigationClass = NSClassFromString(@"XNAVNavigationController");
    if (!navigationClass) return NO;
    for (UIResponder* responder = view; responder;
         responder = [responder nextResponder]) {
        if ([responder isKindOfClass:navigationClass]) return YES;
    }
    return NO;
}

// Objetivo a mover: el contenedor de cristal si es el chrome de la franja;
// si el contenedor es ancho (p. ej. agrupa buscador), el propio control.
static UIView* NFBRightStripTargetForView(UIView* view, BOOL* isCompose) {
    if (isCompose) *isCompose = NO;
    Class containerClass = NSClassFromString(@"XDSGlassContainer");
    UIView* control = nil;
    for (UIView* ancestor = view; ancestor; ancestor = [ancestor superview]) {
        if (!control && [ancestor isKindOfClass:[UIControl class]])
            control = ancestor;
        if (containerClass && [ancestor isKindOfClass:containerClass]) {
            CGSize applied = NFBAppliedStripOffset(ancestor);
            if (NFBIsRightStripTopChrome(ancestor, applied))
                return ancestor;
            if (NFBIsRightStripComposeChrome(ancestor, applied)) {
                if (isCompose) *isCompose = YES;
                return ancestor;
            }
            break;
        }
    }
    if (control) {
        CGSize applied = NFBAppliedStripOffset(control);
        BOOL top = NFBIsRightStripTopChrome(control, applied);
        BOOL compose = !top && NFBIsRightStripComposeChrome(control, applied);
        if ((top || compose) &&
            (NFBHasNavigationResponder(control) || containerClass == nil ||
             [view isKindOfClass:[UIControl class]])) {
            if (isCompose) *isCompose = compose;
            return control;
        }
    }
    return nil;
}

static void NFBRestoreStripOffset(UIView* target) {
    NSValue* appliedValue = objc_getAssociatedObject(
        target, &nfbTopButtonsAppliedOffsetKey);
    if (!appliedValue) return;
    CGSize applied = [appliedValue CGSizeValue];
    NSValue* baseValue = objc_getAssociatedObject(
        target, &nfbTopButtonsBaseTransformKey);
    CGAffineTransform base = baseValue
        ? [baseValue CGAffineTransformValue] : [target transform];
    if (!baseValue) {
        base.tx -= applied.width;
        base.ty -= applied.height;
    }
    [target setTransform:base];
    objc_setAssociatedObject(target, &nfbTopButtonsAppliedOffsetKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(target, &nfbTopButtonsBaseTransformKey, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Aplica el desplazamiento respetando el transform que ponga X
// (animaciones, ocultar la barra): si X lo cambia, esa es la nueva base.
static void NFBApplyStripOffset(UIView* target, CGSize offset) {
    NSValue* appliedValue = objc_getAssociatedObject(
        target, &nfbTopButtonsAppliedOffsetKey);
    CGSize applied = appliedValue ? [appliedValue CGSizeValue] : CGSizeZero;
    if (!appliedValue && CGSizeEqualToSize(offset, CGSizeZero)) return;
    NSValue* baseValue = objc_getAssociatedObject(
        target, &nfbTopButtonsBaseTransformKey);
    CGAffineTransform base = baseValue
        ? [baseValue CGAffineTransformValue] : [target transform];
    CGAffineTransform expected = base;
    expected.tx += applied.width;
    expected.ty += applied.height;
    CGAffineTransform current = [target transform];
    if (fabs(current.a - expected.a) > 0.001 ||
        fabs(current.b - expected.b) > 0.001 ||
        fabs(current.c - expected.c) > 0.001 ||
        fabs(current.d - expected.d) > 0.001 ||
        fabs(current.tx - expected.tx) > 0.5 ||
        fabs(current.ty - expected.ty) > 0.5) {
        base = current;
        base.tx -= applied.width;
        base.ty -= applied.height;
    }
    if (CGSizeEqualToSize(offset, CGSizeZero)) {
        [target setTransform:base];
        objc_setAssociatedObject(target, &nfbTopButtonsAppliedOffsetKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, &nfbTopButtonsBaseTransformKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    CGAffineTransform moved = base;
    moved.tx += offset.width;
    moved.ty += offset.height;
    objc_setAssociatedObject(target, &nfbTopButtonsBaseTransformKey,
        [NSValue valueWithCGAffineTransform:base],
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(target, &nfbTopButtonsAppliedOffsetKey,
        [NSValue valueWithCGSize:offset],
        OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (fabs(current.ty - moved.ty) > 0.5 ||
        fabs(current.tx - moved.tx) > 0.5 ||
        fabs(current.a - moved.a) > 0.001 ||
        fabs(current.d - moved.d) > 0.001)
        [target setTransform:moved];
}

static void NFBMoveRightStripTopChrome(UIView* view) {
    if (!view || ![view window]) return;
    BOOL isCompose = NO;
    UIView* target = NFBRightStripTargetForView(view, &isCompose);
    if (!target) {
        // Vista reutilizada fuera de la franja: sin desplazamiento.
        NFBRestoreStripOffset(view);
        return;
    }
    CGSize offset = CGSizeZero;
    if ([BHTSettings boolForKey:@"vertical_tab_rail"]) {
        offset.width = NFBDuoStripLeftShift;
        offset.height = isCompose ? 0
            : [NFBVisualTweaks lowerTopButtonsOffset] + NFBDuoStripTopExtra;
    }
    NFBApplyStripOffset(target, offset);
}

// Píldora de pestañas vertical: menos pegada al borde, como en el Duo.
static void NFBMoveTabPill(UIView* view) {
    if (!view || ![view window]) return;
    UIWindow* win = [view window];
    CGSize applied = NFBAppliedStripOffset(view);
    CGRect frame = [view convertRect:[view bounds] toView:win];
    frame.origin.x -= applied.width;
    frame.origin.y -= applied.height;
    CGFloat winWidth = CGRectGetWidth([win bounds]);
    CGFloat winHeight = CGRectGetHeight([win bounds]);
    BOOL verticalPill = winHeight > winWidth &&
        CGRectGetWidth(frame) >= 44 && CGRectGetWidth(frame) <= 96 &&
        CGRectGetHeight(frame) > 180 &&
        CGRectGetMinX(frame) >= winWidth - 120 &&
        CGRectGetMidY(frame) > winHeight * 0.45;
    if (!verticalPill) {
        NFBRestoreStripOffset(view);
        return;
    }
    CGSize offset = [BHTSettings boolForKey:@"vertical_tab_rail"]
        ? CGSizeMake(NFBDuoStripLeftShift, 0) : CGSizeZero;
    NFBApplyStripOffset(view, offset);
}

// Solo al cambiar tamaño/Duo/altura (firma de NFBApplyDuoInsets): recoloca
// el chrome ya creado sin esperar a que X lo vuelva a maquetar.
static void NFBMoveAllRightStripTopChrome(UIWindow* win) {
    if (!win) return;
    Class containerClass = NSClassFromString(@"XDSGlassContainer");
    Class buttonClass = NSClassFromString(@"XDSButton");
    Class barButtonClass = NSClassFromString(@"TFNBarButtonItemButton");
    Class avatarClass = NSClassFromString(@"TFNAvatarImageView");
    Class tuiAvatarClass = NSClassFromString(@"TUIAvatarImageView");
    Class tabBarClass = NSClassFromString(@"_TtC11XNavigation10TabBarView");
    NSMutableArray* pending = [NSMutableArray arrayWithObject:win];
    NSUInteger budget = 3000;
    while ([pending count] && budget > 0) {
        UIView* view = [pending lastObject];
        [pending removeLastObject];
        budget--;
        if (tabBarClass && [view isKindOfClass:tabBarClass])
            NFBMoveTabPill(view);
        else if ((containerClass && [view isKindOfClass:containerClass]) ||
            (buttonClass && [view isKindOfClass:buttonClass]) ||
            (barButtonClass && [view isKindOfClass:barButtonClass]) ||
            (avatarClass && [view isKindOfClass:avatarClass]) ||
            (tuiAvatarClass && [view isKindOfClass:tuiAvatarClass]))
            NFBMoveRightStripTopChrome(view);
        [pending addObjectsFromArray:[view subviews]];
    }
}

// MARK: - Proporción Duo segura + altura manual de la barra superior
// Como en la v2 que funcionaba: additionalSafeAreaInsets en la raíz para
// el contenido, más el transform de arriba para el chrome de la franja
// derecha. Sin franjas negras pintadas, sin observador de defaults, sin
// recargar tablas y sin tocar la jerarquía (eso era v3/v4 y congelaba).
// Duo reparte la franja 78% arriba / 22% abajo (contenido hacia abajo,
// una mano), con topes. Salida segura: triple toque con tres dedos.
static BOOL nfbDuoEscapeInstalled = NO;
static NSString* nfbLastInsetSignature = nil;
static void NFBApplyDuoInsets(UIViewController* vc) {
    if (!vc) return;
    UIWindow* win = [[vc view] window];
    if (!win || [win rootViewController] != vc) return;
    CGSize size = [[vc view] bounds].size;
    if (size.width <= 0 || size.height <= size.width) return; // solo vertical
    BOOL duo = [BHTSettings boolForKey:@"duo_aspect_enabled"];
    BOOL rail = [BHTSettings boolForKey:@"vertical_tab_rail"];
    CGFloat lower = [NFBVisualTweaks lowerTopButtonsOffset];
    NSString* signature = [NSString stringWithFormat:@"%.0fx%.0f-%d-%d-%.0f",
        size.width, size.height, duo, rail, lower];
    if ([signature isEqualToString:nfbLastInsetSignature]) return;
    nfbLastInsetSignature = [signature copy];
    CGFloat topInset = lower, bottomInset = 0;
    if (duo) {
        CGFloat wanted = size.width * 1.42;
        CGFloat total = MIN(MAX(0, size.height - wanted), 144);
        topInset += MIN(total * 0.78, 104);
        bottomInset = MIN(total * 0.22, 40);
    }
    // Con la barra vertical, el contenido respira como en el Duo original:
    // 6 pt más por la izquierda y 12 por la derecha, que ensanchan la
    // franja donde van la píldora y los botones (desplazados lo mismo).
    CGFloat leftInset = rail ? 6 : 0;
    CGFloat rightInset = rail ? 12 : 0;
    UIEdgeInsets cur = [vc additionalSafeAreaInsets];
    if (fabs(cur.top - topInset) > 1 || fabs(cur.bottom - bottomInset) > 1 ||
        fabs(cur.left - leftInset) > 1 || fabs(cur.right - rightInset) > 1) {
        cur.top = topInset;
        cur.bottom = bottomInset;
        cur.left = leftInset;
        cur.right = rightInset;
        [vc setAdditionalSafeAreaInsets:cur];
    }
    NFBMoveAllRightStripTopChrome(win);
    if (duo && !nfbDuoEscapeInstalled) {
        nfbDuoEscapeInstalled = YES;
        UITapGestureRecognizer* escape = [[UITapGestureRecognizer alloc]
            initWithTarget:[NFBVisualTweaks class]
                    action:@selector(duoEscapeTapped:)];
        [escape setNumberOfTouchesRequired:3];
        [escape setNumberOfTapsRequired:3];
        [escape setCancelsTouchesInView:NO];
        [win addGestureRecognizer:escape];
    }
}
%hook UIViewController
- (void)viewDidLayoutSubviews {
    %orig;
    NFBApplyDuoInsets((UIViewController*)self);
}
%end

// Chrome nuevo o remaquetado (atrás, filtros, ajustes, Grok, foto de
// perfil...): se recoloca en su propio layout, sin forzar nada más.
%hook XDSGlassContainer
- (void)layoutSubviews {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
- (void)didMoveToWindow {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
%end

%hook XDSButton
- (void)layoutSubviews {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
- (void)didMoveToWindow {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
%end

%hook TFNBarButtonItemButton
- (void)layoutSubviews {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
- (void)didMoveToWindow {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
%end

%hook TFNAvatarImageView
- (void)layoutSubviews {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
- (void)didMoveToWindow {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
%end

%hook TUIAvatarImageView
- (void)layoutSubviews {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
- (void)didMoveToWindow {
    %orig;
    NFBMoveRightStripTopChrome((UIView*)self);
}
%end

%hook _TtC11XNavigation10TabBarView
- (void)layoutSubviews {
    %orig;
    NFBMoveTabPill((UIView*)self);
}
- (void)didMoveToWindow {
    %orig;
    NFBMoveTabPill((UIView*)self);
}
%end

%ctor {
    %init;
}
