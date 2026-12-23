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
        message:@"Cuánto baja toda la barra superior en bloque: atrás, ajustes, tu foto y filtros/Grok cuando aparecen, sin pisarse (0 a 40). 14 por defecto. Cierra y abre X para aplicarlo."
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
            if (v > 40) v = 40;
            [d setInteger:v forKey:@"lower_top_buttons_offset"];
            [d setBool:YES forKey:@"lower_top_buttons_enabled"];
            [d synchronize];
            // Sin relayout en vivo (v6 peleaba con el layout de X):
            // se aplica al cerrar y abrir X.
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

// MARK: - Bajar solo el chrome superior de la franja derecha (v7 segura)
// v6 rompió la pantalla (captura 05:40): píldora y botón + cortados por
// la derecha y un enorme hueco blanco arriba. Causas probables, en orden:
//  1) Transform persistente sobre la píldora de pestañas y el botón de
//     publicar, que X posiciona/anima con su propio transform: cada
//     layout recapturaba el transform ya movido como nueva "base" y el
//     desplazamiento se acumulaba/peleaba con X hasta sacarlos de pantalla.
//  2) additionalSafeAreaInsets laterales (6 izda / 12 dcha): X deriva el
//     ancho/posición de la franja vertical del safe area, así que tocar
//     los lados mueve la píldora y el contenido de forma impredecible.
//  3) Hueco blanco: duo_aspect persistido de v2/v5 (+104 pt arriba) se
//     SUMABA a la altura de botones elegida (hasta 64) = hasta 168 pt de
//     inset superior, con las pestañas a mitad de pantalla.
// v7, conservador a propósito:
//  - Nada de píldora, nada de botón +, nada de desplazamiento horizontal,
//    nada de insets laterales, nada de +36 extra. La píldora se queda
//    donde la ponga X (como en v2/v5, que funcionaban).
//  - Solo desplazamiento VERTICAL, solo de botones sueltos de cristal de
//    la franja derecha (atrás/ajustes/Grok...), por la altura elegida.
//    La foto de perfil de la cabecera NO se transforma: baja con el
//    contenido vía inset, como en v5 (transformarla la despegaba de su fila).
//  - Anti-deriva: la base se captura una sola vez. Si X cambia el
//    transform (animación/ocultar barra), no se recaptura ni se pelea:
//    se espera a que vuelva a la base o a lo esperado. Nunca se restaura
//    un transform ajeno al fallar la detección.
//  - Sin jerarquía nueva, sin franjas pintadas, sin observador de
//    defaults, sin recargar tablas (eso era v3/v4 y congelaba).
static char nfbTopButtonsAppliedOffsetKey;
static char nfbTopButtonsBaseTransformKey;

static CGFloat NFBAppliedTopOffset(UIView* target) {
    NSNumber* value = objc_getAssociatedObject(
        target, &nfbTopButtonsAppliedOffsetKey);
    return value ? [value doubleValue] : 0;
}


// Foto grande de perfil / cabecera con banner: nunca se desplaza.
// Si un contenedor contiene un avatar grande (>56 pt) o cuelga de una
// vista de perfil/banner, queda fuera aunque cumpla la geometría de la
// franja. Así la foto conserva su solape sobre el banner.
static BOOL NFBContainsLargeAvatar(UIView* view, int* budget) {
    if (!view || *budget <= 0) return NO;
    (*budget)--;
    NSString* cls = NSStringFromClass([view class]);
    CGSize sz = [view bounds].size;
    if ([cls containsString:@"Avatar"] && (sz.width > 56 || sz.height > 56))
        return YES;
    for (UIView* sub in [view subviews])
        if (NFBContainsLargeAvatar(sub, budget)) return YES;
    return NO;
}
static BOOL NFBIsProfileHeaderChrome(UIView* target) {
    int budget = 200;
    if (NFBContainsLargeAvatar(target, &budget)) return YES;
    for (UIView* a = target; a; a = [a superview]) {
        NSString* cls = NSStringFromClass([a class]);
        if ([cls containsString:@"ProfileHeader"] ||
            [cls containsString:@"ProfileBanner"] ||
            [cls containsString:@"BannerView"])
            return YES;
    }
    return NO;
}

// Botón suelto de la franja derecha, en su posición natural (sin nuestro
// desplazamiento). Contenedores agrupados/anchos quedan fuera: si agrupa
// buscador o cabecera, no se toca.
static BOOL NFBIsRightStripTopChrome(UIView* target) {
    UIWindow* win = [target window];
    if (!win) return NO;
    CGRect frame = [target convertRect:[target bounds] toView:win];
    frame.origin.y -= NFBAppliedTopOffset(target);
    CGFloat winWidth = CGRectGetWidth([win bounds]);
    CGFloat winHeight = CGRectGetHeight([win bounds]);
    if (winWidth <= 0 || winHeight <= winWidth) return NO; // solo vertical
    CGFloat width = CGRectGetWidth(frame);
    CGFloat height = CGRectGetHeight(frame);
    if (width < 36 || width > 80 || height < 36 || height > 80) return NO;
    if (CGRectGetMinX(frame) < winWidth - 96) return NO;
    if (CGRectGetMidX(frame) < winWidth - 64) return NO;
    if (CGRectGetMinY(frame) < -20 || CGRectGetMinY(frame) > 420) return NO;
    if (CGRectGetMaxY(frame) > MIN(500.0, winHeight * 0.55)) return NO;
    if (NFBIsProfileHeaderChrome(target)) return NO;
    return YES;
}

// Objetivo: el contenedor de cristal si es un botón suelto de la franja;
// si el contenedor no lo es, no se baja al hijo (evita doble desplazamiento).
static UIView* NFBRightStripTargetForView(UIView* view) {
    Class containerClass = NSClassFromString(@"XDSGlassContainer");
    Class barButtonClass = NSClassFromString(@"TFNBarButtonItemButton");
    for (UIView* ancestor = view; ancestor; ancestor = [ancestor superview]) {
        if (containerClass && [ancestor isKindOfClass:containerClass])
            return NFBIsRightStripTopChrome(ancestor) ? ancestor : nil;
        if (barButtonClass && [ancestor isKindOfClass:barButtonClass] &&
            ancestor == view)
            return NFBIsRightStripTopChrome(ancestor) ? ancestor : nil;
    }
    return nil;
}

static BOOL NFBTransformClose(CGAffineTransform a, CGAffineTransform b) {
    return fabs(a.a - b.a) <= 0.001 && fabs(a.b - b.b) <= 0.001 &&
           fabs(a.c - b.c) <= 0.001 && fabs(a.d - b.d) <= 0.001 &&
           fabs(a.tx - b.tx) <= 0.5 && fabs(a.ty - b.ty) <= 0.5;
}

// Solo vertical y sin deriva: base capturada una vez; si X mueve el
// transform por su cuenta, esta pasada no toca nada.
static void NFBApplyTopOffset(UIView* target, CGFloat offset) {
    NSNumber* appliedValue = objc_getAssociatedObject(
        target, &nfbTopButtonsAppliedOffsetKey);
    NSValue* baseValue = objc_getAssociatedObject(
        target, &nfbTopButtonsBaseTransformKey);
    CGAffineTransform current = [target transform];
    if (!appliedValue || !baseValue) {
        if (offset == 0) return;
        CGAffineTransform moved = current;
        moved.ty += offset;
        objc_setAssociatedObject(target, &nfbTopButtonsBaseTransformKey,
            [NSValue valueWithCGAffineTransform:current],
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, &nfbTopButtonsAppliedOffsetKey,
            @(offset), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [target setTransform:moved];
        return;
    }
    CGFloat applied = [appliedValue doubleValue];
    CGAffineTransform base = [baseValue CGAffineTransformValue];
    CGAffineTransform expected = base;
    expected.ty += applied;
    if (!NFBTransformClose(current, expected) &&
        !NFBTransformClose(current, base))
        return; // X está animando/moviendo esto: no pelear ni recapturar
    if (offset == 0) {
        if (NFBTransformClose(current, expected))
            [target setTransform:base];
        objc_setAssociatedObject(target, &nfbTopButtonsAppliedOffsetKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, &nfbTopButtonsBaseTransformKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (applied == offset && NFBTransformClose(current, expected)) return;
    CGAffineTransform moved = base;
    moved.ty += offset;
    objc_setAssociatedObject(target, &nfbTopButtonsAppliedOffsetKey,
        @(offset), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [target setTransform:moved];
}

static void NFBMoveRightStripTopChrome(UIView* view) {
    if (!view || ![view window]) return;
    UIView* target = NFBRightStripTargetForView(view);
    if (!target) {
        // Si esta vista (o su contenedor) llevaba nuestro desplazamiento
        // y ahora queda excluida (p. ej. foto grande de perfil), se quita.
        for (UIView* a = view; a; a = [a superview])
            if (objc_getAssociatedObject(a, &nfbTopButtonsAppliedOffsetKey))
                NFBApplyTopOffset(a, 0);
        return;
    }
    CGFloat offset = [BHTSettings boolForKey:@"vertical_tab_rail"]
        ? [NFBVisualTweaks lowerTopButtonsOffset] : 0;
    NFBApplyTopOffset(target, offset);
}

// Solo al cambiar tamaño/Duo/altura (firma de NFBApplyDuoInsets): recoloca
// el chrome ya creado sin esperar a que X lo vuelva a maquetar.
static void NFBMoveAllRightStripTopChrome(UIWindow* win) {
    if (!win) return;
    Class containerClass = NSClassFromString(@"XDSGlassContainer");
    Class barButtonClass = NSClassFromString(@"TFNBarButtonItemButton");
    NSMutableArray* pending = [NSMutableArray arrayWithObject:win];
    NSUInteger budget = 3000;
    while ([pending count] && budget > 0) {
        UIView* view = [pending lastObject];
        [pending removeLastObject];
        budget--;
        if ((containerClass && [view isKindOfClass:containerClass]) ||
            (barButtonClass && [view isKindOfClass:barButtonClass]))
            NFBMoveRightStripTopChrome(view);
        [pending addObjectsFromArray:[view subviews]];
    }
}

// MARK: - Proporción Duo (opt-in v7) + altura manual de la barra superior
// Como en la v2 que funcionaba: additionalSafeAreaInsets en la raíz para
// el contenido, más el transform vertical de arriba para el chrome de la
// franja derecha. Cambios v7 frente a v6:
//  - La proporción Duo guardada en v2/v5 (duo_aspect_enabled) NO se lee:
//    queda guardada tal cual, sin borrar, pero no se aplica. La v7 usa
//    una clave nueva (duo_aspect_v7_enabled, apagada por defecto) para
//    que Borja la reactive a propósito tras comprobar que la base va
//    bien, en vez de heredar el hueco blanco de la captura de las 05:40.
//  - Duo y altura ya no se suman: el inset superior es el mayor de los
//    dos, no duo (+104) + altura (hasta 64).
//  - Sin insets laterales: izquierda/derecha no se tocan (v6 los ponía
//    a 6/12 y la píldora acabó cortada por la derecha).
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
    BOOL duo = [BHTSettings boolForKey:@"duo_aspect_v7_enabled"];
    BOOL rail = [BHTSettings boolForKey:@"vertical_tab_rail"];
    CGFloat lower = [NFBVisualTweaks lowerTopButtonsOffset];
    NSString* signature = [NSString stringWithFormat:@"%p-%.0fx%.0f-%d-%d-%.0f",
        vc, size.width, size.height, duo, rail, lower];
    if ([signature isEqualToString:nfbLastInsetSignature]) return;
    nfbLastInsetSignature = [signature copy];
    // La altura de botones NO se aplica como inset de contenido: eso
    // bajaba la foto grande del perfil mientras el banner quedaba fijo
    // arriba y se perdía el solape. Solo Duo (opt-in, apagado por
    // defecto) usa inset superior.
    CGFloat topInset = 0, bottomInset = 0;
    if (duo) {
        CGFloat wanted = size.width * 1.42;
        CGFloat total = MIN(MAX(0, size.height - wanted), 144);
        topInset = MIN(total * 0.78, 104);
        bottomInset = MIN(total * 0.22, 40);
    }
    UIEdgeInsets cur = [vc additionalSafeAreaInsets];
    if (fabs(cur.top - topInset) > 1 || fabs(cur.bottom - bottomInset) > 1) {
        cur.top = topInset;
        cur.bottom = bottomInset;
        // cur.left / cur.right intactos a propósito (ver arriba).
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
// Info de chat (perfil dentro del chat: fotos, alias...): la fila
// Perfil/Llamar/Video/Más se maqueta a ancho completo y se corta por
// ambos lados dentro de la zona Duo.
//
// FREEZE de v9 (causa probable, corregida aquí): la versión anterior
// hacía setFrame sobre esa fila desde viewDidLayoutSubviews, en cada
// layout y recorriendo hasta 1500 vistas. La fila la manda AutoLayout:
// al siguiente pase X la devolvía a su sitio, nosotros la volvíamos a
// poner, y ese ping-pong de layout saturaba el hilo principal a los
// pocos segundos (freeze, cerrar, y otra vez) sin que la fila se
// quedara encajada. Lo mismo podía pasar con el inset del modal si X
// lo reseteaba en cada layout.
//
// Ahora, conservador e idempotente:
//  - Nada de setFrame ni de pelear con AutoLayout. La fila se encaja
//    con un transform de escala uniforme (los círculos no se deforman)
//    centrado en la zona Duo. Un transform no dispara layout, así que
//    no puede crear bucle.
//  - Una sola vez por fila (marca asociada): si X resetea el transform,
//    no se reaplica ni se pelea.
//  - El barrido está acotado: solo pantallas de chat/mensajes o
//    modales, máximo 800 vistas y máximo 8 pasadas por pantalla y
//    tamaño; en cuanto la fila queda encajada no se vuelve a recorrer.
//  - El inset del modal fullscreen se pone una sola vez por VC y solo
//    si falta (sin doble estrechamiento: la tarjeta ya se adaptaba).
// Sin tocar raíz/píldora/botones ni foto/banner.
static char nfbDuoInsetDoneKey;
static char nfbChatRowScanKey;
static char nfbChatRowFixedKey;
static void NFBConstrainPresentedToDuoZone(UIViewController* vc) {
    if (![BHTSettings boolForKey:@"vertical_tab_rail"]) return;
    if (objc_getAssociatedObject(vc, &nfbDuoInsetDoneKey)) return;
    UIView* root = [vc view];
    UIWindow* win = [root window];
    if (!win || [win rootViewController] == vc) return;
    if (![vc presentingViewController]) return; // solo modales
    UIModalPresentationStyle style = [vc modalPresentationStyle];
    if (style != UIModalPresentationFullScreen &&
        style != UIModalPresentationOverFullScreen) return;
    CGFloat strip = [[[win rootViewController] view] safeAreaInsets].right;
    if (strip <= 20) return;
    // Una vez y ya: aunque X resetee el inset, no se vuelve a poner
    // (ponerlo en cada layout es un bucle de relayout).
    objc_setAssociatedObject(vc, &nfbDuoInsetDoneKey, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if ([root safeAreaInsets].right >= strip - 4) return; // ya en zona Duo
    UIEdgeInsets cur = [vc additionalSafeAreaInsets];
    if (cur.right < strip - 1) {
        cur.right = strip;
        [vc setAdditionalSafeAreaInsets:cur];
    }
}
static BOOL NFBIsChatActionRow(UIView* view) {
    // Pre-chequeo barato: fila de 4 acciones, no una celda del timeline.
    NSUInteger subs = [[view subviews] count];
    if (subs < 3 || subs > 8) return NO;
    NSString* tree = [NFBTreeText(view) lowercaseString];
    int hits = 0;
    if ([tree containsString:@"perfil"] || [tree containsString:@"profile"]) hits++;
    if ([tree containsString:@"llamar"] || [tree containsString:@"call"]) hits++;
    if ([tree containsString:@"video"] || [tree containsString:@"vídeo"]) hits++;
    if ([tree containsString:@"más"] || [tree containsString:@"more"]) hits++;
    return hits >= 3;
}
static void NFBFitChatActionRow(UIViewController* vc) {
    if (![BHTSettings boolForKey:@"vertical_tab_rail"]) return;
    UIView* root = [vc view];
    UIWindow* win = [root window];
    if (!win || [win rootViewController] == vc) return;
    // Solo pantallas de chat/mensajes o modales: no recorrer el timeline.
    NSString* vcCls = NSStringFromClass([vc class]);
    if (![vc presentingViewController] &&
        ![vcCls containsString:@"Message"] &&
        ![vcCls containsString:@"Chat"] &&
        ![vcCls containsString:@"Conversation"] &&
        ![vcCls containsString:@"DirectMessage"]) return;
    CGFloat boundsWidth = CGRectGetWidth([root bounds]);
    CGFloat strip = [[[win rootViewController] view] safeAreaInsets].right;
    if (boundsWidth <= 0 || strip <= 20) return;
    // Zona Duo: el safe area si ya la respeta; si esta pantalla ocupa
    // todo el ancho (push sin inset de franja), la zona es la pantalla
    // menos la franja. Sin doble estrechamiento: solo se usa para
    // centrar/escalar la fila, no se añade ningún inset nuevo aquí.
    CGRect visible = [[root safeAreaLayoutGuide] layoutFrame];
    if (CGRectGetWidth(visible) >= boundsWidth - 20)
        visible = CGRectMake(0, 0, boundsWidth - strip,
                             CGRectGetHeight([root bounds]));
    CGFloat visibleWidth = CGRectGetWidth(visible);
    if (visibleWidth <= 0) return;
    // Acotado: máximo 8 barridos por pantalla y tamaño. La fila puede
    // tardar unos layouts en aparecer; pasado eso, no se insiste.
    NSString* scanSig = [NSString stringWithFormat:@"%.0fx%.0f",
        boundsWidth, CGRectGetHeight([root bounds])];
    NSMutableDictionary* scan = objc_getAssociatedObject(vc, &nfbChatRowScanKey);
    if (!scan) {
        scan = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(vc, &nfbChatRowScanKey, scan,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if ([[scan objectForKey:@"done"] isEqualToString:scanSig]) return;
    int attempts = [[scan objectForKey:scanSig] intValue];
    if (attempts >= 8) return;
    [scan setObject:@(attempts + 1) forKey:scanSig];
    NSMutableArray* pending = [NSMutableArray arrayWithObject:root];
    NSUInteger budget = 800;
    while ([pending count] && budget > 0) {
        UIView* view = [pending lastObject];
        [pending removeLastObject];
        budget--;
        [pending addObjectsFromArray:[view subviews]];
        if (view == root || ![view superview]) continue;
        if ([view isKindOfClass:[UIScrollView class]]) continue;
        NSString* cls = NSStringFromClass([view class]);
        if ([cls containsString:@"Carousel"] ||
            [cls containsString:@"TabBar"]) continue;
        if (objc_getAssociatedObject(view, &nfbChatRowFixedKey)) continue;
        if (!CGAffineTransformIsIdentity([view transform]) ||
            !CGAffineTransformIsIdentity([[view superview] transform]))
            continue;
        CGRect frame = [view convertRect:[view bounds] toView:root];
        CGFloat width = CGRectGetWidth(frame);
        CGFloat height = CGRectGetHeight(frame);
        if (height < 50 || height > 180) continue;
        if (width <= visibleWidth - 36) continue;
        if (fabs(CGRectGetMidX(frame) - CGRectGetMidX(visible)) >= 64 &&
            fabs(CGRectGetMidX(frame) - boundsWidth / 2) >= 64) continue;
        if (!NFBIsChatActionRow(view)) continue;
        if (NFBIsProfileHeaderChrome(view)) continue;
        // Encajar dentro de la zona Duo con márgenes de 16, escala
        // uniforme y centrada. Transform una sola vez: no dispara
        // layout y AutoLayout no lo deshace en el siguiente pase.
        CGFloat targetW = visibleWidth - 32;
        CGFloat scale = targetW / width;
        if (scale > 1) scale = 1;
        if (scale < 0.6) continue; // demasiado pequeña: no es esta fila
        CGFloat dx = CGRectGetMidX(visible) - CGRectGetMidX(frame);
        CGAffineTransform t = CGAffineTransformMakeScale(scale, scale);
        t.tx = dx;
        objc_setAssociatedObject(view, &nfbChatRowFixedKey, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [view setTransform:t];
        [scan setObject:scanSig forKey:@"done"];
        return;
    }
}

// Foto grande de perfil solapando el banner, de verdad: quitar el inset
// no bastó (en el vídeo la foto queda bajo el banner). Se localizan
// banner y foto grande en la cabecera y, solo si el solape se ha perdido
// (<12 pt), la foto sube lo justo para solapar ~un tercio, y su capa va
// por encima de la del banner (zPosition, sin tocar jerarquía). Si el
// solape natural ya es correcto, no se toca nada y se retira lo nuestro.
// Anti-deriva como en los botones: base capturada una vez; si X anima el
// transform (colapso de cabecera al hacer scroll), no se pelea.
static char nfbAvatarOverlapShiftKey;
static char nfbAvatarOverlapBaseKey;
static void NFBFixProfileAvatarOverlap(UIViewController* vc) {
    if (![BHTSettings boolForKey:@"vertical_tab_rail"]) return;
    UIView* root = [vc view];
    UIWindow* win = [root window];
    if (!win || [win rootViewController] == vc) return;
    // Solo pantallas de perfil: no recorrer cada layout de la app.
    NSString* vcCls = NSStringFromClass([vc class]);
    if (![vcCls containsString:@"Profile"] &&
        ![vcCls containsString:@"User"] &&
        ![vcCls containsString:@"Account"]) return;
    CGRect visible = [[root safeAreaLayoutGuide] layoutFrame];
    CGFloat visibleWidth = CGRectGetWidth(visible);
    if (visibleWidth <= 0) return;
    UIView* banner = nil;
    CGRect bannerFrame = CGRectZero;
    UIView* avatar = nil;
    CGRect avatarFrame = CGRectZero;
    NSMutableArray* pending = [NSMutableArray arrayWithObject:root];
    NSUInteger budget = 2000;
    while ([pending count] && budget > 0) {
        UIView* view = [pending lastObject];
        [pending removeLastObject];
        budget--;
        [pending addObjectsFromArray:[view subviews]];
        if (view == root || [view isHidden] || [view alpha] < 0.05) continue;
        CGRect frame = [view convertRect:[view bounds] toView:root];
        CGFloat w = CGRectGetWidth(frame);
        CGFloat h = CGRectGetHeight(frame);
        NSString* cls = NSStringFromClass([view class]);
        BOOL isBanner = [cls containsString:@"Banner"] ||
            ([view isKindOfClass:[UIImageView class]] &&
             w >= visibleWidth * 0.8 && h >= 70 && h <= 240 &&
             CGRectGetMinY(frame) <= CGRectGetMinY(visible) + 90);
        if (isBanner && w >= visibleWidth * 0.7 && h >= 60 && h <= 260 &&
            (!banner || w > CGRectGetWidth(bannerFrame))) {
            banner = view; bannerFrame = frame;
            continue;
        }
        BOOL round = [[view layer] cornerRadius] >= w * 0.38;
        BOOL avatarCls = [cls containsString:@"Avatar"] ||
            [cls containsString:@"ProfileImage"];
        if (w >= 64 && w <= 140 && h >= 64 && h <= 140 &&
            fabs(w - h) <= 8 && (round || avatarCls) &&
            CGRectGetMinX(frame) < CGRectGetMinX(visible) + visibleWidth * 0.45 &&
            (!avatar || w > CGRectGetWidth(avatarFrame))) {
            avatar = view; avatarFrame = frame;
        }
    }
    if (!banner || !avatar || avatar == banner) return;
    // La foto debe estar junto al borde inferior del banner; si está en
    // otra zona (cabecera colapsada, otra pantalla), no es esta foto.
    CGFloat bannerBottom = CGRectGetMaxY(bannerFrame);
    NSNumber* shiftValue = objc_getAssociatedObject(
        avatar, &nfbAvatarOverlapShiftKey);
    CGFloat appliedShift = shiftValue ? [shiftValue doubleValue] : 0;
    CGFloat naturalTop = CGRectGetMinY(avatarFrame) + appliedShift;
    if (naturalTop < bannerBottom - 80 || naturalTop > bannerBottom + 48)
        return;
    CGFloat overlap = bannerBottom - naturalTop;
    CGFloat desiredOverlap = MIN(32.0, CGRectGetHeight(avatarFrame) * 0.36);
    CGFloat shift = 0;
    if (overlap < 12)
        shift = MIN(MAX(naturalTop - (bannerBottom - desiredOverlap), 0), 56);
    NSValue* baseValue = objc_getAssociatedObject(
        avatar, &nfbAvatarOverlapBaseKey);
    CGAffineTransform current = [avatar transform];
    if (!baseValue) {
        if (shift == 0) {
            // Solape natural correcto: solo asegurar que va por encima.
            if ([[avatar layer] zPosition] <= [[banner layer] zPosition])
                [[avatar layer] setZPosition:[[banner layer] zPosition] + 1];
            return;
        }
        objc_setAssociatedObject(avatar, &nfbAvatarOverlapBaseKey,
            [NSValue valueWithCGAffineTransform:current],
            OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(avatar, &nfbAvatarOverlapShiftKey,
            @(shift), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CGAffineTransform moved = current;
        moved.ty -= shift;
        [avatar setTransform:moved];
    } else {
        CGAffineTransform base = [baseValue CGAffineTransformValue];
        CGAffineTransform expected = base;
        expected.ty -= appliedShift;
        if (!NFBTransformClose(current, expected) &&
            !NFBTransformClose(current, base))
            return; // X está animando la cabecera: no pelear
        if (shift == 0) {
            if (NFBTransformClose(current, expected))
                [avatar setTransform:base];
            objc_setAssociatedObject(avatar, &nfbAvatarOverlapShiftKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            objc_setAssociatedObject(avatar, &nfbAvatarOverlapBaseKey, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else if (fabs(shift - appliedShift) > 1 ||
                   !NFBTransformClose(current, expected)) {
            CGAffineTransform moved = base;
            moved.ty -= shift;
            objc_setAssociatedObject(avatar, &nfbAvatarOverlapShiftKey,
                @(shift), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [avatar setTransform:moved];
        }
    }
    if ([[avatar layer] zPosition] <= [[banner layer] zPosition])
        [[avatar layer] setZPosition:[[banner layer] zPosition] + 1];
}
%hook UIViewController
- (void)viewDidLayoutSubviews {
    %orig;
    NFBApplyDuoInsets((UIViewController*)self);
    NFBConstrainPresentedToDuoZone((UIViewController*)self);
    NFBFitChatActionRow((UIViewController*)self);
    NFBFixProfileAvatarOverlap((UIViewController*)self);
}
%end

// Chrome nuevo o remaquetado (atrás, filtros, ajustes, Grok...): se
// recoloca en su propio layout, sin forzar nada más. Sin hooks en la
// píldora de pestañas, el botón de publicar, botones genéricos ni
// avatares: eso es lo que rompió v6 y lo que despegaba la foto de su fila.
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

%ctor {
    %init;
}
