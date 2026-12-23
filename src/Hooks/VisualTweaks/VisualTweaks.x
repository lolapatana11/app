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
    id host = ((id (*)(id, SEL))(void*)objc_msgSend)((id)hostClass,
        @selector(sharedHostViewController));
    if (![host respondsToSelector:@selector(currentAccount)]) return nil;
    return ((id (*)(id, SEL))(void*)objc_msgSend)(host, @selector(currentAccount));
}
static long long NFBUserIDOf(id obj) {
    if (obj && [obj respondsToSelector:@selector(userID)])
        return ((long long (*)(id, SEL))(void*)objc_msgSend)(obj, @selector(userID));
    return 0;
}
static NSString* NFBUsernameOf(id obj) {
    for (NSString* key in @[@"username", @"screenName", @"displayUsername"]) {
        SEL sel = NSSelectorFromString(key);
        if (obj && [obj respondsToSelector:sel]) {
            id v = ((id (*)(id, SEL))(void*)objc_msgSend)(obj, sel);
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
            id child = ((id (*)(id, SEL))(void*)objc_msgSend)(obj, sel);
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
        id model = ((id (*)(id, SEL))(void*)objc_msgSend)(view, @selector(textModel));
        if ([model respondsToSelector:@selector(attributedString)]) {
            id attr = ((id (*)(id, SEL))(void*)objc_msgSend)(model,
                @selector(attributedString));
            if ([attr isKindOfClass:[NSAttributedString class]])
                return [(NSAttributedString*)attr string];
        }
    }
    if ([view respondsToSelector:@selector(attributedText)]) {
        id attr = ((id (*)(id, SEL))(void*)objc_msgSend)(view, @selector(attributedText));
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
    if (!nfbRewritingFollowers && [text length] &&
        ![BHTSettings boolForKey:@"visual_followers_enabled"]) {
        NSString* rewritten = objc_getAssociatedObject(label,
            &NFBFollowersRewrittenKey);
        NSString* original = objc_getAssociatedObject(label,
            &NFBFollowersOriginalKey);
        if ([original length] && [text isEqualToString:rewritten]) {
            nfbRewritingFollowers = YES;
            %orig(original);
            nfbRewritingFollowers = NO;
            return;
        }
    }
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
    if (!nfbRewritingFollowers && text && [[text string] length] &&
        ![BHTSettings boolForKey:@"visual_followers_enabled"]) {
        NSString* rewritten = objc_getAssociatedObject(label,
            &NFBFollowersRewrittenKey);
        NSAttributedString* originalAttr = objc_getAssociatedObject(label,
            &NFBFollowersOriginalAttrKey);
        if (originalAttr && [[text string] isEqualToString:rewritten]) {
            nfbRewritingFollowers = YES;
            %orig(originalAttr);
            nfbRewritingFollowers = NO;
            return;
        }
    }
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
        ![BHTSettings boolForKey:@"visual_followers_enabled"]) {
        id originalModel = objc_getAssociatedObject(view,
            &NFBFollowersOriginalModelKey);
        NSString* rewritten = objc_getAssociatedObject(view,
            &NFBFollowersRewrittenKey);
        id attr0 = [model respondsToSelector:@selector(attributedString)]
            ? ((id (*)(id, SEL))(void*)objc_msgSend)(model, @selector(attributedString))
            : nil;
        if (originalModel && [attr0 isKindOfClass:[NSAttributedString class]] &&
            [[(NSAttributedString*)attr0 string] isEqualToString:rewritten]) {
            nfbRewritingFollowers = YES;
            %orig(originalModel);
            nfbRewritingFollowers = NO;
            return;
        }
    }
    if (!nfbRewritingFollowers && model &&
        [model respondsToSelector:@selector(attributedString)]) {
        id attr = ((id (*)(id, SEL))(void*)objc_msgSend)(model,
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
        id model = ((id (*)(id, SEL))(void*)objc_msgSend)(view, @selector(textModel));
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
    long long curBase = [BHTSettings integerForKey:@"visual_followers_base"];
    long long curPerDay = [BHTSettings integerForKey:@"visual_followers_per_day"];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"Número base (vacío = los reales)"];
        [tf setKeyboardType:UIKeyboardTypeNumberPad];
        if (curBase > 0) [tf setText:[@(curBase) stringValue]];
    }];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"Subida al día (ej. 1600)"];
        [tf setKeyboardType:UIKeyboardTypeNumberPad];
        if (curPerDay > 0) [tf setText:[@(curPerDay) stringValue]];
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
            if (![d objectForKey:@"visual_followers_start"])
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
        message:@"Cuánto bajan atrás, ajustes y tu foto (0 a 64). 28 por defecto. Se aplica al momento si el interruptor está activado."
        preferredStyle:UIAlertControllerStyleAlert];
    NSInteger cur = [BHTSettings integerForKey:@"lower_top_buttons_offset"];
    [a addTextFieldWithConfigurationHandler:^(UITextField* tf) {
        [tf setPlaceholder:@"28"];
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
static BOOL nfbSettingNavTransform = NO;
%hook UINavigationBar
- (void)layoutSubviews {
    %orig;
    UINavigationBar* bar = (UINavigationBar*)self;
    CGFloat offset = [NFBVisualTweaks lowerTopButtonsOffset];
    CGAffineTransform want = offset > 0
        ? CGAffineTransformMakeTranslation(0, offset)
        : CGAffineTransformIdentity;
    if (!CGAffineTransformEqualToTransform([bar transform], want)) {
        nfbSettingNavTransform = YES;
        [bar setTransform:want];
        nfbSettingNavTransform = NO;
    }
}
- (void)setTransform:(CGAffineTransform)transform {
    CGFloat offset = [NFBVisualTweaks lowerTopButtonsOffset];
    // X recoloca su barra y borraba el desplazamiento: si lo pone a cero
    // con el ajuste activado, se reaplica. Animaciones con otros valores
    // se respetan tal cual.
    if (!nfbSettingNavTransform && offset > 0 &&
        CGAffineTransformIsIdentity(transform)) {
        %orig(CGAffineTransformMakeTranslation(0, offset));
        return;
    }
    %orig;
}
%end

// MARK: - Barra vertical en iPhone normal (engaña a X como la v2 parcheada)
%hook UITraitCollection
- (NSInteger)verticalBarEdge {
    if ([BHTSettings boolForKey:@"vertical_tab_rail"]) return 2; // trailing/derecha
    return %orig;
}
%end

// MARK: - Proporción Duo + franja negra derecha + bajar botones
// Antes solo additionalSafeAreaInsets en la raíz: el banner de perfil
// (full-bleed, ignora safe area) se veía hasta arriba, la franja negra
// derecha a veces no aparecía y la tab bar se montaba sobre los posts.
// Ahora, además de los insets:
//  - franjas negras arriba/abajo DEBAJO de la barra de navegación/tab bar
//    (nunca encima de botones: se insertan bajo su vista y se trae la
//    barra al frente de su contenedor), que tapan el banner que se sale;
//  - franja negra derecha bajo la tab bar vertical, siempre que la barra
//    vertical esté activa y la tab bar sea vertical de verdad;
//  - bajar botones también suma inset superior (la cabecera de X no es
//    UINavigationBar en todas las pantallas, por eso no bajaban).
// Salida segura: triple toque con tres dedos apaga Duo sin reinstalar.
static BOOL nfbDuoEscapeInstalled = NO;
static NSString* nfbLastInsetSignature = nil;

static UIView* NFBFindViewByClassName(UIView* root, NSString* name, int* budget) {
    if (!root || *budget <= 0) return nil;
    (*budget)--;
    if ([NSStringFromClass([root class]) isEqualToString:name]) return root;
    for (UIView* sub in [root subviews]) {
        UIView* found = NFBFindViewByClassName(sub, name, budget);
        if (found) return found;
    }
    return nil;
}
// Franja negra bajo `bar` (o en la raíz si no hay barra), sin tocar botones.
static void NFBEnsureStrip(UIView* rootView, UIView* bar, CGRect windowRect,
                           NSInteger tag, BOOL show) {
    UIView* host = bar ? [bar superview] : rootView;
    if (!host) return;
    UIView* strip = [host viewWithTag:tag];
    if (!show || CGRectIsEmpty(windowRect)) {
        [strip removeFromSuperview];
        return;
    }
    if (!strip) {
        strip = [[UIView alloc] initWithFrame:CGRectZero];
        [strip setTag:tag];
        [strip setBackgroundColor:[UIColor blackColor]];
        [strip setUserInteractionEnabled:NO];
        [strip setAutoresizingMask:UIViewAutoresizingNone];
    }
    CGRect frame = [host convertRect:windowRect fromView:nil];
    if (!CGRectEqualToRect([strip frame], frame)) [strip setFrame:frame];
    // v3: insert/bringSubviewToFront incondicionales dentro de layout
    // invalidaban el layout otra vez -> bucle infinito y congelación.
    // Solo tocar la jerarquía si de verdad falta o está mal colocada.
    if ([strip superview] != host) {
        if (bar) [host insertSubview:strip belowSubview:bar];
        else [host addSubview:strip];
    }
    if (bar && [[host subviews] lastObject] != bar) {
        NSUInteger stripIdx = [[host subviews] indexOfObject:strip];
        NSUInteger barIdx = [[host subviews] indexOfObject:bar];
        if (stripIdx != NSNotFound && barIdx != NSNotFound && stripIdx > barIdx)
            [host bringSubviewToFront:bar]; // botones encima, solo si hace falta
    }
}
static BOOL nfbApplyingDuo = NO;
static void NFBApplyDuoInsets(UIViewController* vc, BOOL force) {
    if (!vc || nfbApplyingDuo) return; // sin reentrada desde layout
    nfbApplyingDuo = YES;
    UIWindow* win = [[vc view] window];
    if (!win || [win rootViewController] != vc) { nfbApplyingDuo = NO; return; }
    CGSize size = [[vc view] bounds].size;
    if (size.width <= 0 || size.height <= size.width) { nfbApplyingDuo = NO; return; }
    BOOL duo = [BHTSettings boolForKey:@"duo_aspect_enabled"];
    BOOL rail = [BHTSettings boolForKey:@"vertical_tab_rail"];
    CGFloat lower = [NFBVisualTweaks lowerTopButtonsOffset];
    NSString* signature = [NSString stringWithFormat:@"%.0fx%.0f-%d-%d-%.0f",
        size.width, size.height, duo, rail, lower];
    if (!force && [signature isEqualToString:nfbLastInsetSignature]) {
        nfbApplyingDuo = NO; return;
    }
    nfbLastInsetSignature = [signature copy];

    CGFloat topInset = lower, bottomInset = 0;
    if (duo) {
        CGFloat wanted = size.width * 1.42;
        CGFloat total = MIN(MAX(0, size.height - wanted), 144);
        // No centrado: contenido más hacia abajo, accesible con una mano.
        topInset += MIN(total * 0.78, 104);
        bottomInset = MIN(total * 0.22, 40);
    }
    UIEdgeInsets cur = [vc additionalSafeAreaInsets];
    if (fabs(cur.top - topInset) > 1 || fabs(cur.bottom - bottomInset) > 1 ||
        fabs(cur.right) > 1) {
        cur.top = topInset;
        cur.bottom = bottomInset;
        cur.right = 0; // la franja derecha es visual, no estrecha el contenido
        [vc setAdditionalSafeAreaInsets:cur];
    }

    int budget = 600;
    UIView* tabBar = NFBFindViewByClassName([vc view],
        @"_TtC11XNavigation10TabBarView", &budget);
    budget = 600;
    UIView* navBar = NFBFindViewByClassName([vc view],
        @"UINavigationBar", &budget);
    CGRect winBounds = [win bounds];
    CGFloat duoTop = duo ? (topInset - lower) : 0;
    // Arriba: tapa el banner full-bleed; bajo la nav bar, botones visibles.
    NFBEnsureStrip([vc view], navBar,
        CGRectMake(0, 0, winBounds.size.width, duoTop), 987650, duo && duoTop > 0);
    // Abajo: bajo la tab bar.
    NFBEnsureStrip([vc view], tabBar,
        CGRectMake(0, winBounds.size.height - bottomInset,
                   winBounds.size.width, bottomInset),
        987651, duo && bottomInset > 0);
    // Derecha: franja negra de la barra vertical. Solo si la tab bar es
    // vertical de verdad y está a la derecha; si X la deja horizontal,
    // no se pinta nada encima del contenido.
    BOOL verticalTabBar = NO;
    CGFloat stripWidth = 76;
    if (tabBar) {
        CGRect f = [tabBar convertRect:[tabBar bounds] toView:nil];
        verticalTabBar = f.size.height > f.size.width * 1.5 &&
                         CGRectGetMidX(f) > winBounds.size.width / 2;
        if (verticalTabBar)
            stripWidth = MAX(f.size.width + 28, 72);
    }
    NFBEnsureStrip([vc view], tabBar,
        CGRectMake(winBounds.size.width - stripWidth, 0,
                   stripWidth, winBounds.size.height),
        987652, rail && verticalTabBar);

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
    nfbApplyingDuo = NO;
}
%hook UIViewController
- (void)viewDidLayoutSubviews {
    %orig;
    NFBApplyDuoInsets((UIViewController*)self, NO);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    UIViewController* vc = (UIViewController*)self;
    UIWindow* win = [[vc view] window];
    if (win && [win rootViewController] == vc)
        NFBApplyDuoInsets(vc, YES);
}
%end

// v3 tenía aquí un hook de layoutSubviews de la tab bar que llamaba a
// bringSubviewToFront / NFBApplyDuoInsets(force) en cada layout: eso
// invalida el layout y se repite sin fin -> app congelada al abrir/tocar.
// Eliminado: la franja se repone en viewDidLayoutSubviews de la raíz
// (con firma) y en viewDidAppear, sin tocar la jerarquía en cada layout.

// MARK: - Refresco al instante al activar/desactivar en Laboratorio
static int nfbReloadsLeft = 0;
static void NFBRefreshTree(UIView* view, int* budget) {
    if (!view || *budget <= 0) return;
    (*budget)--;
    if ([view isKindOfClass:[UILabel class]]) {
        UILabel* label = (UILabel*)view;
        if (objc_getAssociatedObject(label, &NFBFollowersOriginalKey) &&
            [[label text] length] && !nfbRewritingFollowers)
            [label setText:[label text]]; // restaura o reescribe según ajuste
    } else if ([NSStringFromClass([view class])
                   isEqualToString:@"TFNAttributedTextView"] &&
               objc_getAssociatedObject(view, &NFBFollowersOriginalModelKey) &&
               !nfbRewritingFollowers &&
               [view respondsToSelector:@selector(textModel)]) {
        id model = ((id (*)(id, SEL))(void*)objc_msgSend)(view, @selector(textModel));
        if (model) [view performSelector:@selector(setTextModel:)
                              withObject:model];
    }
    if (([view isKindOfClass:[UITableView class]] ||
         [view isKindOfClass:[UICollectionView class]]) &&
        [view window] && ![(UIScrollView*)view isHidden]) {
        // v3 recargaba TODAS las tablas/colecciones del árbol: carísimo.
        // Máximo unas pocas visibles; el resto se actualiza al reutilizar.
        if (nfbReloadsLeft > 0) {
            nfbReloadsLeft--;
            UIScrollView* scroll = (UIScrollView*)view;
            CGPoint offset = [scroll contentOffset];
            [(id)scroll reloadData];
            [scroll setContentOffset:offset animated:NO];
        }
    }
    if ([view isKindOfClass:[UINavigationBar class]])
        [view setNeedsLayout];
    for (UIView* sub in [[view subviews] copy])
        NFBRefreshTree(sub, budget);
}
static void NFBDefaultsChanged(NSNotification* note) {
    (void)note;
    // v3: esta notificación salta con CUALQUIER escritura de defaults de X
    // (constantes al tocar/abrir) y cada vez se hacía synchronize + trabajo
    // en el hilo principal -> congelación. Ahora: solo si cambió alguna
    // clave nuestra, y con debounce de 0,3 s agrupando ráfagas.
    static NSString* lastSnapshot = nil;
    static BOOL scheduled = NO;
    NSUserDefaults* d = [NSUserDefaults standardUserDefaults];
    NSString* snapshot = [NSString stringWithFormat:@"%d-%d-%d-%d-%ld-%d",
        [d boolForKey:@"visual_followers_enabled"],
        [d boolForKey:@"visual_post_growth_enabled"],
        [d boolForKey:@"duo_aspect_enabled"],
        [d boolForKey:@"vertical_tab_rail"],
        (long)[d integerForKey:@"lower_top_buttons_offset"],
        [d boolForKey:@"lower_top_buttons_enabled"]];
    if ([snapshot isEqualToString:lastSnapshot]) return;
    lastSnapshot = [snapshot copy];
    if (scheduled) return;
    scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        scheduled = NO;
        NSInteger changed = [NFBVisualTweaks syncToggleStates];
        for (UIScene* scene in
             [[UIApplication sharedApplication] connectedScenes]) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow* win in [(UIWindowScene*)scene windows]) {
                UIViewController* root = [win rootViewController];
                if (root) NFBApplyDuoInsets(root, YES);
                if (changed) {
                    int budget = 1500;
                    nfbReloadsLeft = 4;
                    NFBRefreshTree(win, &budget);
                }
            }
        }
    });
}
%ctor {
    %init;
    [NFBVisualTweaks syncToggleStates];
    [[NSNotificationCenter defaultCenter]
        addObserverForName:NSUserDefaultsDidChangeNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification* note) {
                    NFBDefaultsChanged(note);
                }];
}
